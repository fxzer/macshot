import AppKit
import ImageIO
import UniformTypeIdentifiers

nonisolated enum HistoryPreview {
    private static let maxDimension = 360
    private static let cache = Cache()

    static func cached(historyDir: URL, fileStem: String, fileExtension: String) -> NSImage? {
        cache.lookup(originalURL(historyDir, fileStem, fileExtension)).image
    }

    static func load(historyDir: URL, fileStem: String, fileExtension: String) -> NSImage? {
        let original = originalURL(historyDir, fileStem, fileExtension)
        let (cached, generation) = cache.lookup(original)
        if let cached { return cached }
        let derivative = previewURL(historyDir, fileStem)
        let eagerDecode = [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
        let preview = CGImageSourceCreateWithURL(derivative as CFURL, nil).flatMap {
            CGImageSourceCreateImageAtIndex($0, 0, eagerDecode)
        }
        let fallbackOptions = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxDimension
        ] as CFDictionary
        guard let pixels = preview ?? CGImageSourceCreateWithURL(original as CFURL, nil).flatMap({
            CGImageSourceCreateThumbnailAtIndex($0, 0, fallbackOptions)
        }) else { return nil }

        let image = NSImage(cgImage: pixels, size: NSSize(width: pixels.width, height: pixels.height))
        cache.insert(image, for: original, cost: pixels.bytesPerRow * pixels.height, generation: generation)
        if preview == nil, let data = pngData(pixels), FileManager.default.fileExists(atPath: original.path) {
            try? data.write(to: derivative, options: .atomic)
            // 删除原图后，补写与清理的任意执行顺序都不能复活预览文件。
            if !FileManager.default.fileExists(atPath: original.path) {
                try? FileManager.default.removeItem(at: derivative)
            }
        }
        return image
    }

    static func storePreview(from image: CGImage, in directory: URL, stem: String) {
        let scale = min(1, CGFloat(maxDimension) / CGFloat(max(image.width, image.height)))
        let width = max(1, Int((CGFloat(image.width) * scale).rounded()))
        let height = max(1, Int((CGFloat(image.height) * scale).rounded()))
        guard let bitmap = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: ImageRasterizer.safeRGBOutputColorSpace(for: image.colorSpace),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return }
        bitmap.interpolationQuality = .high
        bitmap.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let pixels = bitmap.makeImage(), let data = pngData(pixels) else { return }
        try? data.write(to: previewURL(directory, stem), options: .atomic)
    }

    static func invalidate(_ original: URL) { cache.remove(original) }

    private static func originalURL(_ directory: URL, _ stem: String, _ ext: String) -> URL {
        directory.appendingPathComponent(stem).appendingPathExtension(ext)
    }

    private static func previewURL(_ directory: URL, _ stem: String) -> URL {
        directory.appendingPathComponent("\(stem)_preview.png")
    }

    private static func pngData(_ image: CGImage) -> Data? {
        let buffer = NSMutableData()
        guard let output = CGImageDestinationCreateWithData(buffer, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(output, image, nil)
        return CGImageDestinationFinalize(output) ? buffer as Data : nil
    }

    private final class Cache: @unchecked Sendable {
        private let images = NSCache<NSURL, NSImage>()
        private let lock = NSLock()
        private var generation: UInt64 = 0

        init() {
            images.countLimit = 48
            images.totalCostLimit = 12 * 1024 * 1024
        }

        func lookup(_ url: URL) -> (image: NSImage?, generation: UInt64) {
            lock.withLock { (images.object(forKey: url as NSURL), generation) }
        }

        func insert(_ image: NSImage, for url: URL, cost: Int, generation: UInt64) {
            lock.withLock {
                guard generation == self.generation else { return }
                images.setObject(image, forKey: url as NSURL, cost: cost)
            }
        }

        func remove(_ url: URL) {
            lock.withLock {
                generation &+= 1
                images.removeObject(forKey: url as NSURL)
            }
        }
    }
}
