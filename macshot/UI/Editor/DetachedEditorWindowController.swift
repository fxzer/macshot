import Cocoa
import Vision
import CoreImage

/// Editor window that intercepts Cmd+Q to close itself instead of quitting the app.
/// Uses performClose so windowShouldClose is called (triggers unsaved changes warning).
private class EditorWindow: NSWindow {
    var isSavingCapture = false
    var cancelSharePreparation: (() -> Void)?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if isSavingCapture && CaptureSaveInput.blocks(event.type) { return true }
        let isCloseShortcut = event.keyCode == 12 || (cancelSharePreparation != nil && event.keyCode == 13)
        if event.modifierFlags.contains(.command) && isCloseShortcut {
            performClose(nil)
            return true
        }
        if let cancelSharePreparation, CaptureSaveInput.blocks(event.type) {
            if event.keyCode == 53 { cancelSharePreparation() }
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func sendEvent(_ event: NSEvent) {
        if isSavingCapture && CaptureSaveInput.blocks(event.type) { return }
        if let cancelSharePreparation, CaptureSaveInput.blocks(event.type) {
            if event.type == .keyDown, event.keyCode == 53 { cancelSharePreparation() }
            // 标题栏的关闭按钮仍可用。准备期间保留与分享图片一致的标注和原图。
            if event.type != .leftMouseDown && event.type != .leftMouseUp { return }
            if contentView?.frame.contains(event.locationInWindow) != false { return }
        }
        if event.type == .mouseMoved {
            let loc = event.locationInWindow
            let contentH = contentView?.frame.height ?? frame.height
            if loc.y >= contentH || loc.x < 0 || loc.y < 0 || loc.x > frame.width {
                NSCursor.arrow.set()
            }
        }
        super.sendEvent(event)
    }
}

/// Hosts a captured screenshot in a standalone editor window.
/// The image (with any overlay annotations baked in) is displayed in a fresh OverlayView
/// that fills the entire window. selectionRect == bounds == image size, so all coordinate
/// systems align trivially. No translation math needed.
@MainActor
class DetachedEditorWindowController: NSObject, NSWindowDelegate {

    private var window: EditorWindow?
    private var overlayView: OverlayView?
    private var topBar: EditorTopBarView?
    private var backgroundRemovalToken: BackgroundRemovalProcessor.CancellationToken?
    private var addCaptureHandler: AddCaptureOverlayHandler?
    private static var activeOCRController: OCRResultController?
    private var shareDelegate: SharePickerDelegate?
    private let sharePreparation = ShareImagePreparation()
    // Notification observer tokens — removed in windowWillClose to avoid accumulating
    // registered observers across repeated editor open/close cycles.
    private var scrollViewObservers: [NSObjectProtocol] = []
    private var windowResizeObserver: NSObjectProtocol?
    private static var activeControllers: [DetachedEditorWindowController] = []

    /// History entry ID — when set, "Done" button appears and commits edits back to history.
    private var historyEntryID: String?
    /// Snapshot of undo stack depth when last saved, to detect changes.
    private var lastSavedUndoDepth: Int = 0
    /// True if the image has never been output (copied, saved, etc.) — closing would lose the capture.
    /// Set to false on first output action. Editors opened from files start false.
    private var screenshotNeverOutput: Bool = true
    /// When true, force beautify off on open (image already has beautify baked in).
    private var disableBeautifyOnOpen: Bool = false
    /// Tracks whether the initial aspect-fit zoom has been applied. Once set, further
    /// logicalSize changes (e.g., tweaking shadow radius) won't trigger auto-zoom.
    private var hasAppliedInitialZoomFit = false

    /// Open an editor window with the given image (typically from captureSelectedRegion).
    /// When `disableBeautify` is true, beautify starts off regardless of UserDefaults
    /// (used when the image already has beautify baked in).
    static func open(image: NSImage, tool: AnnotationTool? = nil, color: NSColor? = nil, strokeWidth: CGFloat? = nil, annotations: [Annotation] = [], historyEntryID: String? = nil, fromCapture: Bool = false, disableBeautify: Bool = false) {
        MemoryDiagnostics.snapshot(
            "DetachedEditor.open",
            images: [("image", image)],
            metadata: "annotations=\(annotations.count) historyEntryID=\(historyEntryID ?? "nil") fromCapture=\(fromCapture)"
        )
        let controller = DetachedEditorWindowController()
        controller.historyEntryID = historyEntryID
        controller.disableBeautifyOnOpen = disableBeautify
        // Only warn about unsaved capture if the image came from a live capture (not a file on disk)
        controller.screenshotNeverOutput = fromCapture && historyEntryID == nil
        controller.show(image: image, tool: tool, color: color, strokeWidth: strokeWidth, annotations: annotations)
        activeControllers.append(controller)
        (NSApp.delegate as? AppDelegate)?.updateDockIconVisibility()
    }

    private func show(image: NSImage, tool: AnnotationTool?, color: NSColor?, strokeWidth: CGFloat?, annotations: [Annotation]) {
        var memory = MemoryDiagnostics.makeScope(
            "DetachedEditor.show",
            images: [("image", image)],
            metadata: "annotations=\(annotations.count) historyEntryID=\(historyEntryID ?? "nil")"
        )
        let imgSize = image.size
        let screen = NSScreen.main ?? NSScreen.screens.first
        let screenFrame = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)

