import CoreGraphics
import Foundation

nonisolated struct ScrollCaptureStrip: Sendable {
    private enum Storage: Sendable {
        case pixels(CGImage)
        case file(StripFile)

        func load() -> CGImage? {
            switch self {
            case .pixels(let image): return image
            case .file(let file): return file.load()
            }
        }
    }

    /// 超出内存条带预算后，以无损 LZ4 原始像素块落盘，规避同步 PNG 编解码在串行 captureQueue 上带来的 6 倍耗时。
    private final class StripFile: @unchecked Sendable {
        let url: URL
        private let width: Int
        private let height: Int
        private let bytesPerRow: Int
        private let bitmapInfo: CGBitmapInfo
        private let colorSpace: CGColorSpace

        init?(_ image: CGImage, colorSpace: CGColorSpace) {
            guard image.bitsPerComponent == 8,
                  image.bitsPerPixel == 32,
                  let cfData = image.dataProvider?.data else {
                return nil
            }
            let rawData = cfData as Data
            guard rawData.count >= image.bytesPerRow * image.height,
                  let compressed = try? (rawData as NSData).compressed(using: .lz4) as Data else {
                return nil
            }
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("macshot_scroll_\(UUID().uuidString).lz4")
            do {
                try compressed.write(to: url)
            } catch {
                try? FileManager.default.removeItem(at: url)
                return nil
            }
            self.url = url
            self.width = image.width
            self.height = image.height
            self.bytesPerRow = image.bytesPerRow
            self.bitmapInfo = image.bitmapInfo
            self.colorSpace = colorSpace
        }

        deinit { try? FileManager.default.removeItem(at: url) }

        func load() -> CGImage? {
            guard let compressed = try? Data(contentsOf: url),
                  let decompressed = try? (compressed as NSData).decompressed(using: .lz4) as Data,
                  decompressed.count >= bytesPerRow * height,
                  let provider = CGDataProvider(data: decompressed as CFData) else {
                return nil
            }
            return CGImage(
                width: width,
                height: height,
                bitsPerComponent: 8,
                bitsPerPixel: 32,
                bytesPerRow: bytesPerRow,
                space: colorSpace,
                bitmapInfo: bitmapInfo,
                provider: provider,
                decode: nil,
                shouldInterpolate: false,
                intent: .defaultIntent
            )
        }
    }

    private let storage: Storage
    private let preview: CGImage
    private let colorSpace: CGColorSpace
    private let hasOverlap: Bool
    let newRows: Int

    static func maximumHeight(width: Int) -> Int {
        let budget = min(ProcessInfo.processInfo.physicalMemory / 16, 512 * 1024 * 1024)
        return max(1, Int(budget) / 4 / max(1, width))
    }

    static func inMemoryRows(width: Int) -> Int {
        128 * 1024 * 1024 / 4 / max(1, width)
    }

    static func make(from frame: CGImage, rows: Int, offset: Int, initial: Bool, useDisk: Bool = false) -> Self? {
        let firstRow = initial ? 0 : max(0, frame.height - offset - 1)
        let overlap = initial || offset == frame.height ? 0 : 1
        guard let crop = frame.cropping(to: CGRect(x: 0, y: firstRow, width: frame.width, height: rows + overlap)) else {
            return nil
        }
        let colorSpace = crop.colorSpace.flatMap { $0.model == .rgb ? $0 : nil }
            ?? CGColorSpace(name: CGColorSpace.displayP3)
            ?? CGColorSpaceCreateDeviceRGB()
        // 复制条带，避免裁剪结果一直持有整个屏幕帧的像素缓冲。
        guard let image = copy(crop, width: crop.width, height: crop.height, colorSpace: colorSpace) else { return nil }
        let scale = min(useDisk ? 0.5 : 1, 480.0 / Double(crop.width))
        let preview: CGImage
        if scale == 1, !useDisk {
            preview = image
        } else {
            guard let small = copy(
                image, width: max(1, Int(Double(image.width) * scale)),
                height: max(1, Int(Double(image.height) * scale)), colorSpace: colorSpace
            ) else { return nil }
            preview = small
        }
        let storage: Storage
        if useDisk {
            guard let file = StripFile(image, colorSpace: colorSpace) else { return nil }
            storage = .file(file)
        } else {
            storage = .pixels(image)
        }
        return Self(storage: storage, preview: preview, colorSpace: colorSpace, hasOverlap: crop.height > rows, newRows: rows)
    }

    static func render(_ strips: [Self], size: CGSize, isPreview: Bool) -> CGImage? {
        guard let first = strips.first, size.width > 0, size.height > 0 else { return nil }
        if !isPreview && strips.count == 1 { return first.storage.load() }
        let scale = isPreview ? min(1, 480 / size.width, 1024 / size.height) : 1
        let width = max(1, Int((size.width * scale).rounded()))
        let height = max(1, Int((size.height * scale).rounded()))
        guard let context = bitmap(width: width, height: height, colorSpace: first.colorSpace) else { return nil }

        let scaleY = CGFloat(height) / size.height
        var rowsRemaining = Int(size.height)
        for strip in strips {
            let top = (CGFloat(rowsRemaining) * scaleY).rounded()
            rowsRemaining -= strip.newRows
            let bottom = (CGFloat(rowsRemaining) * scaleY).rounded()
            let overlap = strip.hasOverlap ? max(1, ((scaleY + top).rounded() - top)) : 0
            let drawn = autoreleasepool {
                guard let image = isPreview ? strip.preview : strip.storage.load() else { return false }
                context.draw(image, in: CGRect(x: 0, y: bottom, width: CGFloat(width), height: top - bottom + overlap))
                return true
            }
            guard drawn else { return nil }
        }
        return context.makeImage()
    }

    private static func copy(_ image: CGImage, width: Int, height: Int, colorSpace: CGColorSpace) -> CGImage? {
        guard let context = bitmap(width: width, height: height, colorSpace: colorSpace) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }

    private static func bitmap(width: Int, height: Int, colorSpace: CGColorSpace) -> CGContext? {
        CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )
    }
}
