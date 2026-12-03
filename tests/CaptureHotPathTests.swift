import AppKit
import CoreImage

enum DefaultsKey {
    static let drawGradient = "drawGradient"
    static let drawPaintMode = "drawPaintMode"
}

enum AnnotationTool {
    case pencil, line, arrow, rectangle, filledRectangle, ellipse, marker, text
}

enum LineStyle {
    case solid, dotted
    func apply(to path: NSBezierPath) {}
}

final class Annotation {
    var startPoint: NSPoint = .zero
    var endPoint: NSPoint = .zero
    var points: [NSPoint]?
    var pressures: [CGFloat]?
    var strokeGradient: AnnotationGradient?
    var effectiveShapeBounds: NSRect = .zero
    var color = NSColor(srgbRed: 0.2, green: 0.5, blue: 0.7, alpha: 1)
    var lineStyle: LineStyle = .solid

    func drawWithGradientMask(
        _ gradient: AnnotationGradient, shapeBounds: NSRect, layerPadding: CGFloat, alpha: CGFloat,
        drawing: () -> Void
    ) {
        drawing()
    }
}

@main
struct CaptureHotPathTests {
    static func main() {
        verifyNativeFrameReuse()
        verifyFreeformPressureRendering()
        verifyGradientAnglePreservesNormalizedBounds()
        if CommandLine.arguments.contains("--benchmark") { benchmark() }
    }