        let minW: CGFloat = 800
        let minH: CGFloat = 400
        let maxW = screenFrame.width * 0.9
        let maxH = screenFrame.height * 0.9

        let insetsRight: CGFloat = 50
        let insetsBottom: CGFloat = 84
        let safeMargin: CGFloat = 24
        let safeMarginBottom: CGFloat = 60  // Extra space for tool options row

        let chromeW = insetsRight + safeMargin * 2
        let chromeH = EditorTopBarView.height + insetsBottom + safeMargin * 2 + safeMarginBottom

        let initialBeautify = !disableBeautifyOnOpen && UserDefaults.standard.bool(forKey: "beautifyEnabled")
        let initialBeautifyConfig = BeautifyConfig(
            mode: BeautifyMode(rawValue: UserDefaults.standard.integer(forKey: "beautifyMode")) ?? .window,
            padding: CGFloat(UserDefaults.standard.object(forKey: "beautifyPadding") as? Double ?? 48),
            cornerRadius: CGFloat(UserDefaults.standard.object(forKey: "beautifyCornerRadius") as? Double ?? 10),
            shadowRadius: CGFloat(UserDefaults.standard.object(forKey: "beautifyShadowRadius") as? Double ?? 20)
        )
        let initialLogicalSize = OverlayView.editorLogicalSize(
            for: imgSize,
            beautifyEnabled: initialBeautify,
            config: initialBeautifyConfig,
            isWindowSnap: false
        )

        let winW = min(maxW, max(minW, initialLogicalSize.width + chromeW))
        let winH = min(maxH, max(minH, initialLogicalSize.height + chromeH))

        let win = EditorWindow(
            contentRect: NSRect(x: screenFrame.midX - winW/2,
                                y: screenFrame.midY - winH/2,
                                width: winW, height: winH),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        win.title = "MacShot Editor"
        win.minSize = NSSize(width: minW, height: minH)
        win.maxSize = NSSize(width: screenFrame.width, height: screenFrame.height)
        win.isReleasedWhenClosed = false
        win.delegate = self
        win.collectionBehavior = [.fullScreenAuxiliary]

        self.window = win

        // Create EditorView as the document view inside an NSScrollView
        let view = EditorView()
        self.overlayView = view
        view.frame = NSRect(origin: .zero, size: imgSize)
        view.autoresizingMask = []  // fixed size — scroll view handles viewport
        view.screenshotImage = image
        view.overlayDelegate = self
        if let tool { view.currentTool = tool }
        if let color { view.currentColor = color }
        if let strokeWidth { view.currentStrokeWidth = strokeWidth }
        if disableBeautifyOnOpen {
            view.beautifyEnabled = false
        }

        // NSScrollView for native zoom/pan/centering.
        // The scroll view is inset from the top by the top bar height so the
        // scrollbar and content don't go behind the top bar. Bottom/right toolbars
        // are handled via content insets since their sizes are dynamic.
        let topBarHeight = EditorTopBarView.height
        let scrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: winW, height: winH - topBarHeight))
        scrollView.autoresizingMask = [.width, .height]
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = true
        scrollView.backgroundColor = NSColor(white: 0.15, alpha: 1.0)
        // We handle magnification ourselves in OverlayView.scrollWheel/magnify
        // to avoid NSScrollView's internal elastic physics at the zoom boundary.
        // Setting allowsMagnification=false prevents NSScrollView from fighting our zoom.
        scrollView.allowsMagnification = false
        scrollView.minMagnification = 0.1
        scrollView.maxMagnification = 8.0
        scrollView.horizontalScrollElasticity = .none
        scrollView.verticalScrollElasticity = .none
        scrollView.usesPredominantAxisScrolling = false
        // Insets so user can scroll past document edges to see content behind toolbars:
        // bottom=80 (bottom toolbar + options row), right=46 (right toolbar)
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.contentInsets = NSEdgeInsets(top: 0, left: 0, bottom: 84, right: 50)
        // Extend scrollbar tracks to window edges (negate content insets effect on scrollers)
        scrollView.scrollerInsets = NSEdgeInsets(top: 0, left: 0, bottom: -84, right: -50)

        let clipView = CenteringClipView(frame: scrollView.contentView.frame)
        clipView.drawsBackground = false
        scrollView.contentView = clipView
        scrollView.documentView = view

        // Container holds scroll view + toolbars (toolbars are siblings, not inside scroll view)
        let container = NSView(frame: NSRect(origin: .zero, size: NSSize(width: winW, height: winH)))
        container.autoresizingMask = [.width, .height]
        container.addSubview(scrollView)

        // Top bar — real NSView pinned to top of container
        let topBar = EditorTopBarView(frame: NSRect(x: 0, y: winH - topBarHeight, width: winW, height: topBarHeight))
        topBar.overlayView = view
        topBar.onTooltipChange = { [weak view] tooltip, btn in
            view?.hoveredTooltip = tooltip
            view?.hoveredTooltipButtonView = btn
            view?.needsDisplay = true
        }
        container.addSubview(topBar)
        self.topBar = topBar

