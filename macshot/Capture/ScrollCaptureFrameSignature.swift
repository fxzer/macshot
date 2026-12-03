import CoreGraphics

/// 基于 8×8 分块原生像素哈希的滚动停稳签名：
/// - 直接读取原始像素缓冲，零 CGContext 分配与整帧拷贝；
/// - 原生分辨率采样避免下采样模糊，1px 稀疏文本滚动也不会误判停稳；
/// - 仅按含内容分块的多数一致判定，可豁免闪烁光标与局部小动图。
nonisolated struct ScrollCaptureFrameSignature: Sendable {
    private static let gridCols = 8
    private static let gridRows = 8
    private static let samplesPerTileX = 16
    private static let samplesPerTileY = 16

    let sourceWidth: Int
    let sourceHeight: Int
    private let tileHashes: [UInt64]
    private let tileUniform: [Bool]

    init?(_ image: CGImage) {
        let width = image.width
        let height = image.height
        guard width > 0, height > 0,
              image.bitsPerComponent == 8,
              image.bitsPerPixel == 32,
              let data = image.dataProvider?.data,
              let basePtr = CFDataGetBytePtr(data) else {
            return nil
        }

        let bytesPerRow = image.bytesPerRow
        let dataLength = CFDataGetLength(data)
        guard bytesPerRow >= width * 4, dataLength >= (height - 1) * bytesPerRow + width * 4 else {
            return nil
        }

        let tileCount = Self.gridCols * Self.gridRows
        var hashes = [UInt64](repeating: 0, count: tileCount)
        var uniform = [Bool](repeating: true, count: tileCount)

        for ty in 0..<Self.gridRows {
            let y0 = ty * height / Self.gridRows
            let y1 = max(y0 + 1, (ty + 1) * height / Self.gridRows)
            let tileH = y1 - y0
            let syCount = min(Self.samplesPerTileY, tileH)

            for tx in 0..<Self.gridCols {
                let x0 = tx * width / Self.gridCols
                let x1 = max(x0 + 1, (tx + 1) * width / Self.gridCols)
                let tileW = x1 - x0
                let sxCount = min(Self.samplesPerTileX, tileW)

                var hash: UInt64 = 14_695_981_039_346_656_037
                var firstPixel: UInt32 = 0
                var hasFirst = false
                var isUniform = true

                for sy in 0..<syCount {
                    let y = y0 + (sy * tileH) / syCount
                    let rowPtr = basePtr.advanced(by: y * bytesPerRow)
                    for sx in 0..<sxCount {
                        let x = x0 + (sx * tileW) / sxCount
                        let pxPtr = rowPtr.advanced(by: x * 4)
                        let pixel = UInt32(pxPtr[0])
                            | (UInt32(pxPtr[1]) << 8)
                            | (UInt32(pxPtr[2]) << 16)
                            | (UInt32(pxPtr[3]) << 24)
                        if !hasFirst {
                            firstPixel = pixel
                            hasFirst = true
                        } else if pixel != firstPixel {
                            isUniform = false
                        }
                        hash ^= UInt64(pixel)
                        hash &*= 1_099_511_628_211
                    }
                }

                let index = ty * Self.gridCols + tx
                hashes[index] = hash
                uniform[index] = isUniform
            }
        }

        sourceWidth = width
        sourceHeight = height
        tileHashes = hashes
        tileUniform = uniform
    }

    func isStable(comparedTo previous: Self) -> Bool {
        guard sourceWidth == previous.sourceWidth, sourceHeight == previous.sourceHeight else { return false }

        var activeTiles = 0
        var changedTiles = 0
        for index in tileHashes.indices {
            let changed = tileHashes[index] != previous.tileHashes[index]
            if changed || !tileUniform[index] || !previous.tileUniform[index] {
                activeTiles += 1
            }
            if changed {
                changedTiles += 1
            }
        }
        if changedTiles == 0 { return true }
        // 豁免局部光标或小动图（最多占含内容分块的 1/8 且不超过 8 块）；
        // 只要画面发生整体滚动，绝大部分含内容分块都会变化，直接判定未停稳。
        let allowedChanges = activeTiles >= 4 ? max(1, min(8, activeTiles / 8)) : 0
        return changedTiles <= allowedChanges
    }
}
