import Cocoa

class BeautifyRenderer {

    private static let ciContextLock = NSLock()
    private static var _sharedCIContext: CIContext?

    /// Shared CIContext — reused across blur operations.
    /// `.cacheIntermediates: false` prevents CoreImage from holding tens of megabytes of
    /// half-float RGhA IOSurfaces after capture/editing ends.
    static var sharedCIContext: CIContext {
        ciContextLock.lock()
        defer { ciContextLock.unlock() }
        if let existing = _sharedCIContext {
            return existing
        }
        let linearP3 = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)
        let p3 = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()
        let ctx = CIContext(options: [
            .useSoftwareRenderer: false,
            .cacheIntermediates: false,
            .workingColorSpace: linearP3 ?? p3,
            .outputColorSpace: p3,
        ])
        _sharedCIContext = ctx
        return ctx
    }

    /// Release GPU/IOSurface caches held by `sharedCIContext` without lazily initializing it,
    /// and evict full-size procedural background canvases and cached wallpapers to reclaim memory.
    static func clearCachesIfInitialized() {
        ciContextLock.lock()
        let ctx = _sharedCIContext
        ciContextLock.unlock()
        ctx?.clearCaches()
        clearBackgroundCache()
        BeautifyWallpaperProvider.clearCache()
    }

    /// Apply Gaussian blur to a CGImage and return the blurred result.
    /// Returns nil if the filter fails.
    static func applyGaussianBlur(to cgImage: CGImage, radius: CGFloat) -> CGImage? {
        let ci = CIImage(cgImage: cgImage)
        guard let filter = CIFilter(name: "CIGaussianBlur") else { return nil }
        filter.setValue(ci.clampedToExtent(), forKey: kCIInputImageKey)
        filter.setValue(radius, forKey: kCIInputRadiusKey)
        guard let output = filter.outputImage else { return nil }
        return sharedCIContext.createCGImage(output, from: ci.extent)
    }

    // MARK: - Render

    static func render(image: NSImage, config: BeautifyConfig) -> NSImage {
        if config.isWindowSnap {
            return renderSnappedWindow(image: image, config: config)
        }
        switch config.mode {
        case .window:
            return renderWindow(image: image, config: config)
        case .rounded:
            return renderRounded(image: image, config: config)
        }
    }

    // MARK: - Procedural OKLab Background Cache

    private struct CachedCanvasEntry {
        let image: CGImage
        let byteCost: Int
    }

    private static let backgroundCacheLock = NSLock()
    /// Small picker swatches (<= 128×128, < 1 MB total) — kept across style switches.
    private static var swatchCache: [String: CGImage] = [:]
    private static var swatchCacheOrder: [String] = []
    private static let swatchCacheLimit = 64
    private static let swatchMaxDimension = 128

    /// Full-size preview/export canvases — bounded by byte budget and cleared on session end.
    private static var canvasCache: [String: CachedCanvasEntry] = [:]
    private static var canvasCacheOrder: [String] = []
    private static var canvasCacheBytes = 0
    private static let canvasCacheMaxEntries = 4
    private static let canvasCacheMaxBytes = 32 * 1024 * 1024

    static func clearBackgroundCache() {
        backgroundCacheLock.lock()
        canvasCache.removeAll()
        canvasCacheOrder.removeAll()
        canvasCacheBytes = 0
        backgroundCacheLock.unlock()
    }

    /// Pre-render the gradient background at exact device pixel dimensions.
    static func prerenderBackground(config: BeautifyConfig, width: Int, height: Int) -> CGImage? {
        if config.isCustomBackground { return nil }
        let count = beautifyStyles.count
        let resolvedIndex = ((config.styleIndex % count) + count) % count
        return renderShaderBackground(
            styleIndex: resolvedIndex,
            width: width,
            height: height,
            grainIntensity: Float(config.grainIntensity)
        )
    }

    /// Render a crisp gradient swatch for picker views.
    static func renderStyleSwatch(at styleIndex: Int, size: CGFloat, scale: CGFloat = 2.0) -> NSImage? {
        let px = max(1, Int((size * max(1.0, scale)).rounded()))
        let count = beautifyStyles.count
        let resolvedIndex = ((styleIndex % count) + count) % count
        guard let cg = renderShaderBackground(
            styleIndex: resolvedIndex,
            width: px,
            height: px,
            grainIntensity: 0.012
        ) else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: size, height: size))
    }

    private static func renderShaderBackground(
        styleIndex: Int,
        width: Int,
        height: Int,
        grainIntensity: Float
    ) -> CGImage? {
        let w = max(width, 1)
        let h = max(height, 1)
        let grainMilli = max(0, Int((grainIntensity * 1000.0).rounded()))
        let key = "\(styleIndex)_\(w)x\(h)_\(grainMilli)"
        let isSwatch = w <= swatchMaxDimension && h <= swatchMaxDimension

        backgroundCacheLock.lock()
        if isSwatch {
            if let cached = swatchCache[key] {
                if let idx = swatchCacheOrder.firstIndex(of: key) {
                    swatchCacheOrder.remove(at: idx)
                    swatchCacheOrder.append(key)
                }
                backgroundCacheLock.unlock()
                return cached
            }
        } else if let cached = canvasCache[key] {
            if let idx = canvasCacheOrder.firstIndex(of: key) {
                canvasCacheOrder.remove(at: idx)
                canvasCacheOrder.append(key)
            }
            backgroundCacheLock.unlock()
            return cached.image
        }
        backgroundCacheLock.unlock()

        let style = beautifyStyles[styleIndex]
        guard let cg = BeautifyShaderEngine.shared.render(
            shader: style.shader,
            width: w,
            height: h,
            grainIntensity: grainIntensity
        ) else {
            return nil
        }

        backgroundCacheLock.lock()
        if isSwatch {
            if swatchCache[key] == nil {
                swatchCacheOrder.append(key)
            }
            swatchCache[key] = cg
            while swatchCacheOrder.count > swatchCacheLimit {
                let oldest = swatchCacheOrder.removeFirst()
                swatchCache.removeValue(forKey: oldest)
            }
        } else {
            let cost = w * h * 4
            if cost <= canvasCacheMaxBytes {
                if let existing = canvasCache.removeValue(forKey: key) {
                    canvasCacheBytes -= existing.byteCost
                    if let idx = canvasCacheOrder.firstIndex(of: key) {
                        canvasCacheOrder.remove(at: idx)
                    }
                }
                canvasCache[key] = CachedCanvasEntry(image: cg, byteCost: cost)
                canvasCacheOrder.append(key)
                canvasCacheBytes += cost
                while canvasCacheOrder.count > canvasCacheMaxEntries || canvasCacheBytes > canvasCacheMaxBytes {
                    guard !canvasCacheOrder.isEmpty else { break }
                    let oldest = canvasCacheOrder.removeFirst()
                    if let removed = canvasCache.removeValue(forKey: oldest) {
                        canvasCacheBytes -= removed.byteCost
                    }
                }
            }
        }
        backgroundCacheLock.unlock()
        return cg
    }

    /// Draw background gradient (or custom image) into `rect`.
    static func drawGradientBackground(
        in rect: NSRect,
        config: BeautifyConfig,
        context: CGContext,
        prerenderedMesh: CGImage? = nil
    ) {
        if config.isCustomBackground {
            drawCustomBackground(in: rect, config: config, context: context)
            return
        }

        if let bgImage = prerenderedMesh {
            context.draw(bgImage, in: rect)
            return
        }

        let t = context.userSpaceToDeviceSpaceTransform
        let scale = max(1.0, hypot(t.a, t.b))
        let pxW = max(1, Int((rect.width * scale).rounded()))
        let pxH = max(1, Int((rect.height * scale).rounded()))
        if let rendered = prerenderBackground(config: config, width: pxW, height: pxH) {
            context.draw(rendered, in: rect)
            return
        }

        // CPU fallback when Metal device is unavailable
        let style = config.style
        let colors = style.stops.map { $0.0.cgColor } as CFArray
        var locations = style.stops.map { $0.1 }
        let cs = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()
        guard let gradient = CGGradient(colorsSpace: cs, colors: colors, locations: &locations) else { return }

        let radians = style.angle * .pi / 180
        let dx = cos(radians)
        let dy = sin(radians)
        let halfW = rect.width / 2
        let halfH = rect.height / 2
        let edgeScale = max(
            abs(dx) > 0.001 ? halfW / abs(dx) : .greatestFiniteMagnitude,
            abs(dy) > 0.001 ? halfH / abs(dy) : .greatestFiniteMagnitude
        )
        let len = min(edgeScale, hypot(halfW, halfH))
        let start = CGPoint(x: rect.midX - dx * len, y: rect.midY - dy * len)
        let end = CGPoint(x: rect.midX + dx * len, y: rect.midY + dy * len)
        context.drawLinearGradient(gradient, start: start, end: end, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    }

    private static func drawCustomBackground(in rect: NSRect, config: BeautifyConfig, context: CGContext) {
        if let cached = config.cachedBackgroundCGImage {
            let drawRect = aspectFillRect(sourceSize: NSSize(width: cached.width, height: cached.height), targetRect: rect)
            context.saveGState()
            context.clip(to: rect)
            context.draw(cached, in: drawRect)
            context.restoreGState()
            return
        }

        guard let bgImage = config.customBackgroundImage else { return }
        var imageToDraw = bgImage
        if config.backgroundBlur > 0,
           let cgImg = bgImage.cgImage(forProposedRect: nil, context: nil, hints: nil),
           let blurredCG = applyGaussianBlur(to: cgImg, radius: config.backgroundBlur) {
            imageToDraw = NSImage(cgImage: blurredCG, size: bgImage.size)
        }
        let drawRect = aspectFillRect(sourceSize: imageToDraw.size, targetRect: rect)
        context.saveGState()
        context.clip(to: rect)
        imageToDraw.draw(in: drawRect, from: .zero, operation: .copy, fraction: 1.0)
        context.restoreGState()
    }

    private static func aspectFillRect(sourceSize: NSSize, targetRect: NSRect) -> NSRect {
        guard sourceSize.width > 0, sourceSize.height > 0 else { return targetRect }
        let fillScale = max(targetRect.width / sourceSize.width, targetRect.height / sourceSize.height)
        let drawW = sourceSize.width * fillScale
        let drawH = sourceSize.height * fillScale
        return NSRect(
            x: targetRect.minX + (targetRect.width - drawW) / 2,
            y: targetRect.minY + (targetRect.height - drawH) / 2,
            width: drawW,
            height: drawH
        )
    }

    // MARK: - Shared Elevation Shadow & Glass Rim

    static func ambientShadowParams(for shadowRadius: CGFloat, isDarkBackground: Bool) -> (blur: CGFloat, offsetY: CGFloat, alpha: CGFloat) {
        let blur = shadowRadius * 1.5
        let offsetY = -min(shadowRadius * 0.5, 14)
        let alpha: CGFloat = isDarkBackground ? 0.45 : 0.22
        return (blur, offsetY, alpha)
    }

    static func shadowBleed(for shadowRadius: CGFloat) -> CGFloat {
        guard shadowRadius > 0 else { return 0 }
        let ambient = ambientShadowParams(for: shadowRadius, isDarkBackground: false)
        return ambient.blur + abs(ambient.offsetY)
    }

    /// Two-layer physical elevation shadow: wide soft ambient shadow + crisp contact shadow.
    static func drawDualShadow(
        around rect: NSRect,
        cornerRadius: CGFloat,
        shadowRadius: CGFloat,
        isDarkBackground: Bool
    ) {
        guard shadowRadius > 0 else { return }
        let shape = NSBezierPath(roundedRect: rect, xRadius: cornerRadius, yRadius: cornerRadius)

        let ambient = ambientShadowParams(for: shadowRadius, isDarkBackground: isDarkBackground)
        NSGraphicsContext.saveGraphicsState()
        let s1 = NSShadow()
        s1.shadowColor = NSColor.black.withAlphaComponent(ambient.alpha)
        s1.shadowBlurRadius = ambient.blur
        s1.shadowOffset = NSSize(width: 0, height: ambient.offsetY)
        s1.set()
        NSColor.white.setFill()
        shape.fill()
        NSGraphicsContext.restoreGraphicsState()

        NSGraphicsContext.saveGraphicsState()
        let s2 = NSShadow()
        s2.shadowColor = NSColor.black.withAlphaComponent(isDarkBackground ? 0.32 : 0.12)
        s2.shadowBlurRadius = max(2, shadowRadius * 0.25)
        s2.shadowOffset = NSSize(width: 0, height: -min(shadowRadius * 0.1, 3))
        s2.set()
        NSColor.white.setFill()
        shape.fill()
        NSGraphicsContext.restoreGraphicsState()
    }

    /// Subtle hairline glass bezel that keeps light cards crisp against bright gradients.
    static func drawGlassRim(
        around rect: NSRect,
        cornerRadius: CGFloat,
        isDarkBackground: Bool
    ) {
        if !isDarkBackground {
            let outerRadius = cornerRadius > 0 ? cornerRadius + 0.25 : 0
            let outer = NSBezierPath(roundedRect: rect.insetBy(dx: -0.25, dy: -0.25), xRadius: outerRadius, yRadius: outerRadius)
            outer.lineWidth = 0.5
            NSColor.black.withAlphaComponent(0.07).setStroke()
            outer.stroke()
        }

        let innerInset: CGFloat = 0.5
        let innerRadius = max(0, cornerRadius - innerInset)
        let inner = NSBezierPath(roundedRect: rect.insetBy(dx: innerInset, dy: innerInset), xRadius: innerRadius, yRadius: innerRadius)
        inner.lineWidth = 1.0
        NSColor.white.withAlphaComponent(isDarkBackground ? 0.22 : 0.65).setStroke()
        inner.stroke()
    }

    /// Draw macOS title bar chrome (background, separator, traffic lights) inside a clipped window rect.
    static func drawWindowChromeBase(in windowRect: NSRect, titleBarHeight: CGFloat = 28) {
        NSColor(white: 0.97, alpha: 1.0).setFill()
        NSBezierPath(rect: windowRect).fill()

        let titleBarRect = NSRect(
            x: windowRect.minX,
            y: windowRect.maxY - titleBarHeight,
            width: windowRect.width,
            height: titleBarHeight
        )
        NSColor(white: 0.94, alpha: 1.0).setFill()
        NSBezierPath(rect: titleBarRect).fill()

        NSColor(white: 0.82, alpha: 1.0).setFill()
        NSBezierPath(rect: NSRect(x: windowRect.minX, y: titleBarRect.minY - 0.5, width: windowRect.width, height: 0.5)).fill()

        let buttonY = titleBarRect.midY
        let buttonRadius: CGFloat = 6
        let buttonStartX = windowRect.minX + 14
        let buttonSpacing: CGFloat = 20

        let trafficLights: [(NSColor, NSColor)] = [
            (NSColor(calibratedRed: 1.0, green: 0.38, blue: 0.35, alpha: 1.0),
             NSColor(calibratedRed: 0.85, green: 0.25, blue: 0.22, alpha: 1.0)),
            (NSColor(calibratedRed: 1.0, green: 0.75, blue: 0.25, alpha: 1.0),
             NSColor(calibratedRed: 0.85, green: 0.60, blue: 0.15, alpha: 1.0)),
            (NSColor(calibratedRed: 0.30, green: 0.80, blue: 0.35, alpha: 1.0),
             NSColor(calibratedRed: 0.20, green: 0.65, blue: 0.25, alpha: 1.0)),
        ]

        for (i, (fill, ring)) in trafficLights.enumerated() {
            let cx = buttonStartX + CGFloat(i) * buttonSpacing
            let circleRect = NSRect(x: cx - buttonRadius, y: buttonY - buttonRadius, width: buttonRadius * 2, height: buttonRadius * 2)
            fill.setFill()
            NSBezierPath(ovalIn: circleRect).fill()
            ring.setStroke()
            let border = NSBezierPath(ovalIn: circleRect.insetBy(dx: 0.5, dy: 0.5))
            border.lineWidth = 0.5
            border.stroke()
        }
    }

    // MARK: - Bitmap rasterization helpers

    static func pixelSnapped(_ value: CGFloat, scale: CGFloat) -> CGFloat {
        guard scale > 0 else { return value }
        return (value * scale).rounded() / scale
    }

    static func pixelScale(of image: NSImage) -> CGFloat {
        guard image.size.width > 0,
            let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
            cg.width > 0
        else { return 2.0 }
        let scale = CGFloat(cg.width) / image.size.width
        return scale > 0 ? scale : 2.0
    }

    static func renderIntoBitmap(
        pointSize: NSSize,
        sourceScale: CGFloat,
        config: BeautifyConfig,
        draw: (_ prerenderedBg: CGImage?) -> Bool
    ) -> NSImage? {
        let scale = max(1.0, sourceScale)
        let pxW = max(1, Int((pointSize.width * scale).rounded()))
        let pxH = max(1, Int((pointSize.height * scale).rounded()))

        let prerenderedBg = prerenderBackground(config: config, width: pxW, height: pxH)
        return rasterize(pointSize: pointSize, sourceScale: sourceScale) {
            draw(prerenderedBg)
        }
    }

    static func rasterize(pointSize: NSSize, sourceScale: CGFloat, draw: () -> Bool) -> NSImage? {
        let scale = max(1.0, sourceScale)
        let pxW = max(1, Int((pointSize.width * scale).rounded()))
        let pxH = max(1, Int((pointSize.height * scale).rounded()))

        let cs = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil, width: pxW, height: pxH,
            bitsPerComponent: 8, bytesPerRow: 0, space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        ctx.scaleBy(x: scale, y: scale)

        let nsContext = NSGraphicsContext(cgContext: ctx, flipped: false)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = nsContext
        let success = draw()
        NSGraphicsContext.restoreGraphicsState()

        guard success, let cg = ctx.makeImage() else { return nil }
        return NSImage(cgImage: cg, size: pointSize)
    }

    // MARK: - Window / Snapped / Rounded modes

    private static func renderCanvas(
        image: NSImage,
        config: BeautifyConfig,
        extraHeight: CGFloat = 0,
        drawForeground: (_ contentRect: NSRect, _ isDarkBg: Bool) -> Void
    ) -> NSImage {
        let imgSize = image.size
        let scale = pixelScale(of: image)
        let padding = pixelSnapped(config.padding, scale: scale)
        let isDarkBg = !config.isCustomBackground && config.style.isDark

        let totalWidth = imgSize.width + padding * 2
        let totalHeight = imgSize.height + extraHeight + padding * 2

        let result = renderIntoBitmap(
            pointSize: NSSize(width: totalWidth, height: totalHeight),
            sourceScale: scale,
            config: config
        ) { prerenderedBg in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }

            let bgRect = NSRect(x: 0, y: 0, width: totalWidth, height: totalHeight)
            context.saveGState()
            drawGradientBackground(in: bgRect, config: config, context: context, prerenderedMesh: prerenderedBg)
            context.restoreGState()

            let contentRect = NSRect(x: padding, y: padding, width: imgSize.width, height: imgSize.height + extraHeight)
            drawForeground(contentRect, isDarkBg)
            return true
        }
        return result ?? image
    }

    private static func renderWindow(image: NSImage, config: BeautifyConfig) -> NSImage {
        let titleBarHeight: CGFloat = 28
        return renderCanvas(image: image, config: config, extraHeight: titleBarHeight) { windowRect, isDarkBg in
            guard let context = NSGraphicsContext.current?.cgContext else { return }
            drawDualShadow(around: windowRect, cornerRadius: config.cornerRadius, shadowRadius: config.shadowRadius, isDarkBackground: isDarkBg)

            context.saveGState()
            NSBezierPath(roundedRect: windowRect, xRadius: config.cornerRadius, yRadius: config.cornerRadius).addClip()
            drawWindowChromeBase(in: windowRect, titleBarHeight: titleBarHeight)
            let contentRect = NSRect(x: windowRect.minX, y: windowRect.minY, width: windowRect.width, height: windowRect.height - titleBarHeight)
            image.draw(in: contentRect, from: .zero, operation: .sourceOver, fraction: 1.0)
            context.restoreGState()

            drawGlassRim(around: windowRect, cornerRadius: config.cornerRadius, isDarkBackground: isDarkBg)
        }
    }

    private static func renderSnappedWindow(image: NSImage, config: BeautifyConfig) -> NSImage {
        return renderCanvas(image: image, config: config) { imageRect, isDarkBg in
            if config.shadowRadius > 0 {
                let ambient = ambientShadowParams(for: config.shadowRadius, isDarkBackground: isDarkBg)
                let shadow = NSShadow()
                shadow.shadowColor = NSColor.black.withAlphaComponent(ambient.alpha)
                shadow.shadowBlurRadius = ambient.blur
                shadow.shadowOffset = NSSize(width: 0, height: ambient.offsetY)
                shadow.set()
            }
            image.draw(in: imageRect, from: .zero, operation: .sourceOver, fraction: 1.0)
        }
    }

    private static func renderRounded(image: NSImage, config: BeautifyConfig) -> NSImage {
        return renderCanvas(image: image, config: config) { imageRect, isDarkBg in
            guard let context = NSGraphicsContext.current?.cgContext else { return }
            drawDualShadow(around: imageRect, cornerRadius: config.cornerRadius, shadowRadius: config.shadowRadius, isDarkBackground: isDarkBg)

            context.saveGState()
            NSBezierPath(roundedRect: imageRect, xRadius: config.cornerRadius, yRadius: config.cornerRadius).addClip()
            image.draw(in: imageRect, from: .zero, operation: .sourceOver, fraction: 1.0)
            context.restoreGState()

            drawGlassRim(around: imageRect, cornerRadius: config.cornerRadius, isDarkBackground: isDarkBg)
        }
    }
}