        // Show "Done" button when editing a history entry
        if historyEntryID != nil {
            topBar.showDoneButton()
            topBar.onDone = { [weak self] in self?.commitToHistory() }
        }
        if let scale = NSScreen.main?.backingScaleFactor,
           let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            topBar.updateSizeLabel(width: cg.width, height: cg.height)
        }

        // Observe scroll view magnification for zoom label
        let updateZoom = { @Sendable [weak topBar, weak scrollView] (_: Notification) in
            if let mag = scrollView?.magnification { topBar?.updateZoom(mag) }
        }
        scrollViewObservers = [
            NotificationCenter.default.addObserver(forName: NSScrollView.didEndLiveMagnifyNotification, object: scrollView, queue: .main, using: updateZoom),
            NotificationCenter.default.addObserver(forName: NSScrollView.didLiveScrollNotification, object: scrollView, queue: .main, using: updateZoom)
        ]

        // Set chrome parent BEFORE applySelection so toolbars are added to container, not documentView
        view.chromeParentView = container

        view.applySelection(NSRect(origin: .zero, size: imgSize))
        if !annotations.isEmpty { view.setAnnotations(annotations) }
        // Expand document view if beautify is already enabled
        view.updateEditorFrameForBeautify()

        // Snapshot undo depth as the "clean" state for unsaved changes detection
        lastSavedUndoDepth = view.undoStack.count

        win.contentView = container
        win.makeKeyAndOrderFront(nil)
        win.makeFirstResponder(view)
        NSApp.activate(ignoringOtherApps: true)

        // Scroll to top so tall images start at the top, not the bottom
        if let docView = scrollView.documentView {
            docView.scroll(NSPoint(x: 0, y: docView.frame.maxY))
        }

        windowResizeObserver = NotificationCenter.default.addObserver(forName: NSWindow.didResizeNotification, object: win, queue: .main) { @Sendable [weak self, weak view] _ in
            Task { @MainActor in
                if let view = view {
                    self?.enforceAspectFitVisibility(logicalSize: view.logicalSize)
                }
            }
        }

        // Run one final perfectly-settled layout check asynchronously.
        // AppKit may adjust the window size very slightly during or immediately after
        // makeKeyAndOrderFront when presenting constraints, which otherwise misses the initial check and triggers native scrollbars.
        DispatchQueue.main.async { [weak self, weak view] in
            if let view = view {
                self?.enforceAspectFitVisibility(logicalSize: view.logicalSize)
                view.updateCursorForCurrentTool()
            }
        }
        memory.finish("window shown", metadata: "windowSize=\(winW)x\(winH)")
    }

    // MARK: - NSWindowDelegate

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard window?.isSavingCapture != true else { return false }
        window?.cancelSharePreparation?()
        guard let view = overlayView else { return true }

        // Determine if there are unsaved changes worth warning about
        let hasChanges: Bool
        if historyEntryID != nil {
            // Linked to history — check if undo stack changed since last save
            hasChanges = view.undoStack.count != lastSavedUndoDepth
        } else {
            // Not in history — warn if the image has never been saved/copied
            // (the capture would be lost entirely on close)
            hasChanges = view.undoStack.count > lastSavedUndoDepth
                || view.annotations.contains(where: { $0.isMovable })
                || screenshotNeverOutput
        }

        guard hasChanges else { return true }

        let alert = NSAlert()
        alert.messageText = L("Save changes?")
        alert.informativeText = L("Your annotations will be lost if you close without saving.")
        alert.addButton(withTitle: L("Save & Close"))
        alert.addButton(withTitle: L("Discard"))
        alert.addButton(withTitle: L("Cancel"))
        alert.alertStyle = .warning

        alert.beginSheetModal(for: sender) { [weak self] response in
            guard let self = self else { return }
            switch response {
            case .alertFirstButtonReturn:
                // Save & Close — create history entry if needed, then save
                if self.historyEntryID == nil, let composited = view.captureSelectedRegion() {
                    let image = self.applyPostProcessing(composited)
                    self.ensureInHistory(compositedImage: image)
                } else {
                    self.saveToHistory()
                }
                sender.close()
            case .alertSecondButtonReturn:
                // Discard — close without saving, suppress re-triggering the warning
                self.historyEntryID = nil
                self.screenshotNeverOutput = false
                self.lastSavedUndoDepth = view.undoStack.count
                sender.close()
            default:
                break  // Cancel
            }
        }
        return false
    }

    func windowWillClose(_ notification: Notification) {
        sharePreparation.cancel()
        window?.cancelSharePreparation = nil
        backgroundRemovalToken?.cancel()
        backgroundRemovalToken = nil
        // Remove notification observers registered in show() — they capture weak refs
        // so there's no retain cycle, but leaving them registered across repeated
        // open/close cycles accumulates stale observers for the app's lifetime.
        for token in scrollViewObservers {
            NotificationCenter.default.removeObserver(token)
        }
        scrollViewObservers.removeAll()
        if let token = windowResizeObserver {
            NotificationCenter.default.removeObserver(token)
            windowResizeObserver = nil
        }
        overlayView?.reset()
        overlayView?.overlayDelegate = nil
        window?.contentView = nil
        overlayView = nil
        let closingWindow = window
        window = nil
        Self.activeControllers.removeAll { $0 === self }
        if Self.activeControllers.isEmpty {
            BeautifyRenderer.clearCachesIfInitialized()
            (NSApp.delegate as? AppDelegate)?.returnFocusIfNeeded()
        }
    }

    /// Save current editor state to the linked history entry (without closing).
    private func saveToHistory(preRenderedImage: NSImage? = nil) {
        guard let entryID = historyEntryID, let view = overlayView else { return }
        let finalImage: NSImage
        if let preRenderedImage {
            finalImage = preRenderedImage
        } else {
            guard let composited = view.captureSelectedRegion() else { return }
            finalImage = applyPostProcessing(composited)
        }
        let annotations = view.annotations.filter { $0.isMovable }
        let rawImage: NSImage? = annotations.isEmpty ? nil : view.captureSelectedRegionRaw()
        ScreenshotHistory.shared.updateEntry(
            id: entryID,
            compositedImage: finalImage,
            rawImage: rawImage,
            annotations: annotations.isEmpty ? nil : annotations)
        lastSavedUndoDepth = view.undoStack.count
        // Update floating thumbnail if it's still visible
        (NSApp.delegate as? AppDelegate)?.refreshThumbnail(for: entryID, image: finalImage)
    }

    /// Commit current editor state back to the history entry, then close.
    private func commitToHistory() {
        // Capture the final image before close tears down the view
        let finalImage: NSImage?
        if let view = overlayView, let composited = view.captureSelectedRegion() {
            finalImage = applyPostProcessing(composited)
        } else {
            finalImage = nil
        }
        saveToHistory(preRenderedImage: finalImage)
        window?.close()
        // Show a new floating thumbnail with the saved image
        if let image = finalImage, let entryID = historyEntryID {
            (NSApp.delegate as? AppDelegate)?.showFloatingThumbnail(image: image, historyEntryID: entryID)
        }
    }

    /// Called by output actions (copy, save, etc.) to persist changes to history.
    private func autoSaveToHistoryIfNeeded(compositedImage: NSImage) {
        screenshotNeverOutput = false
        if historyEntryID == nil {
            ensureInHistory(compositedImage: compositedImage)
        } else {
            saveToHistory(preRenderedImage: compositedImage)
        }
    }

    /// Apply image effects and beautify to the captured image.
    private func applyPostProcessing(_ image: NSImage) -> NSImage {
        var result = image
        if let view = overlayView, view.effectsActive {
            result = ImageEffects.apply(to: result, config: view.effectsConfig)
        }
        if let view = overlayView, view.beautifyEnabled {
            result = BeautifyRenderer.render(image: result, config: view.beautifyConfig)
        }
        return result
    }

    private func enforceAspectFitVisibility(logicalSize: NSSize) {
        guard let window = self.window,
              let container = window.contentView,
              let scrollView = container.subviews.compactMap({ $0 as? NSScrollView }).first else {
            return
        }

        // NSScrollView uses contentInsets to leave room for the bottom and right toolbars.
        // Precise safe margins: 8px top, 8px bottom, 8px each side (in addition to contentInsets).
        // Note: top bar is already outside scrollView.frame, so we only need 8px breathing room.
        let safeMarginTop: CGFloat = 8.0
        let safeMarginBottom: CGFloat = 8.0
        let safeMarginSide: CGFloat = 8.0

        let visibleWidth = scrollView.frame.width - scrollView.contentInsets.left - scrollView.contentInsets.right - safeMarginSide * 2
        let visibleHeight = scrollView.frame.height - scrollView.contentInsets.top - scrollView.contentInsets.bottom - safeMarginTop - safeMarginBottom

        guard visibleWidth > 0, visibleHeight > 0, logicalSize.width > 0, logicalSize.height > 0 else {
            return
        }

        let scaleX = visibleWidth / logicalSize.width
        let scaleY = visibleHeight / logicalSize.height
        let targetScale = min(scaleX, scaleY)

        // Don't upscale past 1.0; only downscale to fit
        let finalScale = min(targetScale, 1.0)

        scrollView.magnification = finalScale
    }
}

