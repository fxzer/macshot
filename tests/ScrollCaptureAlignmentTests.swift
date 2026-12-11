import AppKit

enum ScrollCaptureAlignmentTests {
    static func run() {
        let width = 420
        let height = 420
        let footer = 48
        let header = 24
        let documentHeight = height * 3
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

        func canvas(height: Int) -> CGContext {
            CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                      space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        }

        let documentCanvas = canvas(height: documentHeight)
        documentCanvas.setFillColor(CGColor.white)
        documentCanvas.fill(CGRect(x: 0, y: 0, width: width, height: documentHeight))
        for row in 0..<documentHeight {
            // 产生代表浅色网页中卡片、线条与文本的非周期纹理。
            let x = (row * row + 31 * row) % (width - 80)
            let length = 10 + (row * 13) % 61
            documentCanvas.setFillColor(CGColor(gray: Double(row % 7) / 9, alpha: 1))
            documentCanvas.fill(CGRect(x: x, y: documentHeight - 1 - row, width: length, height: 1))
        }
        let document = documentCanvas.makeImage()!
        let tiny = document.cropping(to: CGRect(x: 0, y: 0, width: 4, height: 6))!
        let tinyFrame = ScrollCaptureAlignment.Frame(tiny)!
        precondition(ScrollCaptureAlignment.find(
            previous: tinyFrame, current: tinyFrame, keepingFrom: 0, excludeFixedEdges: true
        ) == nil, "窄小选区仍可保留首帧")
        let footerColor = CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)

        func frame(at start: Int) -> ScrollCaptureAlignment.Frame {
            let source = document.cropping(to: CGRect(x: 0, y: start, width: width, height: height))!
            let context = canvas(height: height)
            context.draw(source, in: CGRect(x: 0, y: 0, width: width, height: height))
            context.setFillColor(footerColor)
            context.fill(CGRect(x: 0, y: 0, width: width, height: footer))
            context.setFillColor(CGColor(gray: 0.5, alpha: 1))
            context.fill(CGRect(x: 0, y: height - header, width: width, height: header))
            return ScrollCaptureAlignment.Frame(context.makeImage()!)!
        }

        var previous = frame(at: 0)
        precondition(ScrollCaptureAlignment.find(previous: previous, current: previous, keepingFrom: 0, excludeFixedEdges: true) == nil)
        var cursor = 0
        var origin = 0
        var strips = [ScrollCaptureStrip]()

        for offset in [1, 8, 61, 167, 247, 14] {
            let next = frame(at: origin + offset)
            guard let alignment = ScrollCaptureAlignment.find(
                previous: previous, current: next, keepingFrom: cursor, excludeFixedEdges: true
            ), alignment.offset == offset else { preconditionFailure("滚动位移错误：\(offset)") }
            precondition(alignment.seam <= height - footer && alignment.seam - offset >= header)
            if alignment.seam > cursor {
                strips.append(ScrollCaptureStrip.make(from: previous.image, rows: cursor..<alignment.seam)!)
            }
            cursor = alignment.seam - offset
            origin += offset
            previous = next
        }

        let reversed = frame(at: origin - 61)
        precondition(ScrollCaptureAlignment.find(previous: previous, current: reversed, keepingFrom: cursor, excludeFixedEdges: true) == nil)
        let tail = previous.image.cropping(to: CGRect(x: 0, y: cursor, width: width, height: height - cursor))!
        let size = CGSize(width: width, height: height + origin)
        let result = ScrollCaptureStrip.render(strips, tail: tail, size: size, isPreview: false)!
        let bitmap = NSBitmapImageRep(cgImage: result)
        let documentBitmap = NSBitmapImageRep(cgImage: document)
        precondition(result.width == width && result.height == height + origin)
        var actual = [0, 0, 0, 0]
        var expected = actual
        for y in header..<(result.height - footer) {
            for x in stride(from: 0, to: width, by: 7) {
                bitmap.getPixel(&actual, atX: x, y: y)
                documentBitmap.getPixel(&expected, atX: x, y: y)
                precondition(actual == expected, "正文像素不一致：\(x), \(y)")
            }
        }
        for y in (result.height - footer)..<result.height {
            bitmap.getPixel(&actual, atX: width / 2, y: y)
            precondition(actual == [255, 0, 0, 255])
        }
        print("滚动对齐：固定头尾各一次，6 个位移、反向滚动、重复帧及正文像素检查通过")
    }
}
