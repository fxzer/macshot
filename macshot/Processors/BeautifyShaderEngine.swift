import Cocoa
import Metal
import simd

/// GPU uniform layout matching `BeautifyShaderUniforms` in `BeautifyGradientShader.metal`.
struct BeautifyShaderUniforms {
    var size: SIMD2<UInt32>
    var baseLab: SIMD4<Float>
    var lobePosRad: (SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>)
    var lobeLab: (SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>)
    var fxParams: SIMD4<Float>
    var keyLight: SIMD4<Float>
}

/// Renders wide-gamut Display P3 2D organic gradients in OKLab color space using Metal,
/// with Interleaved Gradient Noise (IGN) triangular dithering and subtle film grain.
nonisolated final class BeautifyShaderEngine {
    static let shared = BeautifyShaderEngine()

    private let lock = NSLock()
    private var initialized = false
    private var device: MTLDevice?
    private var commandQueue: MTLCommandQueue?
    private var pipeline: MTLComputePipelineState?

    private init() {}

    private func ensurePipeline() -> (MTLDevice, MTLCommandQueue, MTLComputePipelineState)? {
        lock.lock()
        defer { lock.unlock() }

        if initialized {
            if let device, let commandQueue, let pipeline {
                return (device, commandQueue, pipeline)
            }
            return nil
        }
        initialized = true

        guard let dev = MTLCreateSystemDefaultDevice(),
              let queue = dev.makeCommandQueue() else {
            return nil
        }

        let library: MTLLibrary? = {
            if let defaultLib = dev.makeDefaultLibrary(),
               defaultLib.functionNames.contains("beautifyOKLabGradient") {
                return defaultLib
            }
            let bundle = Bundle(for: BeautifyShaderEngine.self)
            if let url = bundle.url(forResource: "default", withExtension: "metallib"),
               let lib = try? dev.makeLibrary(URL: url) {
                return lib
            }
            return nil
        }()

        guard let fn = library?.makeFunction(name: "beautifyOKLabGradient"),
              let pso = try? dev.makeComputePipelineState(function: fn) else {
            return nil
        }

        self.device = dev
        self.commandQueue = queue
        self.pipeline = pso
        return (dev, queue, pso)
    }

    func render(
        shader: BeautifyShaderDef,
        width: Int,
        height: Int,
        grainIntensity: Float
    ) -> CGImage? {
        let w = max(width, 1)
        let h = max(height, 1)

        guard let (device, queue, pipeline) = ensurePipeline() else {
            return nil
        }

        let texDesc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba8Unorm,
            width: w,
            height: h,
            mipmapped: false
        )
        texDesc.usage = [.shaderWrite]
        texDesc.storageMode = .shared

        guard let texture = device.makeTexture(descriptor: texDesc),
              let cmdBuffer = queue.makeCommandBuffer(),
              let encoder = cmdBuffer.makeComputeCommandEncoder() else {
            return nil
        }

        var uniforms = buildUniforms(shader: shader, width: w, height: h, grainIntensity: grainIntensity)

        encoder.setComputePipelineState(pipeline)
        encoder.setTexture(texture, index: 0)
        encoder.setBytes(&uniforms, length: MemoryLayout<BeautifyShaderUniforms>.stride, index: 0)

        let tgWidth = max(1, min(pipeline.threadExecutionWidth, 16))
        let tgHeight = max(1, min(pipeline.maxTotalThreadsPerThreadgroup / tgWidth, 16))
        let threadsPerGroup = MTLSize(width: tgWidth, height: tgHeight, depth: 1)
        let threadgroups = MTLSize(
            width: (w + tgWidth - 1) / tgWidth,
            height: (h + tgHeight - 1) / tgHeight,
            depth: 1
        )
        encoder.dispatchThreadgroups(threadgroups, threadsPerThreadgroup: threadsPerGroup)
        encoder.endEncoding()

        cmdBuffer.commit()
        cmdBuffer.waitUntilCompleted()

        if cmdBuffer.status != .completed {
            return nil
        }

        let bytesPerRow = w * 4
        var data = Data(count: bytesPerRow * h)
        data.withUnsafeMutableBytes { rawBuf in
            guard let ptr = rawBuf.baseAddress else { return }
            texture.getBytes(
                ptr,
                bytesPerRow: bytesPerRow,
                from: MTLRegionMake2D(0, 0, w, h),
                mipmapLevel: 0
            )
        }

        guard let provider = CGDataProvider(data: data as CFData),
              let p3 = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpace(name: CGColorSpace.sRGB) else {
            return nil
        }

        return CGImage(
            width: w,
            height: h,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: bytesPerRow,
            space: p3,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        )
    }

    private func buildUniforms(
        shader: BeautifyShaderDef,
        width: Int,
        height: Int,
        grainIntensity: Float
    ) -> BeautifyShaderUniforms {
        let base = Self.displayP3ToOKLab(shader.baseColor)

        func lobePos(_ index: Int) -> SIMD4<Float> {
            guard !shader.lobes.isEmpty else { return SIMD4<Float>(0.5, 0.5, 0.5, 0.5) }
            let l = shader.lobes[min(index, shader.lobes.count - 1)]
            return SIMD4<Float>(l.x, l.y, l.rx, l.ry)
        }

        func lobeColor(_ index: Int) -> SIMD4<Float> {
            guard index < shader.lobes.count else { return .zero }
            let l = shader.lobes[index]
            let lab = Self.displayP3ToOKLab(l.color)
            return SIMD4<Float>(lab.x, lab.y, lab.z, l.weight)
        }

        return BeautifyShaderUniforms(
            size: SIMD2<UInt32>(UInt32(width), UInt32(height)),
            baseLab: SIMD4<Float>(base.x, base.y, base.z, shader.warpAmp),
            lobePosRad: (lobePos(0), lobePos(1), lobePos(2), lobePos(3), lobePos(4)),
            lobeLab: (lobeColor(0), lobeColor(1), lobeColor(2), lobeColor(3), lobeColor(4)),
            fxParams: SIMD4<Float>(grainIntensity, shader.vignetteAmp, 1.0 / 255.0, 3.7),
            keyLight: SIMD4<Float>(shader.keyLight.x, shader.keyLight.y, shader.keyLight.intensity, shader.keyLight.radius)
        )
    }

    /// Converts an encoded Display P3 RGB triplet to perceptual OKLab `(L, a, b)`.
    static func displayP3ToOKLab(_ p3: SIMD3<Float>) -> SIMD3<Float> {
        func oetfInverse(_ c: Float) -> Float {
            c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }

        let lr = oetfInverse(p3.x)
        let lg = oetfInverse(p3.y)
        let lb = oetfInverse(p3.z)

        // Linear Display P3 -> Linear sRGB (exact inverse of shader's M_srgb_to_p3)
        let sr = 1.2247455 * lr - 0.2249044 * lg
        let sg = -0.0420581 * lr + 1.0420810 * lg
        let sb = -0.0196422 * lr - 0.0786549 * lg + 1.0985372 * lb

        let l = cbrtf(0.4122214708 * sr + 0.5363325363 * sg + 0.0514459929 * sb)
        let m = cbrtf(0.2119034982 * sr + 0.6806995451 * sg + 0.1073969566 * sb)
        let s = cbrtf(0.0883024619 * sr + 0.2817188376 * sg + 0.6299787005 * sb)

        return SIMD3<Float>(
            0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s,
            1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s,
            0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s
        )
    }
}