// MARK: - OverlayViewDelegate

extension DetachedEditorWindowController: OverlayViewDelegate {
    func overlayViewLogicalSizeDidChange(_ size: NSSize) {
        // Only auto-fit on the first logicalSize change (initial window layout).
        // Subsequent changes (e.g., tweaking beautify shadow/padding) should preserve
        // the user's current zoom level to avoid jarring re-zoom behavior.
        if !hasAppliedInitialZoomFit {
            enforceAspectFitVisibility(logicalSize: size)
            hasAppliedInitialZoomFit = true
        }
    }

    func overlayViewDidFinishSelection(_ rect: NSRect) {}
    func overlayViewSelectionDidChange(_ rect: NSRect) {}
    func overlayViewDidBeginSelection() {}
    func overlayViewRemoteSelectionDidChange(_ rect: NSRect) {}
    func overlayViewRemoteSelectionDidFinish(_ rect: NSRect) {}
    func overlayViewDidCancel() { window?.performClose(nil) }

    func overlayViewDidRequestCopy() {
        overlayViewDidConfirm()
    }

    func overlayViewDidConfirm() {
        guard let raw = overlayView?.captureSelectedRegion() else { return }
        let image = applyPostProcessing(raw)
        ImageEncoder.copyToClipboard(image)
        (NSApp.delegate as? AppDelegate)?.showFloatingThumbnail(image: image)
        autoSaveToHistoryIfNeeded(compositedImage: image)
        window?.close()
    }

