import AppKit
import ImageIO
import ScreenCaptureKit

enum BeautifyWallpaperProvider {
    nonisolated static let maxPixelDimension: Int = 2560
    nonisolated static let defaultThumbnailPixels: Int = 96

    struct DisplayCaptureTarget: Sendable {
        let displayID: CGDirectDisplayID
        let pointSize: CGSize
        let backingScale: CGFloat
        let isWideGamut: Bool
        let desktopFileURL: URL?
    }

    private struct CachedWallpaper {
        let cgImage: CGImage
        let pointSize: NSSize
        let thumbnail: CGImage?
    }

    nonisolated private static let cacheLock = NSLock()
    nonisolated(unsafe) private static var cache: [CGDirectDisplayID: CachedWallpaper] = [:]
    nonisolated(unsafe) private static var cacheOrder: [CGDirectDisplayID] = []
    nonisolated private static let maxCachedDisplays = 2

    /// Returns the cached full-size wallpaper image for the given screen (if already loaded).
    static func cachedImage(for screen: NSScreen?) -> NSImage? {
        let key = cacheKey(for: screen)
        guard let entry = cachedEntry(for: key) else { return nil }
        return NSImage(cgImage: entry.cgImage, size: entry.pointSize)
    }

    /// Returns a small cached wallpaper thumbnail for picker swatches (if already loaded).
    static func cachedThumbnail(for screen: NSScreen?, size: CGFloat) -> NSImage? {
        let key = cacheKey(for: screen)
        guard let entry = cachedEntry(for: key), let thumb = entry.thumbnail else { return nil }
        return NSImage(cgImage: thumb, size: NSSize(width: size, height: size))
    }

    /// Releases cached wallpaper bitmaps and thumbnails.
    nonisolated static func clearCache() {
        cacheLock.lock()
        cache.removeAll()
        cacheOrder.removeAll()
        cacheLock.unlock()
    }

    /// Loads the current screen's desktop wallpaper asynchronously.
    ///
    /// Under App Sandbox, macOS often blocks direct file reads of modern system wallpapers
    /// (`mobileAssetDesktop`) and user-chosen pictures. On macOS 14+, this captures the
    /// wallpaper layers via ScreenCaptureKit first (excluding Finder desktop icons, normal
    /// windows, Dock, menu bar, and MacShot's overlay), and falls back to reading
    /// `NSWorkspace.shared.desktopImageURL(for:)` with thumbnail downsampling if needed.
    static func loadWallpaper(
        for screen: NSScreen?,
        forceRefresh: Bool = false,
        completion: @escaping @MainActor (NSImage?) -> Void
    ) {
        let targetScreen = screen ?? NSScreen.main ?? NSScreen.screens.first
        let key = cacheKey(for: targetScreen)

        if !forceRefresh, let cached = cachedEntry(for: key) {
            completion(NSImage(cgImage: cached.cgImage, size: cached.pointSize))
            return
        }

        let target = makeTarget(for: targetScreen, displayID: key)
        Task.detached(priority: .userInitiated) {
            let captured = await fetchWallpaperImage(target: target)
            guard let captured else {
                await MainActor.run {
                    completion(nil)
                }
                return
            }

            let thumb = makeSquareThumbnail(from: captured.cgImage, pixelSize: defaultThumbnailPixels)
            storeCacheEntry(
                CachedWallpaper(
                    cgImage: captured.cgImage,
                    pointSize: captured.pointSize,
                    thumbnail: thumb
                ),
                for: target.displayID
            )

            await MainActor.run {
                completion(NSImage(cgImage: captured.cgImage, size: captured.pointSize))
            }
        }
    }

    /// Computes output pixel dimensions capped to `maxPixel` while preserving aspect ratio.
    nonisolated static func scaledPixelSize(
        width: CGFloat,
        height: CGFloat,
        scale: CGFloat,
        maxPixel: Int = maxPixelDimension
    ) -> (width: Int, height: Int) {
        let safeScale = max(1.0, scale)
        let rawW = max(1.0, width * safeScale)
        let rawH = max(1.0, height * safeScale)
        let longest = max(rawW, rawH)
        let factor = longest > CGFloat(maxPixel) ? CGFloat(maxPixel) / longest : 1.0
        return (
            width: max(1, Int((rawW * factor).rounded())),
            height: max(1, Int((rawH * factor).rounded()))
        )
    }

    /// Reads and downsamples a wallpaper image file when readable on disk.
    nonisolated static func loadDesktopFileImage(
        at url: URL,
        maxPixelSize: Int = maxPixelDimension
    ) -> CGImage? {
        guard FileManager.default.isReadableFile(atPath: url.path) else { return nil }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              cg.width > 0, cg.height > 0
        else {
            return nil
        }
        return cg
    }

