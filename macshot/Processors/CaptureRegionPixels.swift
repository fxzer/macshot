import AppKit
import CoreImage

enum CaptureRegionPixels {
    /// 全图输出只有在底层为单一栅格图像且像素、色域与坐标均等价时才能复用底图。
    static func canReuseFullImage(
        _ screenshot: NSImage, cgImage: CGImage, drawRect: CGRect, selection: CGRect,
        pixelSize: CGSize, colorSpace: CGColorSpace
    ) -> Bool {
        screenshot.size == selection.size
            && isSingleRasterImage(screenshot)
            && selection == drawRect
            && pixelSize == CGSize(width: cgImage.width, height: cgImage.height)
            && hasEquivalentFormat(cgImage, colorSpace: colorSpace)
    }

    static func isSingleRasterImage(_ image: NSImage) -> Bool {
        guard image.representations.count == 1, let rep = image.representations.first else {
            return false
        }
        if rep is NSBitmapImageRep { return true }
        // `NSImage(cgImage:size:)` 底层使用 NSCGImageSnapshotRep（非 NSBitmapImageRep），
        // 只要不是自定义绘制回调、矢量 PDF 或延迟 CIImage，且具备正像素尺寸，即为单一栅格源。
        return rep.pixelsWide > 0 && rep.pixelsHigh > 0
            && !(rep is NSCustomImageRep)
            && !(rep is NSPDFImageRep)
            && !(rep is NSCIImageRep)
    }

    private static func hasEquivalentFormat(_ image: CGImage, colorSpace: CGColorSpace) -> Bool {
        guard image.bitsPerComponent == 8, image.bitsPerPixel == 32, image.colorSpace == colorSpace,
              image.decode == nil else { return false }
        // 旧路径总是生成 8 位 RGBA。仅共享同样的预乘色彩或没有 Alpha 的原始像素。
        switch image.alphaInfo {
        case .premultipliedFirst, .premultipliedLast, .noneSkipFirst, .noneSkipLast:
            return true
        default:
            return false
        }
    }
}