    func overlayViewDidRequestSave() {
        guard let view = overlayView,
              let raw = view.captureSelectedRegion() else { return }
        let image = applyPostProcessing(raw)
        guard let window, !window.isSavingCapture else { return }
        let format = ImageEncoder.format
        let savePanel = NSSavePanel()
        savePanel.allowedContentTypes = [format.utType]
        savePanel.nameFieldStringValue = FilenameTemplateEngine.makeFilename(
            kind: .screenshot,
            fileExtension: format.fileExtension
        )
        savePanel.directoryURL = SaveDirectoryAccess.directoryHint()
        savePanel.beginSheetModal(for: window) { [weak self, weak window] response in
            guard response == .OK, let url = savePanel.url, let window, !window.isSavingCapture else { return }
            window.isSavingCapture = true
            self?.overlayView?.showOverlayHint(L("Saving screenshot…"))
            ImageSaveService.saveAsync(image, to: url, format: format) { [weak self, weak window] result in
                window?.isSavingCapture = false
                guard self?.window === window, window != nil else { return }
                (NSApp.delegate as? AppDelegate)?.showSaveResultToast(result)
                if case .success = result {
                    self?.autoSaveToHistoryIfNeeded(compositedImage: image)
                    self?.window?.close()
                }
            }
        }
    }

    func overlayViewDidRequestPin() {
        guard let raw = overlayView?.captureSelectedRegion() else { return }
        let image = applyPostProcessing(raw)
        (NSApp.delegate as? AppDelegate)?.showPin(image: image)
        autoSaveToHistoryIfNeeded(compositedImage: image)

        // 固定后关闭编辑器窗口
        window?.close()
    }