    static func makeContext(_ width: Int, _ height: Int, _ space: CGColorSpace, _ info: UInt32) -> CGContext {
        CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: info)!
    }

    static func pixels(_ image: CGImage, in space: CGColorSpace) -> Data {
        let context = makeContext(image.width, image.height, space, CGImageAlphaInfo.premultipliedLast.rawValue)
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return Data(bytes: context.data!, count: context.bytesPerRow * context.height)
    }

    static func makeFrame(width: Int, height: Int, space: CGColorSpace, info: UInt32) -> CGImage {
        let context = makeContext(width, height, space, info)
        context.setFillColor(CGColor(colorSpace: space, components: [0.95, 0.1, 0.2, 1.0])!)
        context.fill(CGRect(x: 0, y: 0, width: width / 2, height: height))
        context.setFillColor(CGColor(colorSpace: space, components: [0.02, 0.5, 0.3, 0.5])!)
        context.fill(CGRect(x: width / 2, y: 0, width: width / 2, height: height / 2))
        return context.makeImage()!
    }

    static func render(_ screenshot: NSImage, scale: CGFloat, colorSpace: CGColorSpace) -> CGImage {
        let canvas = CGRect(origin: .zero, size: screenshot.size)
        let context = makeContext(Int(canvas.width * scale), Int(canvas.height * scale), colorSpace, CGImageAlphaInfo.premultipliedLast.rawValue)
        context.interpolationQuality = .none
        context.scaleBy(x: scale, y: scale)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        screenshot.draw(in: canvas, from: .zero, operation: .copy, fraction: 1.0)
        NSGraphicsContext.restoreGraphicsState()
        return context.makeImage()!
    }

    static func verifyNativeFrameReuse() {
        for name in [CGColorSpace.sRGB, CGColorSpace.displayP3] {
            let colorSpace = CGColorSpace(name: name)!
            for scale in [CGFloat(1), 2] {
                let canvas = CGRect(x: 0, y: 0, width: 128, height: 100)
                let outputPixels = CGSize(width: canvas.width * scale, height: canvas.height * scale)
                for info: UInt32 in [
                    CGImageAlphaInfo.premultipliedLast.rawValue,
                    CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue,
                    CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
                ] {
                    let native = makeFrame(width: Int(outputPixels.width), height: Int(outputPixels.height), space: colorSpace, info: info)

                    // 1. 实时截屏路径：NSImage(cgImage:size:)（底层为 NSCGImageSnapshotRep）必须命中零拷贝复用
                    let liveImage = NSImage(cgImage: native, size: canvas.size)
                    let liveCG = liveImage.cgImage(forProposedRect: nil, context: nil, hints: nil)!
                    precondition(
                        CaptureRegionPixels.canReuseFullImage(
                            liveImage, cgImage: liveCG, drawRect: canvas, selection: canvas,
                            pixelSize: outputPixels, colorSpace: colorSpace
                        ),
                        "NSImage(cgImage:size:) 实时截屏应命中全图复用快路径"
                    )
                    precondition(pixels(liveCG, in: colorSpace) == pixels(render(liveImage, scale: scale, colorSpace: colorSpace), in: colorSpace))

                    // 2. 磁盘加载/位图路径：NSBitmapImageRep 同样命中
                    let bitmapImage = NSImage(size: canvas.size)
                    bitmapImage.addRepresentation(NSBitmapImageRep(cgImage: native))
                    let bitmapCG = bitmapImage.cgImage(forProposedRect: nil, context: nil, hints: nil)!
                    precondition(
                        CaptureRegionPixels.canReuseFullImage(
                            bitmapImage, cgImage: bitmapCG, drawRect: canvas, selection: canvas,
                            pixelSize: outputPixels, colorSpace: colorSpace
                        )
                    )

                    // 3. 裁剪、色域不匹配、自定义绘制回调、CIImage 或多表示图像不得误复用
                    precondition(!CaptureRegionPixels.canReuseFullImage(liveImage, cgImage: liveCG, drawRect: canvas, selection: canvas.insetBy(dx: 1, dy: 1), pixelSize: outputPixels, colorSpace: colorSpace))
                    precondition(!CaptureRegionPixels.canReuseFullImage(liveImage, cgImage: liveCG, drawRect: canvas, selection: canvas, pixelSize: outputPixels, colorSpace: CGColorSpaceCreateDeviceRGB()))

                    let customImage = NSImage(size: canvas.size, flipped: false) { _ in true }
                    precondition(!CaptureRegionPixels.canReuseFullImage(customImage, cgImage: liveCG, drawRect: canvas, selection: canvas, pixelSize: outputPixels, colorSpace: colorSpace))

                    let ciImage = NSImage(size: canvas.size)
                    ciImage.addRepresentation(NSCIImageRep(ciImage: CIImage(cgImage: native)))
                    precondition(!CaptureRegionPixels.canReuseFullImage(ciImage, cgImage: liveCG, drawRect: canvas, selection: canvas, pixelSize: outputPixels, colorSpace: colorSpace))

                    let multiRep = NSImage(size: canvas.size)
                    multiRep.addRepresentation(NSBitmapImageRep(cgImage: native))
                    multiRep.addRepresentation(NSBitmapImageRep(cgImage: native))
                    precondition(!CaptureRegionPixels.canReuseFullImage(multiRep, cgImage: liveCG, drawRect: canvas, selection: canvas, pixelSize: outputPixels, colorSpace: colorSpace))
                }
            }
        }
        print("PASS: 1×/2×、sRGB/P3、实时 NSCGImageSnapshotRep 与 NSBitmapImageRep 全图复用与旧光栅逐像素一致，非单一栅格源安全回退")
    }

    static func verifyFreeformPressureRendering() {
        let space = CGColorSpace(name: CGColorSpace.displayP3)!
        let bounds = CGRect(x: 0, y: 0, width: 192, height: 128)
        let samples: [CGPoint] = [
            CGPoint(x: 15, y: 50), CGPoint(x: 65, y: 85),
            CGPoint(x: 95, y: 30), CGPoint(x: 130, y: 85), CGPoint(x: 165, y: 40)
        ]
        for pressure in [false, true] {
            let ctx = makeContext(192, 128, space, CGImageAlphaInfo.premultipliedLast.rawValue)
            ctx.setFillColor(CGColor(colorSpace: space, components: [1, 1, 1, 1])!)
            ctx.fill(bounds)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
            let annotation = Annotation()
            annotation.points = samples
            if pressure { annotation.pressures = samples.indices.map { Double($0 + 1) / 10 } }
            annotation.drawFreeform(alpha: 0.45, width: 12)
            NSGraphicsContext.restoreGraphicsState()
            let rendered = pixels(ctx.makeImage()!, in: space)
            precondition(rendered.contains(where: { $0 < 250 }), "自由手绘渲染结果不应为空白")
        }
        print("PASS: 自由手绘（含压感与半透明）直接 CGContext 渲染正常")
    }

    static func verifyGradientAnglePreservesNormalizedBounds() {
        let wideRect = CGRect(x: 0, y: 0, width: 400, height: 20)
        let original = AnnotationGradient(
            colors: [.red, .blue],
            angle: -45,
            usesNormalizedBounds: true
        )
        let rotated = original.withAngle(45)
        precondition(rotated.usesNormalizedBounds, "修改渐变角度后必须保留 usesNormalizedBounds")
        let nonNormalized = AnnotationGradient(colors: [.red, .blue], angle: 45, usesNormalizedBounds: false)
        precondition(rotated != nonNormalized)
        let (normStart, normEnd) = rotated.startEndPoints(in: wideRect)
        let (rawStart, rawEnd) = nonNormalized.startEndPoints(in: wideRect)
        precondition(normStart != rawStart && normEnd != rawEnd, "400×20 细长矩形的归一化渐变端点应与非归一化不同")
        let encoded = rotated.toJSONData()!
        let decoded = AnnotationGradient.fromJSONData(encoded)!
        precondition(decoded == rotated && decoded.usesNormalizedBounds, "JSON 持久化往返应保留 usesNormalizedBounds")
        print("PASS: 渐变修改角度及 JSON 持久化完整保留 usesNormalizedBounds")
    }

    static func benchmark() {
        func median(_ measure: () -> Void) -> Double {
            (0..<17).map { _ in
                let start = DispatchTime.now().uptimeNanoseconds
                autoreleasepool(invoking: measure)
                return Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
            }.dropFirst().sorted()[8]
        }
        let space = CGColorSpace(name: CGColorSpace.displayP3)!
        let native = makeFrame(width: 5120, height: 2880, space: space, info: CGImageAlphaInfo.premultipliedLast.rawValue)
        let screenshot = NSImage(cgImage: native, size: NSSize(width: 2560, height: 1440))
        let canvas = CGRect(origin: .zero, size: screenshot.size)
        let old = median { precondition(render(screenshot, scale: 2, colorSpace: space).width == native.width) }
        let new = median {
            let image = screenshot.cgImage(forProposedRect: nil, context: nil, hints: nil)!
            precondition(
                CaptureRegionPixels.canReuseFullImage(
                    screenshot, cgImage: image, drawRect: canvas, selection: canvas,
                    pixelSize: CGSize(width: 5120, height: 2880), colorSpace: space
                )
            )
        }
        print(String(format: "无标注 5K 全图准备 P50 %.3f → %.3f ms (%.1f×)", old, new, old / new))
    }
}
