import Cocoa
import QuartzCore

@main
struct OverlayBackdropTests {
    static func main() {
        _ = NSApplication.shared
        let bounds = CGRect(x: 0, y: 0, width: 4, height: 4)
        for colorSpace in [CGColorSpace.sRGB, CGColorSpace.displayP3] {
            let space = CGColorSpace(name: colorSpace)!
            for scale in [1, 2] {
                func bitmap(scale: Int) -> CGContext {
                    CGContext(data: nil, width: 4 * scale, height: 4 * scale, bitsPerComponent: 8,
                              bytesPerRow: 16 * scale, space: space,
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
                }
                let source = bitmap(scale: scale)
                source.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
                for (index, rgb) in [[1.0, 0.0, 0.0], [0.0, 1.0, 0.0],
                                     [0.0, 0.0, 1.0], [0.2, 0.4, 0.6]].enumerated() {
                    source.setFillColor(CGColor(colorSpace: space, components: (rgb + [1]).map { CGFloat($0) })!)
                    source.fill(CGRect(x: (index % 2) * 2, y: (index / 2) * 2, width: 2, height: 2))
                }
                let image = source.makeImage()!
                let backdrop = OverlayBackdropView(frame: bounds)
                precondition(backdrop.hitTest(CGPoint(x: 1, y: 1)) == nil)
                let cutoutCases: [[CGRect]] = [
                    [], [bounds], [CGRect(x: 0, y: 2, width: 2, height: 2)],
                    [CGRect(x: 0, y: 0, width: 3, height: 3), CGRect(x: 1, y: 1, width: 3, height: 3)]
                ]
                for cutouts in cutoutCases {
                    backdrop.update(image: image, cutouts: cutouts)
                    let reference = bitmap(scale: scale)
                    reference.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
                    reference.interpolationQuality = .none
                    reference.draw(image, in: bounds)
                    let path = CGMutablePath()
                    path.addRect(bounds)
                    path.addRects(cutouts)
                    reference.addPath(path)
                    reference.setFillColor(CGColor(gray: 0, alpha: 0.45))
                    reference.fillPath(using: .evenOdd)

                    let actual = bitmap(scale: scale)
                    actual.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
                    backdrop.layer!.render(in: actual)
                    let byteCount = 64 * scale * scale
                    let expectedBytes = reference.data!.assumingMemoryBound(to: UInt8.self)
                    let actualBytes = actual.data!.assumingMemoryBound(to: UInt8.self)
                    for index in 0..<byteCount {
                        precondition(abs(Int(expectedBytes[index]) - Int(actualBytes[index])) <= 2,
                                     "图层底图或遮罩像素不一致：\(colorSpace) \(scale)x \(cutouts) byte \(index)")
                    }
                }

                // 滚动截图时隐藏截图底图和暗化，鼠标下方应为原窗口。
                backdrop.update(image: nil, cutouts: [])
                let transparent = bitmap(scale: scale)
                backdrop.layer!.render(in: transparent)
                let bytes = UnsafeBufferPointer(start: transparent.data!.assumingMemoryBound(to: UInt8.self),
                                                count: 64 * scale * scale)
                precondition(bytes.allSatisfy { $0 == 0 })
            }
        }
        print("PASS: 图层底图在 sRGB、Display P3 和 1x、2x 下方向正确，遮罩挖空与滚动透明通过")
    }
}