    func overlayViewDidRequestOCR() {
        guard let image = overlayView?.captureSelectedRegion(),
              let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }
        let shouldShowWindow = OCRPreferences.shouldShowWindow
        let ocrID: ObjectIdentifier?
        if shouldShowWindow {
            Self.activeOCRController?.close()
            let ocr = OCRResultController.loading()
            let id = ObjectIdentifier(ocr)
            ocr.onClose = {
                if let current = Self.activeOCRController, ObjectIdentifier(current) == id {
                    Self.activeOCRController = nil
                }
            }
            Self.activeOCRController = ocr
            ocrID = id
            ocr.show()
        } else {
            ocrID = nil
        }
        VisionOCR.recognizeText(in: cgImage) { [weak self, shouldShowWindow, ocrID] result in
            let targetOCR: OCRResultController? = {
                guard shouldShowWindow,
                      let ocrID,
                      let current = Self.activeOCRController,
                      ObjectIdentifier(current) == ocrID else { return nil }
                return current
            }()
            switch result {
            case .success(let text):
                let shouldCopy = OCRPreferences.shouldCopyToClipboard
                if shouldCopy && !text.isEmpty {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                }
                targetOCR?.showRecognizedText(text)
            case .failure(let error):
                targetOCR?.showOCRFailure("\(L("OCR failed")): \(error.localizedDescription)")
            }
            self?.window?.close()
        }
    }

    private func finishQuickSave(image: NSImage, actions: ScreenshotPostActions) {
        if actions.uploadAndCopyLink {
            (NSApp.delegate as? AppDelegate)?.uploadImage(image)
        }
        if actions.pinToScreen {
            (NSApp.delegate as? AppDelegate)?.showPin(image: image)
        }
        SoundManager.shared.playCapture()
        if actions.showQuickAccessOverlay {
            (NSApp.delegate as? AppDelegate)?.showFloatingThumbnail(image: image)
        }
        autoSaveToHistoryIfNeeded(compositedImage: image)
        window?.close()
    }

    func overlayViewDidRequestQuickSave() {
        guard let view = overlayView,
              let raw = view.captureSelectedRegion() else { return }
        let image = applyPostProcessing(raw)

        let actions = PostCaptureActionPreferences.screenshotActions

        if actions.copyToClipboard {
            ImageEncoder.copyToClipboard(image)
        }
        if actions.saveToFile {
            if let appDelegate = NSApp.delegate as? AppDelegate {
                appDelegate.saveImageToPreferredDirectory(image) { [weak self] result in
                    guard let self = self else { return }
                    if case .success = result {
                        self.finishQuickSave(image: image, actions: actions)
                    }
                }
            } else {
                saveImageToDirectory(image) { [weak self] result in
                    guard let self = self else { return }
                    switch result {
                    case .success:
                        self.finishQuickSave(image: image, actions: actions)
                    case .failure(let error):
                        let message = error.localizedDescription.isEmpty ? L("Save failed") : error.localizedDescription
                        self.overlayView?.showOverlayError(message)
                    }
                }
            }
        } else {
            finishQuickSave(image: image, actions: actions)
        }
    }

    func overlayViewDidRequestFileSave() {
        guard let view = overlayView,
              let raw = view.captureSelectedRegion() else { return }
        let image = applyPostProcessing(raw)
        if let appDelegate = NSApp.delegate as? AppDelegate {
            appDelegate.saveImageToPreferredDirectory(image) { [weak self] result in
                guard let self = self else { return }
                switch result {
                case .success:
                    self.autoSaveToHistoryIfNeeded(compositedImage: image)
                    self.window?.close()
                case .failure:
                    break
                }
            }
        } else {
            saveImageToDirectory(image) { [weak self] result in
                guard let self = self else { return }
                switch result {
                case .success:
                    self.autoSaveToHistoryIfNeeded(compositedImage: image)
                    self.window?.close()
                case .failure(let error):
                    let message = error.localizedDescription.isEmpty ? L("Save failed") : error.localizedDescription
                    view.showOverlayError(message)
                }
            }
        }
    }

    /// Ensure the current editor content is in screenshot history.
    /// Creates a history entry if one doesn't exist yet, and shows the Done button.
    private func ensureInHistory(compositedImage: NSImage) {
        guard historyEntryID == nil, let view = overlayView else { return }
        let annotations = view.annotations.filter { $0.isMovable }
        let rawImage: NSImage? = annotations.isEmpty ? nil : view.captureSelectedRegionRaw()
        // Use the returned id directly instead of assuming `add` prepends to
        // `entries.first` — that assumption breaks if insertion order ever changes
        // or another code path inserts concurrently.
        let newID = ScreenshotHistory.shared.add(
            image: compositedImage,
            rawImage: rawImage,
            annotations: annotations.isEmpty ? nil : annotations)
        historyEntryID = newID
        if historyEntryID != nil {
            topBar?.showDoneButton()
            topBar?.onDone = { [weak self] in self?.commitToHistory() }
        }
    }

    private func saveImageToDirectory(
        _ image: NSImage,
        completion: @escaping @MainActor (Result<URL, Error>) -> Void
    ) {
        // 使用统一的 ImageSaveService
        ImageSaveService.saveToDefaultDirectoryAsync(image, kind: .screenshot, completion: completion)
    }
    func overlayViewDidRequestUpload() {
        guard let raw = overlayView?.captureSelectedRegion() else { return }
        let image = applyPostProcessing(raw)
        (NSApp.delegate as? AppDelegate)?.uploadImage(image)
        autoSaveToHistoryIfNeeded(compositedImage: image)
        window?.close()
    }

    func overlayViewDidRequestShare(anchorView: NSView?) {
        guard let window, !window.isSavingCapture, shareDelegate == nil, !sharePreparation.isPreparing,
              let view = overlayView, let raw = view.captureSelectedRegion() else { return }
        let image = applyPostProcessing(raw)
        window.cancelSharePreparation = { [weak self] in
            self?.sharePreparation.cancel()
            self?.window?.cancelSharePreparation = nil
        }
        let format = ImageEncoder.format
        if format == .webp { view.showOverlayHint(L("Preparing image for sharing… Press Esc to cancel.")) }
        sharePreparation.start(image, format: format) { [weak self, weak anchorView] url, image in
            self?.window?.cancelSharePreparation = nil
            guard let self, self.window?.isVisible == true else {
                if let url { TemporaryFileManager.removeTemporaryFile(at: url) }
                return
            }
            guard let url else {
                self.overlayView?.showOverlayHint(L("Could not prepare image for sharing."))
                return
            }
            self.presentSharePicker(url, image: image, anchorView: anchorView)
        }
    }

    private func presentSharePicker(_ tempURL: URL, image: NSImage, anchorView: NSView?) {
        let picker = NSSharingServicePicker(items: [tempURL])
        // Deselect the current tool by switching to .select, and rebuild the toolbar
        // to reflect the change. Also suppress cursor updates while the system panel
        // is showing. This prevents the active tool cursor from being re-asserted over
        // the AirDrop popup via the .activeAlways tracking area.
        let savedTool = overlayView?.currentTool
        overlayView?.currentTool = .select
        overlayView?.requestToolbarRebuild(reason: "sharePicker")
        overlayView?.cursorUpdateSuppressed = true
        overlayView?.isSharingActive = true
        NSCursor.arrow.set()
        let delegate = SharePickerDelegate(
            onPick: { [weak self] service in
                // Keep the delegate alive until the chosen sharing service completes or fails.
            },
            onDismiss: { [weak self] in
                guard let self = self else { return }
                self.overlayView?.isSharingActive = false
                if let tool = savedTool { self.overlayView?.currentTool = tool }
                self.overlayView?.requestToolbarRebuild(reason: "shareDone")
                self.overlayView?.cursorUpdateSuppressed = false
                self.overlayView?.updateCursorForCurrentTool()
                self.shareDelegate = nil
            },
            onServiceWillShare: nil,
            onServiceDidShare: { [weak self] in
                guard let self = self else { return }
                self.overlayView?.isSharingActive = false
                if let tool = savedTool { self.overlayView?.currentTool = tool }
                self.overlayView?.requestToolbarRebuild(reason: "shareDone")
                self.overlayView?.cursorUpdateSuppressed = false
                self.overlayView?.updateCursorForCurrentTool()
                self.shareDelegate = nil
            },
            onServiceDidFail: { [weak self] _ in
                guard let self = self else { return }
                self.overlayView?.isSharingActive = false
                if let tool = savedTool { self.overlayView?.currentTool = tool }
                self.overlayView?.requestToolbarRebuild(reason: "shareDone")
                self.overlayView?.cursorUpdateSuppressed = false
                self.overlayView?.updateCursorForCurrentTool()
                self.shareDelegate = nil
            }
        )
        shareDelegate = delegate
        picker.delegate = delegate
        if let anchor = anchorView, anchor.window === window {
            picker.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minX)
        } else if let view = overlayView {
            picker.show(relativeTo: .zero, of: view, preferredEdge: .minY)
        }
        autoSaveToHistoryIfNeeded(compositedImage: image)
    }

    @available(macOS 14.0, *)
    func overlayViewDidRequestRemoveBackground() {
        guard let image = overlayView?.captureSelectedRegion() else { return }

        // Show loading state
        overlayView?.isRemovingBackground = true

        backgroundRemovalToken?.cancel()
        backgroundRemovalToken = BackgroundRemovalProcessor.removeBackground(from: image) { [weak self] token, result in
            guard let self = self else { return }
            guard self.backgroundRemovalToken === token else { return }
            self.backgroundRemovalToken = nil
            self.overlayView?.isRemovingBackground = false
            self.overlayView?.needsDisplay = true

            switch result {
            case .success(let finalImage):
                ImageEncoder.copyToClipboard(finalImage)
                (NSApp.delegate as? AppDelegate)?.showFloatingThumbnail(image: finalImage)
            case .failure(let error):
                self.overlayView?.showOverlayError(error.localizedDescription)
            }
        }
    }

    func overlayViewDidRequestDetach() {}
    func overlayViewDidRequestScrollCapture(rect: NSRect) {}
    func overlayViewDidRequestStopScrollCapture() {}
    func overlayViewDidRequestToggleAutoScroll() {}
    func overlayViewDidRequestAccessibilityPermission() {}
    func overlayViewDidChangeWindowSnapState() {}  // Not applicable in editor mode
    func overlayViewDidChangeAspectRatioLock() {}  // Not applicable in editor mode
    func overlayViewDidChangeMouseLocation() {}  // Not applicable in editor mode

    func overlayViewDidRequestAddCapture() {
        guard let editorWindow = window else { return }

        // Hide editor window while capturing
        editorWindow.orderOut(nil)

        ScreenCaptureManager.captureAllScreens { [weak self] captures in
            guard let self = self else { return }
            guard !captures.isEmpty else {
                editorWindow.makeKeyAndOrderFront(nil)
                return
            }

            let handler = AddCaptureOverlayHandler()
            handler.onCapture = { [weak self] image in
                guard let self = self else { return }
                self.addCapturedImage(image)
                self.addCaptureHandler = nil
            }
            handler.onCancel = { [weak self] in
                self?.window?.makeKeyAndOrderFront(nil)
                NSApp.activate(ignoringOtherApps: true)
                self?.addCaptureHandler = nil
            }
            self.addCaptureHandler = handler

            for capture in captures {
                let controller = OverlayWindowController(capture: capture)
                controller.overlayDelegate = handler
                controller.setAutoConfirmMode()  // no toolbars, auto-confirm on selection
                controller.showOverlay()
                handler.overlayControllers.append(controller)
            }
        }
    }

    private func addCapturedImage(_ image: NSImage) {
        guard let view = overlayView else { return }

        view.addCaptureImage(image)

        // Update top bar size label
        if let cg = view.screenshotImage?.cgImage(forProposedRect: nil, context: nil, hints: nil),
           let container = window?.contentView {
            for sub in container.subviews {
                if let topBar = sub as? EditorTopBarView {
                    topBar.updateSizeLabel(width: cg.width, height: cg.height)
                    break
                }
            }
        }

        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        window?.makeFirstResponder(view)
    }
}

