import Cocoa
import CoreImage
import Vision

/// Editable annotation data bundled with a confirmed capture.
struct CaptureAnnotationData {
    let rawImage: NSImage       // screenshot without annotations
    let annotations: [Annotation]
}

enum CaptureCompletionContext {
    case standard
    case copyOnly
    case manualSave
}

@MainActor
protocol OverlayWindowControllerDelegate: AnyObject {
    func overlayDidCancel(_ controller: OverlayWindowController)
    func overlayDidConfirm(
        _ controller: OverlayWindowController,
        capturedImage: NSImage?,
        annotationData: CaptureAnnotationData?,
        context: CaptureCompletionContext,
        windowTitle: String?,
        pinOrigin: NSPoint?
    )
    func overlayDidRequestPin(_ controller: OverlayWindowController, image: NSImage, at globalOrigin: NSPoint)
    func overlayDidRequestOCR(image: CGImage, output: CaptureOCROutput)
    func overlayDidRequestUpload(_ controller: OverlayWindowController, image: NSImage)
    func overlayDidRequestScrollCapture(
        _ controller: OverlayWindowController, rect: NSRect, screen: NSScreen)
    func overlayDidRequestStopScrollCapture(_ controller: OverlayWindowController)
    func overlayDidRequestToggleAutoScroll(_ controller: OverlayWindowController)
    func overlayDidRequestAccessibilityPermission(_ controller: OverlayWindowController)
    func overlayDidBeginSelection(_ controller: OverlayWindowController)
    func overlayDidChangeSelection(_ controller: OverlayWindowController, globalRect: NSRect)
    func overlayDidRemoteResizeSelection(_ controller: OverlayWindowController, globalRect: NSRect)
    func overlayDidFinishRemoteResize(_ controller: OverlayWindowController, globalRect: NSRect)
    func overlayCrossScreenImage(_ controller: OverlayWindowController, includeAnnotations: Bool) -> NSImage?
    func overlayDidChangeWindowSnapState(_ controller: OverlayWindowController)
    func overlayDidChangeAspectRatioLock(_ controller: OverlayWindowController)
    func overlayDidChangeMouseLocation(_ controller: OverlayWindowController)
    func overlayViewDidShowHint(
        message: String,
        opacity: CGFloat,
        colorString: String?,
        attributedString: NSAttributedString?
    )
    func overlayViewDidShowError(message: String)
}

/// Manages one fullscreen overlay per screen.
/// Does NOT subclass NSWindowController to avoid AppKit retain-cycle issues.
@MainActor
class OverlayWindowController {

    weak var overlayDelegate: OverlayWindowControllerDelegate?
    var capturedWindowTitle: String?
    private(set) var ocrOutput = CaptureOCROutput.userPreferences
    private(set) var isDismissed = false

    var backgroundRemovalToken: BackgroundRemovalProcessor.CancellationToken?
    var overlayView: OverlayView?
    var overlayWindow: OverlayWindow?
    var shareDelegate: SharePickerDelegate?
    let sharePreparation = ShareImagePreparation()
    var onFirstFrameShown: (() -> Void)?
    var isWaitingForFirstFrameToMakeKey = false
    var presentationStartedAt: CFAbsoluteTime = 0
    var onInputReady: (() -> Void)?
    var captureAsset: CaptureImageAsset?
    var shareDismissTime: Date = .distantPast
    var windowNumber: CGWindowID {
        overlayWindow.map { CGWindowID($0.windowNumber) } ?? CGWindowID.max
    }
    var screen: NSScreen = NSScreen.main ?? NSScreen.screens.first ?? NSScreen()
    var screenshotImage: NSImage? { overlayView?.screenshotImage }
    var selectionRect: NSRect { overlayView?.selectionRect ?? .zero }
    var remoteSelectionRect: NSRect { overlayView?.remoteSelectionRect ?? .zero }

    deinit {
        let message = "[macshot-life][OWC] deinit screen=\(screen.localizedName) hasWindow=\(overlayWindow != nil) hasOverlayView=\(overlayView != nil) hasAsset=\(captureAsset != nil) mem=\(MemoryDiagnostics.currentSummary())"
        CaptureDiagnostics.log(message)
    }