    /// Builds a center-cropped square thumbnail CGImage for picker swatch rendering.
    nonisolated static func makeSquareThumbnail(from cgImage: CGImage, pixelSize: Int) -> CGImage? {
        let size = max(1, pixelSize)
        let cs = cgImage.colorSpace ?? CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: size,
            height: size,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }
        ctx.interpolationQuality = .high
        let srcW = CGFloat(cgImage.width)
        let srcH = CGFloat(cgImage.height)
        guard srcW > 0, srcH > 0 else { return nil }
        let fillScale = max(CGFloat(size) / srcW, CGFloat(size) / srcH)
        let drawW = srcW * fillScale
        let drawH = srcH * fillScale
        let drawRect = CGRect(
            x: (CGFloat(size) - drawW) / 2,
            y: (CGFloat(size) - drawH) / 2,
            width: drawW,
            height: drawH
        )
        ctx.draw(cgImage, in: drawRect)
        return ctx.makeImage()
    }

    // MARK: - Private helpers

    private static func cacheKey(for screen: NSScreen?) -> CGDirectDisplayID {
        let target = screen ?? NSScreen.main ?? NSScreen.screens.first
        return target?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID ?? 0
    }

    private static func makeTarget(for screen: NSScreen?, displayID: CGDirectDisplayID) -> DisplayCaptureTarget {
        let pointSize = screen?.frame.size ?? CGSize(width: 1440, height: 900)
        let backingScale = max(1.0, screen?.backingScaleFactor ?? 2.0)
        let isWideGamut = screen?.colorSpace?.cgColorSpace?.isWideGamutRGB ?? true
        let desktopURL = screen.flatMap { NSWorkspace.shared.desktopImageURL(for: $0) }
        return DisplayCaptureTarget(
            displayID: displayID,
            pointSize: pointSize,
            backingScale: backingScale,
            isWideGamut: isWideGamut,
            desktopFileURL: desktopURL
        )
    }

    private static func cachedEntry(for key: CGDirectDisplayID) -> CachedWallpaper? {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        guard let entry = cache[key] else { return nil }
        if let idx = cacheOrder.firstIndex(of: key) {
            cacheOrder.remove(at: idx)
            cacheOrder.append(key)
        }
        return entry
    }

    nonisolated private static func storeCacheEntry(_ entry: CachedWallpaper, for key: CGDirectDisplayID) {
        cacheLock.lock()
        if cache[key] != nil, let idx = cacheOrder.firstIndex(of: key) {
            cacheOrder.remove(at: idx)
        }
        cache[key] = entry
        cacheOrder.append(key)
        while cacheOrder.count > maxCachedDisplays {
            let oldest = cacheOrder.removeFirst()
            cache.removeValue(forKey: oldest)
        }
        cacheLock.unlock()
    }

    nonisolated private static func fetchWallpaperImage(
        target: DisplayCaptureTarget
    ) async -> (cgImage: CGImage, pointSize: NSSize)? {
        if #available(macOS 14.0, *),
           let cg = await captureWallpaperViaScreenCaptureKit(target: target) {
            let pointSize = NSSize(
                width: max(1, CGFloat(cg.width) / target.backingScale),
                height: max(1, CGFloat(cg.height) / target.backingScale)
            )
            return (cg, pointSize)
        }

        if let url = target.desktopFileURL,
           let cg = loadDesktopFileImage(at: url, maxPixelSize: maxPixelDimension) {
            let pointSize = NSSize(
                width: max(1, CGFloat(cg.width) / target.backingScale),
                height: max(1, CGFloat(cg.height) / target.backingScale)
            )
            return (cg, pointSize)
        }

        return nil
    }

    @available(macOS 14.0, *)
    nonisolated private static func captureWallpaperViaScreenCaptureKit(
        target: DisplayCaptureTarget
    ) async -> CGImage? {
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            guard let display = content.displays.first(where: { $0.displayID == target.displayID })
                ?? content.displays.first
            else {
                return nil
            }

            // Exclude Finder desktop icons, normal apps, Dock, menu bar, Window Server top backdrop strips,
            // and MacShot's overlay so only the wallpaper layers remain.
            let desktopIconLevel = Int(CGWindowLevelForKey(.desktopIconWindow))
            let excludedWindows = content.windows.filter { $0.windowLayer >= desktopIconLevel }
            let filter = SCContentFilter(display: display, excludingWindows: excludedWindows)

            let size = scaledPixelSize(
                width: CGFloat(display.width),
                height: CGFloat(display.height),
                scale: target.backingScale,
                maxPixel: maxPixelDimension
            )
            let config = SCStreamConfiguration()
            config.width = size.width
            config.height = size.height
            config.showsCursor = false
            config.captureResolution = .best
            config.pixelFormat = kCVPixelFormatType_32BGRA
            config.colorSpaceName = target.isWideGamut ? CGColorSpace.displayP3 : CGColorSpace.sRGB

            let cg = try await SCScreenshotManager.captureImage(
                contentFilter: filter,
                configuration: config
            )
            guard cg.width > 0, cg.height > 0 else { return nil }
            return cg
        } catch {
            return nil
        }
    }
}