// MARK: - Add Capture Overlay Handler

/// Lightweight delegate that handles the temporary overlay lifecycle during "Add Capture".
/// Captures the selected region and returns it to the editor controller.
@MainActor
private class AddCaptureOverlayHandler: NSObject, OverlayWindowControllerDelegate {

    var overlayControllers: [OverlayWindowController] = []
    var onCapture: ((NSImage) -> Void)?
    var onCancel: (() -> Void)?

    private func dismissOverlays() {
        for controller in overlayControllers {
            controller.dismiss()
        }
        overlayControllers.removeAll()
    }

    func overlayDidCancel(_ controller: OverlayWindowController) {
        dismissOverlays()
        onCancel?()
    }

    func overlayDidConfirm(
        _ controller: OverlayWindowController,
        capturedImage: NSImage?,
        annotationData: CaptureAnnotationData?,
        context: CaptureCompletionContext,
        windowTitle: String?,
        pinOrigin: NSPoint?
    ) {
        let image = capturedImage ?? overlayCrossScreenImage(controller, includeAnnotations: false)
        dismissOverlays()
        if let image = image {
            onCapture?(image)
        } else {
            onCancel?()
        }
    }

    func overlayDidRequestPin(_ controller: OverlayWindowController, image: NSImage, at globalOrigin: NSPoint) {
        dismissOverlays()
        onCapture?(image)
    }
    func overlayDidRequestOCR(image: CGImage, output: CaptureOCROutput) {}
    func overlayDidRequestUpload(_ controller: OverlayWindowController, image: NSImage) {}
    func overlayDidRequestScrollCapture(_ controller: OverlayWindowController, rect: NSRect, screen: NSScreen) {}
    func overlayDidRequestStopScrollCapture(_ controller: OverlayWindowController) {}
    func overlayDidRequestToggleAutoScroll(_ controller: OverlayWindowController) {}
    func overlayDidRequestAccessibilityPermission(_ controller: OverlayWindowController) {}
    func overlayDidBeginSelection(_ controller: OverlayWindowController) {
        // Clear selections on other overlays
        for other in overlayControllers where other !== controller {
            other.clearSelection()
            other.setRemoteSelection(.zero)
        }
    }
    func overlayDidChangeSelection(_ controller: OverlayWindowController, globalRect: NSRect) {
        for other in overlayControllers where other !== controller {
            let otherOrigin = other.screen.frame.origin
            let localRect = NSRect(x: globalRect.origin.x - otherOrigin.x,
                                   y: globalRect.origin.y - otherOrigin.y,
                                   width: globalRect.width, height: globalRect.height)
            let clipped = localRect.intersection(NSRect(origin: .zero, size: other.screen.frame.size))
            other.setRemoteSelection(clipped.isEmpty ? .zero : clipped, fullRect: localRect)
        }
    }
    func overlayDidRemoteResizeSelection(_ controller: OverlayWindowController, globalRect: NSRect) {}
    func overlayDidFinishRemoteResize(_ controller: OverlayWindowController, globalRect: NSRect) {}

