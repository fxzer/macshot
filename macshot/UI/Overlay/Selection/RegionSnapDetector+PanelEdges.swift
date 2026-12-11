extension RegionSnapDetector {
    /// 在同色内腔填充前识别带连续外边的面板，避免标题栏和正文间的浅色分隔线截断选区。
    nonisolated static func panelBounds(in bitmap: Bitmap, x: Int, y: Int, clip: ClipBounds) -> ClipBounds? {
        let minimumSide = 36
        guard clip.width > minimumSide, clip.height >= minimumSide else { return nil }

        func isPanelColor(_ pixel: RGB, like seed: RGB) -> Bool {
            matchesColor(pixel, seed, channelMax: 20, manhattanMax: 54)
        }

        func hasContrast(_ inside: RGB, _ outside: RGB) -> Bool {
            !matchesColor(inside, outside, channelMax: 31, manhattanMax: 75)
        }

        // 鼠标可能压在文字或图标上，改用邻近行找底色，两侧外边和最终矩形仍须包住真实鼠标位置。
        for offset in [0, -6, 6, -14, 14] {
            let row = y + offset
            guard row >= clip.minY, row <= clip.maxY else { continue }
            let seed = rgbAt(bitmap, x, row)
            var left = x
            var right = x
            while left > clip.minX, isPanelColor(rgbAt(bitmap, left - 1, row), like: seed) { left -= 1 }
            while right < clip.maxX, isPanelColor(rgbAt(bitmap, right + 1, row), like: seed) { right += 1 }
            let width = right - left + 1
            guard left > clip.minX, right < clip.maxX, width >= minimumSide else { continue }

            // 外侧是同一层背景，避免把封面内部的大色块或页面分栏截成独立矩形。
            let outsideLeft = rgbAt(bitmap, left - 1, row)
            let outsideRight = rgbAt(bitmap, right + 1, row)
            guard hasContrast(seed, outsideLeft), hasContrast(seed, outsideRight),
                  matchesColor(outsideLeft, outsideRight, channelMax: 32, manhattanMax: 78)
            else { continue }

            func sideEdgesContinue(at row: Int) -> Bool {
                let insideLeft = rgbAt(bitmap, left, row)
                let insideRight = rgbAt(bitmap, right, row)
                return isPanelColor(insideLeft, like: seed) && isPanelColor(insideRight, like: seed)
                    && hasContrast(insideLeft, rgbAt(bitmap, left - 1, row))
                    && hasContrast(insideRight, rgbAt(bitmap, right + 1, row))
            }

            var rowsInOtherSections = 0
            func verticalEnd(step: Int, limit: Int) -> Int? {
                var end = row
                var next = row + step
                // 容忍最多 2 行断口，例如边缘的抗锯齿或背景文字经过外侧。
                while next != limit + step, abs(next - end) <= 3 {
                    if sideEdgesContinue(at: next) {
                        end = next
                        if !matchesColor(rgbAt(bitmap, left, next), seed, channelMax: 7, manhattanMax: 19),
                           !matchesColor(rgbAt(bitmap, right, next), seed, channelMax: 7, manhattanMax: 19) {
                            rowsInOtherSections += 1
                        }
                    }
                    next += step
                }
                if end == limit { return limit }

                // 圆角会让竖边比横边先结束，从中段多处验证真正的横向外边。
                for distance in 0...6 {
                    let insideY = end + distance * step
                    let outsideY = insideY + step
                    guard outsideY >= clip.minY, outsideY <= clip.maxY else { break }
                    var edgeCount = 0
                    for fraction in 1...5 {
                        let sampleX = left + width * fraction / 6
                        let inside = rgbAt(bitmap, sampleX, insideY)
                        if isPanelColor(inside, like: seed),
                           hasContrast(inside, rgbAt(bitmap, sampleX, outsideY)) {
                            edgeCount += 1
                        }
                    }
                    if edgeCount >= 4 { return insideY }
                }
                return nil
            }

            // 只提升跨越内部色带的面板，保留单色块原有的媒体/卡片连通识别。
            guard let top = verticalEnd(step: -1, limit: clip.minY),
                  let bottom = verticalEnd(step: 1, limit: clip.maxY),
                  rowsInOtherSections >= 8,
                  top > clip.minY || bottom < clip.maxY,
                  top <= y, y <= bottom, bottom - top + 1 >= minimumSide
            else { continue }

            return ClipBounds(minX: left, maxX: right, minY: top, maxY: bottom)
        }
        return nil
    }
}
