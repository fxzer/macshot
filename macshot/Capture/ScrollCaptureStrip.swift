import CoreGraphics

nonisolated struct ScrollCaptureStrip: Sendable {
    let image: CGImage
    let preview: CGImage
    let newRows: Int

    static func make(from frame: CGImage, rows: Int, offset: Int, initial: Bool) -> Self? {
        let firstRow = initial ? 0 : max(0, frame.height - offset - 1)
        let overlap = initial || offset == frame.height ? 0 : 1
        guard let crop = frame.cropping(to: CGRect(x: 0, y: firstRow, width: frame.width, height: rows + overlap)) else {
            return nil
        }
        // 复制条带，避免裁剪结果一直持有整个屏幕帧的像素缓冲。
        guard let image = copy(crop, width: crop.width, height: crop.height) else { return nil }
        let previewScale = min(1, 480.0 / Double(crop.width))
        let preview = copy(
            image, width: max(1, Int(Double(image.width) * previewScale)),
            height: max(1, Int(Double(image.height) * previewScale))
        ) ?? image
        return Self(image: image, preview: preview, newRows: rows)
    }

    static func render(_ strips: [Self], size: CGSize, isPreview: Bool) -> CGImage? {
        guard let first = strips.first, size.width > 0, size.height > 0 else { return nil }
        if !isPreview && strips.count == 1 { return first.image }
        let scale = isPreview ? min(1, 480 / size.width, 1024 / size.height) : 1
        let width = max(1, Int((size.width * scale).rounded()))
        let height = max(1, Int((size.height * scale).rounded()))
        guard let context = bitmap(width: width, height: height, source: first.image) else { return nil }

        let scaleY = CGFloat(height) / size.height
        var rowsRemaining = Int(size.height)
        for strip in strips {
            let top = (CGFloat(rowsRemaining) * scaleY).rounded()
            rowsRemaining -= strip.newRows
            let bottom = (CGFloat(rowsRemaining) * scaleY).rounded()
            let overlap = strip.image.height > strip.newRows ? max(1, ((scaleY + top).rounded() - top)) : 0
            context.draw(
                isPreview ? strip.preview : strip.image,
                in: CGRect(x: 0, y: bottom, width: CGFloat(width), height: top - bottom + overlap)
            )
        }
        return context.makeImage()
    }

    private static func copy(_ image: CGImage, width: Int, height: Int) -> CGImage? {
        guard let context = bitmap(width: width, height: height, source: image) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }

    private static func bitmap(width: Int, height: Int, source: CGImage) -> CGContext? {
        let colorSpace = source.colorSpace.flatMap { $0.model == .rgb ? $0 : nil }
            ?? CGColorSpace(name: CGColorSpace.displayP3)!
        return CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )
    }
}