    func overlayCrossScreenImage(_ controller: OverlayWindowController, includeAnnotations: Bool) -> NSImage? {
        let others = overlayControllers.filter { $0 !== controller && $0.remoteSelectionRect.width >= 1 }
        guard !others.isEmpty else { return nil }
        // Use AppDelegate's stitch method via direct replication (avoid tight coupling)
        let primaryOrigin = controller.screen.frame.origin
        let primarySel = controller.selectionRect
        let globalRect = NSRect(x: primarySel.origin.x + primaryOrigin.x,
                                y: primarySel.origin.y + primaryOrigin.y,
                                width: primarySel.width, height: primarySel.height)
        let scale = controller.screen.backingScaleFactor
        let pixelW = Int(globalRect.width * scale)
        let pixelH = Int(globalRect.height * scale)
        let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let cgCtx = CGContext(data: nil, width: pixelW, height: pixelH,
                                     bitsPerComponent: 8, bytesPerRow: pixelW * 4,
                                     space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        cgCtx.scaleBy(x: scale, y: scale)
        let allControllers = [controller] + others
        for c in allControllers {
            guard let screenshot = c.screenshotImage else { continue }
            let screenFrame = c.screen.frame
            let drawX = screenFrame.origin.x - globalRect.origin.x
            let drawY = screenFrame.origin.y - globalRect.origin.y
            let drawRect = NSRect(x: drawX, y: drawY, width: screenFrame.width, height: screenFrame.height)
            cgCtx.saveGState()
            cgCtx.clip(to: CGRect(x: 0, y: 0, width: globalRect.width, height: globalRect.height))
            let nsContext = NSGraphicsContext(cgContext: cgCtx, flipped: false)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = nsContext
            screenshot.draw(in: drawRect, from: .zero, operation: .copy, fraction: 1.0)
            NSGraphicsContext.restoreGraphicsState()
            cgCtx.restoreGState()
        }
        guard let cgImage = cgCtx.makeImage() else { return nil }
        return NSImage(cgImage: cgImage, size: globalRect.size)
    }

    func overlayDidChangeWindowSnapState(_ controller: OverlayWindowController) {
        // Notify all other overlays to redraw (for multi-monitor setups during "Add Capture" in editor)
        for other in overlayControllers where other !== controller {
            other.triggerRedraw()
        }
    }

    func overlayDidChangeAspectRatioLock(_ controller: OverlayWindowController) {
        // Notify all other overlays to redraw (for multi-monitor setups during "Add Capture" in editor)
        for other in overlayControllers where other !== controller {
            other.triggerRedraw()
        }
    }

    func overlayDidChangeMouseLocation(_ controller: OverlayWindowController) {
        // Notify all other overlays to redraw (for multi-monitor setups during "Add Capture" in editor)
        for other in overlayControllers where other !== controller {
            other.triggerRedraw()
        }
    }

    func overlayViewDidShowHint(
        message: String,
        opacity: CGFloat,
        colorString: String?,
        attributedString: NSAttributedString?
    ) {
        // Broadcast hint state to all overlays (for multi-monitor setups during "Add Capture" in editor)
        for controller in overlayControllers {
            controller.syncOverlayHint(
                message: message,
                opacity: opacity,
                colorString: colorString,
                attributedString: attributedString
            )
        }
    }

    func overlayViewDidShowError(message: String) {
        // Broadcast error state to all overlays (for multi-monitor setups during "Add Capture" in editor)
        for controller in overlayControllers {
            controller.syncOverlayError(message: message)
        }
    }
}