    init(screen: NSScreen) {
        var perf = PerfMonitor(label: "OWC.init[\(screen.localizedName)]")
        self.screen = screen

        let window = OverlayWindow(
            contentRect: screen.frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        window.level = NSWindow.Level(257)  // above modal panels, alerts, and security popups
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.hidesOnDeactivate = false
        window.acceptsMouseMovedEvents = true
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none  // 强制禁用任何窗口缩放/弹出动画，确保零抖动零缩放
        perf.step("window")

        let view = OverlayView()
        perf.step("OverlayView()")

        view.frame = NSRect(origin: .zero, size: screen.frame.size)
        view.autoresizingMask = [.width, .height]
        view.overlayDelegate = self

        let container = NSView(frame: view.frame)
        let backdrop = OverlayBackdropView(frame: container.bounds)
        backdrop.autoresizingMask = [.width, .height]
        view.captureBackdropView = backdrop
        view.wantsLayer = true
        view.layerContentsRedrawPolicy = .onSetNeedsDisplay
        container.addSubview(backdrop)
        container.addSubview(view)
        window.contentView = container
        self.overlayWindow = window
        self.overlayView = view
        view.onFirstFrameDrawn = { [weak self] in
            CaptureDiagnostics.log("[macshot-perf][OWC.init] onFirstFrameDrawn screen=\(self?.screen.localizedName ?? "?")")
            self?.firstFrameDidDraw()
        }
        perf.finish()
    }

    convenience init(capture: ScreenCapture) {
        self.init(screen: capture.screen)
        applyCapture(capture)
    }

    func applyCapture(_ capture: ScreenCapture) {
        var memory = MemoryDiagnostics.makeScope(
            "OverlayWindowController.applyCapture",
            images: [("displayImage", capture.asset.displayImage)],
            metadata: "screen=\(capture.screen.localizedName)"
        )
        screen = capture.screen
        captureAsset = capture.asset

        let nsImage = capture.asset.displayImage
        CaptureDiagnostics.log(
            "[macshot-perf][OWC.capture] apply displayImage \(String(format: "%.0f", nsImage.size.width))x\(String(format: "%.0f", nsImage.size.height))"
        )
        overlayView?.suppressBackdropUntilCapture = false
        overlayView?.screenshotImage = nsImage
        overlayView?.setDisplayCGImage(capture.asset.displayCGImage)
        overlayView?.needsDisplay = true
        memory.step(
            "display image applied",
            images: [("displayImage", nsImage)],
            cgImages: [("displayCGImage", capture.asset.displayCGImage)],
            metadata: "colorSamplingCached=\(capture.asset.hasCachedColorSamplingImage)"
        )

        if overlayWindow?.isVisible == true {
            prepareCaptureImageInBackground()
            memory.step("prepareCaptureImageInBackground", metadata: "windowVisible=true")
        }
        memory.finish("capture applied")
        CaptureDiagnostics.log(
            "[macshot-mem][OWC.capture] applied screen=\(capture.screen.localizedName) image=\(capture.asset.displayCGImage.width)x\(capture.asset.displayCGImage.height) cacheEstimate=\(MemoryDiagnostics.format(bytes: UInt64(overlayView?.estimatedCacheMemory ?? 0))) \(MemoryDiagnostics.currentSummary())"
        )
        DispatchQueue.main.async { [weak self] in
            self?.overlayView?.triggerPendingAutoOCRIfReady()
        }
    }

    func showOverlay(acceptInputIfReady: Bool = true) {
        var perf = PerfMonitor(label: "showOverlay[\(screen.localizedName)]")
        var memory = MemoryDiagnostics.makeScope(
            "OverlayWindowController.showOverlay",
            images: [("screenshotImage", overlayView?.screenshotImage)],
            metadata: "screen=\(screen.localizedName)"
        )
        guard let window = overlayWindow else { return }
        // 排序窗口前先准备底图图层，首帧绘制后才接管输入。
        overlayView?.updateCaptureBackdrop()
        overlayView?.needsDisplay = true

        // Prepare color sampling image BEFORE showing the window to avoid blocking first frame
        prepareCaptureImageInBackground()
        perf.step("prepareCaptureImage")
        memory.step("prepareCaptureImage")

        presentWindow(window, acceptInputIfReady: acceptInputIfReady)
        perf.step("presentWindow")
        perf.finish()
        memory.finish("presented", metadata: "windowVisible=\(window.isVisible)")
        CaptureDiagnostics.log(
            "[macshot-mem][OWC.showOverlay] presented screen=\(screen.localizedName) windowVisible=\(window.isVisible) \(MemoryDiagnostics.currentSummary())"
        )
    }

    func prepareCaptureImageInBackground() {
        guard let captureAsset else { return }
        guard CaptureImageAsset.needsStandardizedColorImage(
            bitsPerComponent: captureAsset.displayCGImage.bitsPerComponent
        ) else {
            overlayView?.setColorSamplingCGImage(captureAsset.displayCGImage)
            MemoryDiagnostics.snapshot(
                "OverlayWindowController.prepareCaptureImageInBackground",
                cgImages: [("displayCGImage", captureAsset.displayCGImage)],
                metadata: "reused displayCGImage screen=\(screen.localizedName)"
            )
            return
        }
        // Start conversion immediately in background without waiting
        captureAsset.preloadColorSamplingImage { [weak self] converted in
            MemoryDiagnostics.snapshot(
                "OverlayWindowController.standardizedColorImage.ready",
                cgImages: [("standardized", converted)],
                metadata: "screen=\(self?.screen.localizedName ?? "?")"
            )
            self?.overlayView?.setColorSamplingCGImage(converted)
        }
    }

    func applySelection(_ rect: NSRect, restoredFromMemory: Bool = false) {
        overlayView?.applySelection(rect, restoredFromMemory: restoredFromMemory)
    }

    func clearSelection() {
        overlayView?.clearSelection()
    }

    func triggerRedraw() {
        overlayView?.needsDisplay = true
    }

    func syncAspectRatioHintFrom(_ source: OverlayWindowController) {
        source.overlayView?.getAspectRatioHintState { opacity, isCancelling, lock in
            overlayView?.syncAspectRatioHint(opacity: opacity, isCancelling: isCancelling, lock: lock)
        }
    }

    func syncOverlayHint(
        message: String,
        opacity: CGFloat,
        colorString: String?,
        attributedString: NSAttributedString?
    ) {
        overlayView?.syncOverlayHint(
            message: message,
            opacity: opacity,
            colorString: colorString,
            attributedString: attributedString
        )
    }

    func syncOverlayError(message: String) {
        overlayView?.syncOverlayError(message: message)
    }

    func setRemoteSelection(_ rect: NSRect, fullRect: NSRect = .zero) {
        overlayView?.remoteSelectionRect = rect
        overlayView?.remoteSelectionFullRect = fullRect.width >= 1 ? fullRect : rect
        if rect.width >= 1 && rect.height >= 1 {
            overlayView?.clearWindowSnapHover()
        }
        overlayView?.needsDisplay = true
    }

    /// Auto-select the full screen (as if user clicked without dragging).
    func applyFullScreenSelection() {
        overlayView?.applyFullScreenSelection()
    }

    private(set) var allowsCrossScreenSelection = false

    func configureCaptureIntent(_ intent: CaptureIntent) {
        allowsCrossScreenSelection = intent == .area
        overlayView?.autoCaptureAction = .none
        if let output = intent.ocrOutput { setAutoOCRMode(output: output) }
        if intent.startsInQuickSaveMode { setAutoQuickSaveMode() }
        if intent.startsInScrollCaptureMode { setAutoScrollCaptureMode() }
    }

    /// Set flag so overlay triggers OCR immediately after user makes a selection.
    func setAutoOCRMode(output: CaptureOCROutput) {
        ocrOutput = output
        overlayView?.autoOCRMode = true
    }

    /// Set flag so overlay quick-saves immediately after user makes a selection.
    func setAutoQuickSaveMode() {
        overlayView?.autoQuickSaveMode = true
    }

    /// Set flag so overlay triggers scroll capture immediately after user makes a selection.
    func setAutoScrollCaptureMode() {
        overlayView?.autoScrollCaptureMode = true
    }

    /// Set flag so overlay auto-confirms immediately after selection (no toolbars, no save).
    func setAutoConfirmMode() {
        overlayView?.autoConfirmMode = true
    }

    func setScrollCaptureState(isActive: Bool, stripCount: Int = 0, pixelSize: CGSize = .zero,
                               maxHeight: Int = 0) {
        overlayView?.scrollCaptureMaxHeight = maxHeight
        if isActive {
            overlayView?.startScrollCaptureMode()
        } else {
            overlayView?.stopScrollCaptureMode()
        }
        overlayView?.scrollCaptureStripCount = stripCount
        overlayView?.scrollCapturePixelSize = pixelSize
        overlayView?.needsDisplay = true
    }

    func updateScrollCaptureProgress(stripCount: Int, pixelSize: CGSize, maxHeight: Int? = nil,
                                     autoScrolling: Bool = false) {
        if let maxHeight { overlayView?.scrollCaptureMaxHeight = maxHeight }
        overlayView?.scrollCaptureStripCount = stripCount
        overlayView?.scrollCapturePixelSize = pixelSize
        overlayView?.scrollCaptureAutoScrolling = autoScrolling
        overlayView?.updateScrollCaptureHUD()
        overlayView?.needsDisplay = true
    }

    func dismiss() {
        guard !isDismissed else { return }
        isDismissed = true
        onInputReady = nil

        let cacheSummary = overlayView.map {
            "annotations=\($0.annotations.count) undo=\($0.undoStack.count) redo=\($0.redoStack.count) cacheEstimate=\(MemoryDiagnostics.format(bytes: UInt64($0.estimatedCacheMemory)))"
        } ?? "overlayView=nil"
        weak var dismissedWindow = overlayWindow
        weak var dismissedView = overlayView
        weak var dismissedAsset = captureAsset
        let screenName = screen.localizedName
        MemoryDiagnostics.snapshot(
            "OverlayWindowController.dismiss.before",
            images: [
                ("screenshotImage", overlayView?.screenshotImage),
                ("snappedWindowImage", overlayView?.snappedWindowImage)
            ],
            metadata: "screen=\(screenName) \(cacheSummary)"
        )
        backgroundRemovalToken?.cancel()
        backgroundRemovalToken = nil
        sharePreparation.cancel()
        shareDelegate = nil
        onFirstFrameShown = nil
        saveSelectionIfNeeded()

        // 1. Immediately cut off mouse events from WindowServer so no pending
        //    or trailing mouse move/click events can target this tearing-down window.
        overlayWindow?.ignoresMouseEvents = true

        // 2. Remove mouseMoved tracking area immediately to prevent cursor updates during teardown.
        if let view = overlayView, let trackingArea = view.mouseMovedTrackingArea {
            view.removeTrackingArea(trackingArea)
            view.mouseMovedTrackingArea = nil
        }

        // 3. Immediately order out the window so WindowServer removes it from
        //    the compositor before layers and views are detached.
        overlayWindow?.orderOut(nil)

        // Memory optimization: use autoreleasepool to ensure screenshotImage,
        // captureAsset, and other large objects are released promptly
        autoreleasepool {
            overlayView?.onFirstFrameDrawn = nil
            overlayView?.reset()
            overlayView?.screenshotImage = nil
            captureAsset?.releaseColorSamplingImage()
            captureAsset = nil
            overlayView?.overlayDelegate = nil
            overlayWindow?.contentView = nil
            overlayView = nil
            overlayWindow?.close()
            overlayWindow = nil
        }
        MemoryDiagnostics.snapshot("OverlayWindowController.dismiss.after", metadata: "screen=\(screenName)")
        CaptureDiagnostics.log(
            "[macshot-mem][OWC.dismiss] screen=\(screenName) \(MemoryDiagnostics.currentSummary())"
        )
        DispatchQueue.main.async {
            CaptureDiagnostics.log(
                "[macshot-life][OWC.dismissDrain] phase=nextRunLoop screen=\(screenName) windowAlive=\(dismissedWindow != nil) viewAlive=\(dismissedView != nil) assetAlive=\(dismissedAsset != nil) mem=\(MemoryDiagnostics.currentSummary())"
            )
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            CaptureDiagnostics.log(
                "[macshot-life][OWC.dismissDrain] phase=0.5s screen=\(screenName) windowAlive=\(dismissedWindow != nil) viewAlive=\(dismissedView != nil) assetAlive=\(dismissedAsset != nil) mem=\(MemoryDiagnostics.currentSummary())"
            )
        }
    }

    func saveSelectionIfNeeded() {
        guard UserDefaults.standard.bool(forKey: "rememberLastSelection"),
            let view = overlayView, view.state == .selected,
            view.selectionRect.width > 1, view.selectionRect.height > 1
        else { return }
        UserDefaults.standard.set(NSStringFromRect(view.selectionRect), forKey: DefaultsKey.lastSelectionRect)
        UserDefaults.standard.set(
            NSStringFromRect(screen.frame), forKey: DefaultsKey.lastSelectionScreenFrame)
    }

    func captureRegion() -> NSImage? {
        guard !isDismissed, overlayWindow?.isSavingCapture != true,
              overlayView?.canExportWhileRedacting() != false else { return nil }
        overlayView?.commitTextFieldIfNeeded()
        if crossesDisplays { return captureAcrossDisplays(includeAnnotations: true) }
        return overlayView?.captureSelectedRegion()
    }

    var crossesDisplays: Bool {
        guard allowsCrossScreenSelection else { return false }
        let global = selectionRect.offsetBy(dx: screen.frame.minX, dy: screen.frame.minY)
        return NSScreen.screens.contains { $0 != screen && global.intersects($0.frame) }
    }

    func captureAcrossDisplays(includeAnnotations: Bool) -> NSImage? {
        if let image = overlayDelegate?.overlayCrossScreenImage(self, includeAnnotations: includeAnnotations) {
            return image
        }
        let global = selectionRect.offsetBy(dx: screen.frame.minX, dy: screen.frame.minY)
        overlayDelegate?.overlayDidChangeSelection(self, globalRect: global)
        overlayView?.showOverlayHint(L("Preparing the adjacent screen. Try again in a moment."))
        return nil
    }

    /// Snapshot annotations for editable history, using a pre-captured raw image.
    /// Returns nil if there are no movable annotations.
    func snapshotAnnotationData(rawImage: NSImage) -> CaptureAnnotationData? {
        guard let view = overlayView, view.captureDrawRect.contains(view.selectionRect) else { return nil }
        let annotations = view.annotations.filter { $0.isMovable }
        guard !annotations.isEmpty else { return nil }

        let sel = view.selectionRect
        let shifted = annotations.map { ann -> Annotation in
            let c = ann.clone()
            c.move(dx: -sel.origin.x, dy: -sel.origin.y)
            return c
        }
        return CaptureAnnotationData(rawImage: rawImage, annotations: shifted)
    }

    /// Composite annotations onto the snapped window image (preserving transparency).
    /// Rasterized at the window image's native pixel scale — a closure-based NSImage
    /// here would rasterize at 72dpi downstream and halve the resolution.
    func compositeAnnotationsOnSnappedWindow(_ windowImage: NSImage, annotations: [Annotation], selectionRect: NSRect) -> NSImage? {
        guard !annotations.isEmpty else { return windowImage }
        let sel = selectionRect
        let size = windowImage.size
        let result = BeautifyRenderer.rasterize(
            pointSize: size,
            sourceScale: BeautifyRenderer.pixelScale(of: windowImage)
        ) {
            windowImage.draw(in: NSRect(origin: .zero, size: size), from: .zero, operation: .copy, fraction: 1.0)
            guard let ctx = NSGraphicsContext.current else { return false }
            // Ensure any censor/loupe annotation without baked image is baked against windowImage before drawing.
            let drawBounds = NSRect(origin: sel.origin, size: size)
            for annotation in annotations where annotation.bakedBlurNSImage == nil {
                if annotation.tool == .pixelate || annotation.tool == .blur {
                    annotation.sourceImage = annotation.sourceImage ?? windowImage
                    annotation.sourceImageBounds = drawBounds
                    annotation.bakePixelate()
                } else if annotation.tool == .loupe {
                    annotation.sourceImage = annotation.sourceImage ?? windowImage
                    annotation.sourceImageBounds = drawBounds
                    annotation.bakeLoupe()
                }
            }
            // Translate so annotation coords (relative to selectionRect) map to image coords
            ctx.cgContext.translateBy(x: -sel.origin.x, y: -sel.origin.y)
            for annotation in annotations {
                annotation.draw(in: ctx, forExport: true)
            }
            return true
        }
        return result
    }

    func applyBeautifyIfNeeded(_ image: NSImage?) -> NSImage? {
        guard let image = image, let view = overlayView else { return image }
        var result = image
        // Apply image effects first (non-destructive CIFilter adjustments)
        if view.effectsActive {
            result = ImageEffects.apply(to: result, config: view.effectsConfig)
        }
        // Apply beautify second (gradient background wrapping)
        if view.beautifyEnabled {
            result = BeautifyRenderer.render(image: result, config: view.beautifyConfig)
        }
        return result
    }

    func copyImageToClipboard(_ image: NSImage) {
        ImageEncoder.copyToClipboard(image)
    }

    func selectionPinOrigin() -> NSPoint? {
        guard let win = overlayWindow else { return nil }
        let selRect = overlayView?.selectionRect ?? .zero
        guard selRect.width > 0, selRect.height > 0 else { return nil }
        return win.convertToScreen(selRect).origin
    }

    static func formattedTimestamp() -> String {
        return FilenameTemplateEngine.makeBaseName(kind: .screenshot)
    }
}
