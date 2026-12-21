import AppKit
import Foundation

private func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
    if !condition() {
        fputs("FAIL: \(message)\n", stderr)
        exit(1)
    }
}

private func makeSolidImage(width: Int, height: Int, r: CGFloat, g: CGFloat, b: CGFloat) -> (NSImage, CGImage) {
    let cs = CGColorSpace(name: CGColorSpace.sRGB)!
    let ctx = CGContext(
        data: nil,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: width * 4,
        space: cs,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    ctx.setFillColor(CGColor(colorSpace: cs, components: [r, g, b, 1.0])!)
    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
    let cg = ctx.makeImage()!
    return (NSImage(cgImage: cg, size: NSSize(width: width, height: height)), cg)
}

private func samplePixel(_ cg: CGImage, x: Int, y: Int) -> (r: Int, g: Int, b: Int) {
    let cs = CGColorSpace(name: CGColorSpace.sRGB)!
    var pixel: [UInt8] = [0, 0, 0, 0]
    let ctx = CGContext(
        data: &pixel,
        width: 1,
        height: 1,
        bitsPerComponent: 8,
        bytesPerRow: 4,
        space: cs,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    ctx.draw(cg, in: CGRect(x: -x, y: -y, width: cg.width, height: cg.height))
    return (Int(pixel[0]), Int(pixel[1]), Int(pixel[2]))
}

private func savePNG(_ cg: CGImage, to url: URL) throws {
    let rep = NSBitmapImageRep(cgImage: cg)
    guard let data = rep.representation(using: .png, properties: [:]) else {
        throw NSError(domain: "BeautifyWallpaperTests", code: 1)
    }
    try data.write(to: url)
}

@main
struct BeautifyWallpaperTests {
    static func main() throws {
        // 1. Sentinel indices and style normalization
        expect(BeautifyConfig.customImageStyleIndex == -1, "customImageStyleIndex must stay -1 for UserDefaults compatibility")
        expect(BeautifyConfig.wallpaperStyleIndex == -2, "wallpaperStyleIndex must be -2")
        expect(BeautifyConfig.normalizedGradientIndex(0) == 0, "index 0 normalized")
        expect(BeautifyConfig.normalizedGradientIndex(-1) == beautifyStyles.count - 1, "negative index wraps safely")
        expect(BeautifyConfig.normalizedGradientIndex(-2) == beautifyStyles.count - 2, "-2 wraps safely")
        expect(BeautifyConfig.normalizedGradientIndex(beautifyStyles.count + 3) == 3, "overflow index wraps safely")

        var wallpaperCfg = BeautifyConfig(styleIndex: BeautifyConfig.wallpaperStyleIndex)
        expect(wallpaperCfg.isWallpaperBackground, "wallpaper flag true for -2")
        expect(!wallpaperCfg.isCustomImageBackground, "custom flag false for -2")
        expect(wallpaperCfg.usesImageBackground, "usesImageBackground true for -2")
        expect(!wallpaperCfg.isCustomBackground, "isCustomBackground false when image not loaded yet")
        _ = wallpaperCfg.style // must not crash on -2

        let customCfg = BeautifyConfig(styleIndex: BeautifyConfig.customImageStyleIndex)
        expect(customCfg.isCustomImageBackground, "custom flag true for -1")
        expect(!customCfg.isWallpaperBackground, "wallpaper flag false for -1")
        expect(customCfg.usesImageBackground, "usesImageBackground true for -1")

        let gradCfg = BeautifyConfig(styleIndex: 5)
        expect(!gradCfg.usesImageBackground, "gradient mode does not use image background")
        expect(gradCfg.style.name == beautifyStyles[5].name, "gradient style preserved")

        // 2. scaledPixelSize capping and aspect preservation
        let s1 = BeautifyWallpaperProvider.scaledPixelSize(width: 1920, height: 1080, scale: 1.0, maxPixel: 2560)
        expect(s1.width == 1920 && s1.height == 1080, "1080p 1x unchanged")

        let s2 = BeautifyWallpaperProvider.scaledPixelSize(width: 3000, height: 2000, scale: 2.0, maxPixel: 2560)
        expect(s2.width == 2560 && s2.height == 1707, "6K landscape capped to 2560 preserving aspect ratio, got \(s2)")

        let s3 = BeautifyWallpaperProvider.scaledPixelSize(width: 1080, height: 1920, scale: 2.0, maxPixel: 2560)
        expect(s3.height == 2560 && s3.width == 1440, "portrait capped on height, got \(s3)")

        let s4 = BeautifyWallpaperProvider.scaledPixelSize(width: 0, height: 0, scale: 0, maxPixel: 2560)
        expect(s4.width == 1 && s4.height == 1, "degenerate size clamped to 1x1")

        // 3. Downsampled file loader
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("macshot-wp-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let (_, largeCG) = makeSolidImage(width: 800, height: 400, r: 0.1, g: 0.75, b: 0.3)
        let pngURL = tempDir.appendingPathComponent("wp.png")
        try savePNG(largeCG, to: pngURL)

        let missing = BeautifyWallpaperProvider.loadDesktopFileImage(at: tempDir.appendingPathComponent("missing.png"))
        expect(missing == nil, "missing file returns nil")

        let downsampled = BeautifyWallpaperProvider.loadDesktopFileImage(at: pngURL, maxPixelSize: 200)
        expect(downsampled != nil, "valid png loads")
        expect(downsampled!.width == 200 && downsampled!.height == 100, "downsampled size expected 200x100, got \(downsampled!.width)x\(downsampled!.height)")

        // 4. Square thumbnail generation
        let thumb = BeautifyWallpaperProvider.makeSquareThumbnail(from: largeCG, pixelSize: 64)
        expect(thumb != nil && thumb!.width == 64 && thumb!.height == 64, "thumbnail must be exact 64x64")

        // 5. BeautifyRenderer output with wallpaper background (green) vs gradient background
        let (screenshot, _) = makeSolidImage(width: 120, height: 80, r: 1.0, g: 1.0, b: 1.0)
        let (greenWallpaper, _) = makeSolidImage(width: 400, height: 200, r: 0.05, g: 0.85, b: 0.15)

        wallpaperCfg.mode = .rounded
        wallpaperCfg.padding = 24
        wallpaperCfg.cornerRadius = 8
        wallpaperCfg.shadowRadius = 0
        wallpaperCfg.customBackgroundImage = greenWallpaper
        wallpaperCfg.backgroundBlur = 0
        wallpaperCfg.prepareBackgroundCache(blurFunction: BeautifyRenderer.applyGaussianBlur)
        expect(wallpaperCfg.isCustomBackground, "isCustomBackground true once wallpaper image is set")
        expect(wallpaperCfg.cachedBackgroundCGImage != nil, "cachedBackgroundCGImage populated")

        let renderedWallpaper = BeautifyRenderer.render(image: screenshot, config: wallpaperCfg)
        expect(renderedWallpaper.size.width == 168 && renderedWallpaper.size.height == 128, "rounded wallpaper size expected 168x128, got \(renderedWallpaper.size)")
        let wpCG = renderedWallpaper.cgImage(forProposedRect: nil, context: nil, hints: nil)!
        let cornerPx = samplePixel(wpCG, x: 4, y: 4)
        expect(cornerPx.g > cornerPx.r + 100 && cornerPx.g > cornerPx.b + 100, "wallpaper border should be green, got \(cornerPx)")

        // Window mode adds 28pt title bar height
        wallpaperCfg.mode = .window
        let renderedWindow = BeautifyRenderer.render(image: screenshot, config: wallpaperCfg)
        expect(renderedWindow.size.width == 168 && renderedWindow.size.height == 156, "window wallpaper size expected 168x156, got \(renderedWindow.size)")

        // Blur path keeps valid output and green hue
        wallpaperCfg.backgroundBlur = 12
        wallpaperCfg.prepareBackgroundCache(blurFunction: BeautifyRenderer.applyGaussianBlur)
        let renderedBlurred = BeautifyRenderer.render(image: screenshot, config: wallpaperCfg)
        let blurCG = renderedBlurred.cgImage(forProposedRect: nil, context: nil, hints: nil)!
        let blurCorner = samplePixel(blurCG, x: 4, y: 4)
        expect(blurCorner.g > blurCorner.r + 100 && blurCorner.g > blurCorner.b + 100, "blurred wallpaper border should remain green, got \(blurCorner)")

        // Gradient option still renders cleanly without wallpaper image
        var gradientOnly = BeautifyConfig(mode: .rounded, styleIndex: 0, padding: 24, cornerRadius: 8, shadowRadius: 0)
        gradientOnly.customBackgroundImage = nil
        let renderedGradient = BeautifyRenderer.render(image: screenshot, config: gradientOnly)
        expect(renderedGradient.size.width == 168 && renderedGradient.size.height == 128, "gradient render size preserved")
        let gradCG = renderedGradient.cgImage(forProposedRect: nil, context: nil, hints: nil)!
        let gradCorner = samplePixel(gradCG, x: 4, y: 4)
        expect(gradCorner != cornerPx, "gradient border differs from green wallpaper border")

        print("PASS: BeautifyWallpaperTests")
    }
}
