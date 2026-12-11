import CoreGraphics
import Vision

nonisolated struct ScrollCaptureAlignment {
    let offset: Int
    // 拼接行使用上一帧的坐标。下一帧的同一行是 seam - offset。
    let seam: Int

    struct Frame {
        let image: CGImage
        fileprivate let samples: [UInt8]
        fileprivate let columns: Int

        init?(_ image: CGImage) {
            let margin = min(image.width / 12, 32)
            let width = image.width - margin * 2
            let columns = min(width, 128)
            guard let interior = image.cropping(to: CGRect(x: margin, y: 0, width: width, height: image.height)),
                  let context = CGContext(
                    data: nil, width: columns, height: image.height, bitsPerComponent: 8,
                    bytesPerRow: columns, space: CGColorSpaceCreateDeviceGray(),
                    bitmapInfo: CGImageAlphaInfo.none.rawValue
                  ), let data = context.data else { return nil }
            context.interpolationQuality = .medium
            context.draw(interior, in: CGRect(x: 0, y: 0, width: columns, height: image.height))
            self.image = image
            self.columns = columns
            samples = Array(UnsafeBufferPointer(start: data.assumingMemoryBound(to: UInt8.self), count: columns * image.height))
        }
    }

    private struct Candidate {
        let offset: Int
        let cost: Double
    }

    static func find(previous: Frame, current: Frame, keepingFrom: Int, excludeFixedEdges: Bool) -> Self? {
        let height = previous.image.height
        guard previous.columns >= 8, height >= 12,
              previous.image.width == current.image.width, height == current.image.height,
              previous.samples != current.samples else { return nil }

        let upperOffset = height - max(8, height / 7)
        guard upperOffset >= 1 else { return nil }
        let edgeInset = excludeFixedEdges ? height / 6 : 0

        // Vision 给出候选位移，像素重叠才决定是否拼接。
        var offsets = Set<Int>()
        for inset in edgeInset > 0 ? [edgeInset, 0] : [0] {
            guard let guess = estimate(previous: previous.image, current: current.image, inset: inset) else { continue }
            for offset in (guess - 2)...(guess + 2) where offset > 0 && offset <= upperOffset {
                offsets.insert(offset)
            }
            if let best = bestCandidate(previous: previous, current: current, offsets: offsets,
                                        keepingFrom: keepingFrom, edgeInset: edgeInset), best.cost <= 0.15 {
                return best.alignment
            }
        }

        // 纯色背景、固定栏、滚动幅度超过中段高度时，Vision 可能没有有效候选。
        // 用较稀的横向采样扫描每个整数偏移，再用密集像素核对最佳的一组。
        let candidates = (1...upperOffset).compactMap {
            score(previous: previous, current: current, offset: $0, edgeInset: edgeInset, coarse: true)
        }.sorted { $0.cost < $1.cost }
        let finalists = Set(candidates.prefix(10).map(\.offset)).union(offsets)
        return bestCandidate(previous: previous, current: current, offsets: finalists,
                             keepingFrom: keepingFrom, edgeInset: edgeInset)?.alignment
    }

    private static func bestCandidate(previous: Frame, current: Frame, offsets: Set<Int>,
                                      keepingFrom: Int, edgeInset: Int) -> (alignment: Self, cost: Double)? {
        let candidates = offsets.compactMap {
            score(previous: previous, current: current, offset: $0, edgeInset: edgeInset, coarse: false)
        }.sorted { $0.cost < $1.cost }
        guard let best = candidates.first else { return nil }
        // 纹理周期性重复时，两个明显不同的位移可能都看起来正确。
        if let competing = candidates.first(where: { abs($0.offset - best.offset) > 2 }),
           competing.cost <= best.cost + 0.025 { return nil }
        guard let seam = seam(previous: previous, current: current, offset: best.offset,
                              keepingFrom: keepingFrom, edgeInset: edgeInset) else { return nil }
        return (Self(offset: best.offset, seam: seam), best.cost)
    }

    private static func estimate(previous: CGImage, current: CGImage, inset: Int) -> Int? {
        let margin = min(previous.width / 10, 64)
        let band = CGRect(x: margin, y: inset, width: previous.width - margin * 2, height: previous.height - inset * 2)
        guard let target = previous.cropping(to: band), let source = current.cropping(to: band) else { return nil }
        let request = VNTranslationalImageRegistrationRequest(targetedCGImage: target)
        let handler = VNImageRequestHandler(cgImage: source, options: [:])
        guard (try? handler.perform([request])) != nil,
              let transform = (request.results?.first as? VNImageTranslationAlignmentObservation)?.alignmentTransform,
              transform.ty.isFinite, abs(transform.tx) <= 2, abs(transform.ty) <= CGFloat(previous.height) else { return nil }
        return Int(transform.ty.rounded())
    }

    private static func score(previous: Frame, current: Frame, offset: Int,
                              edgeInset: Int, coarse: Bool) -> Candidate? {
        let height = previous.image.height
        let trim = min(edgeInset, (height - offset) / 5)
        let start = offset + trim
        let end = height - trim
        let rowStep = max(1, (end - start) / (coarse ? 60 : 180))
        let columnStep = coarse ? 4 : 1
        let columns = (previous.columns + columnStep - 1) / columnStep
        var improvement = 0
        var error = 0
        var usefulRows = 0
        var samples = 0
        for row in stride(from: start, to: end, by: rowStep) {
            let aligned = difference(previous, row, current, row - offset, step: columnStep)
            let stationary = difference(previous, row, current, row, step: columnStep)
            // 纯色背景和固定控件不提供平移证据。
            if stationary > aligned + columns {
                if aligned <= columns * 2 { usefulRows += 1 }
                improvement += stationary - aligned
            }
            error += aligned
            samples += columns
        }
        guard usefulRows >= 2, improvement > error, samples > 0 else { return nil }
        let cost = Double(error) / Double(samples)
        guard coarse || cost <= 6 || usefulRows * 3 >= samples / columns else { return nil }
        return Candidate(offset: offset, cost: cost)
    }

    private static func seam(previous: Frame, current: Frame, offset: Int,
                             keepingFrom: Int, edgeInset: Int) -> Int? {
        let height = previous.image.height
        let lower = max(offset, keepingFrom)
        let upper = height
        guard lower < upper else { return nil }

        // 优先从两帧重叠区中部接图。这里能避开边缘的固定工具栏、遮罩和浮动按钮。
        // 边界落在固定控件或动画上时，从附近寻找连续一致的行再接。
        let ideal = max(lower, offset + (height - offset) * 2 / 5)
        let center = min(upper - 1, max(lower, ideal))
        let radius = max(4, (upper - lower) * 3 / 8)
        let preferredLower = min(center, max(lower, offset + edgeInset / 2))
        let preferredUpper = max(center, min(upper - 1, height - edgeInset / 2))
        for distance in 0...radius {
            for row in [center - distance, center + distance] where row >= preferredLower && row <= preferredUpper {
                let from = max(offset, row - 3)
                let to = min(height - 1, row + 3)
                if (from...to).allSatisfy({ difference(previous, $0, current, $0 - offset) <= previous.columns * 2 }) {
                    return row
                }
            }
        }
        return nil
    }

    private static func difference(_ first: Frame, _ firstRow: Int, _ second: Frame, _ secondRow: Int, step: Int = 1) -> Int {
        let cols = first.columns
        let a = firstRow * cols
        let b = secondRow * cols
        return first.samples.withUnsafeBufferPointer { firstBuf in
            second.samples.withUnsafeBufferPointer { secondBuf in
                guard let fp = firstBuf.baseAddress, let sp = secondBuf.baseAddress else { return 0 }
                var total = 0
                var column = 0
                while column < cols {
                    total += abs(Int(fp[a + column]) - Int(sp[b + column]))
                    column += step
                }
                return total
            }
        }
    }
}
