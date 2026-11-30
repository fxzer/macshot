import Cocoa

private enum CaptureTriggerOrigin: String {
    case menuBar = "menu"
    case hotkey = "hotkey"
    case external = "external"
}

@MainActor
class AppDelegate: NSObject, NSApplicationDelegate {

    private let focusCoordinator = FocusCoordinator()
    private var settingsController: SettingsWindowController?
    private var ocrController: OCRResultController?
    private var latestCaptureOCRRequestID = 0
    private var historyOverlayController: HistoryOverlayController?
    private var menuCaptureShortcut: MenuTrackingCaptureShortcut?
    private lazy var launchCoordinator = AppLaunchCoordinator(
        dependencies: .init(
            setMenuBarIconVisible: { [weak self] visible in self?.setMenuBarIconVisible(visible) },
            statusBarSetup: { [weak self] in self?.statusBarController.setup() },
            captureAreaFromHotkey: { [weak self] in
                self?.beginCapture(intent: .area, triggerOrigin: .hotkey)
            },
            captureFullScreenFromHotkey: { [weak self] in
                self?.beginCapture(intent: .fullScreen, triggerOrigin: .hotkey)
            },
            showHistoryOverlay: { [weak self] in self?.showHistoryOverlay() },
            captureOCRFromHotkey: { [weak self] in
                self?.beginCapture(intent: .ocr, triggerOrigin: .hotkey)
            },
            captureSilentOCRFromHotkey: { [weak self] in
                self?.beginCapture(intent: .silentOCR, triggerOrigin: .hotkey)
            },
            quickCaptureFromHotkey: { [weak self] in
                self?.beginCapture(intent: .quickCapture, triggerOrigin: .hotkey)
            },
            scrollCaptureFromHotkey: { [weak self] in
                self?.beginCapture(intent: .scrollCapture, triggerOrigin: .hotkey)
            },
            openImageFromClipboard: { [weak self] in
                self?.routeHandler.openImageFromClipboard()
            },
            openSettings: { [weak self] in self?.openSettings() },
            hasActiveOverlaySession: { [weak self] in
                self?.captureFlowCoordinator.hasActiveOverlaySession ?? false
            },
            dismissOverlays: { [weak self] in self?.dismissOverlays() },
            pinHistoryImage: { [weak self] image in self?.showPin(image: image) },
            handleLanguageChange: { [weak self] in self?.handleLanguageChange() },
            defaultInteractionScreen: { [weak self] in self?.defaultInteractionScreen() },
            primeAudio: { SoundManager.shared.primeAudio() },
            handleOpenURLs: { [weak self] urls in self?.routeHandler.handleOpen(urls: urls) }
        )
    )
    private lazy var historyMenuController = HistoryMenuController()
    private lazy var routeHandler = AppRouteHandler(
        actions: .init(
            captureArea: { [weak self] in self?.beginCapture(intent: .area, triggerOrigin: .external) },
            captureFullScreen: { [weak self] in self?.beginCapture(intent: .fullScreen, triggerOrigin: .external) },
            quickCapture: { [weak self] in self?.beginCapture(intent: .quickCapture, triggerOrigin: .external) },
            captureOCR: { [weak self] in self?.beginCapture(intent: .ocr, triggerOrigin: .external) },
            scrollCapture: { [weak self] in self?.beginCapture(intent: .scrollCapture, triggerOrigin: .external) },
            showHistory: { [weak self] in self?.showHistoryOverlay() },
            openSettings: { [weak self] in self?.openSettings() }
        ),
        showError: { [weak self] message in
            self?.showStatusError(message: message)
        }
    )
    private lazy var statusBarController = StatusBarController(
        historyMenuController: historyMenuController,
        actions: .init(
            captureArea: { [weak self] in self?.beginCapture(intent: .area, triggerOrigin: .menuBar) },
            captureFullScreen: { [weak self] in self?.beginCapture(intent: .fullScreen, triggerOrigin: .menuBar) },
            captureOCR: { [weak self] in self?.beginCapture(intent: .ocr, triggerOrigin: .menuBar) },
            captureSilentOCR: { [weak self] in self?.beginCapture(intent: .silentOCR, triggerOrigin: .menuBar) },
            quickCapture: { [weak self] in self?.beginCapture(intent: .quickCapture, triggerOrigin: .menuBar) },
            scrollCapture: { [weak self] in self?.beginCapture(intent: .scrollCapture, triggerOrigin: .menuBar) },
            setDelaySeconds: { seconds in
                UserDefaults.standard.set(seconds, forKey: DefaultsKey.captureDelaySeconds)
            },
            showHistoryOverlay: { [weak self] in self?.showHistoryOverlay() },
            openImage: { [weak self] in self?.routeHandler.openImageFromMenu() },
            openFromClipboard: { [weak self] in self?.routeHandler.openImageFromClipboard() },
            openSettings: { [weak self] in self?.openSettings() },
            quit: { [weak self] in self?.quitApp() }
        )
    )
    private lazy var captureFlowCoordinator = CaptureFlowCoordinator(
        dependencies: .init(
            overlayDelegateProvider: { [weak self] in self },
            isRecordingInProgress: { [weak self] in self?.isRecordingInProgress() ?? false },
            rememberPreviousApp: { [weak self] app in self?.focusCoordinator.rememberPreviousApp(app) },
            restoreFocusIfNeeded: { [weak self] in self?.returnFocusIfNeeded() },
            defaultInteractionScreen: { [weak self] in self?.defaultInteractionScreen() },
            statusBarInteractionScreen: { [weak self] in self?.statusBarController.interactionScreen },
            showOnboarding: { [weak self] screen in self?.showOnboarding(on: screen) },
            showCaptureError: { [weak self] in self?.showStatusError(message: L("Capture timed out. Please try again.")) },
            hideThumbnails: { [weak self] in self?.hideOutputThumbnails() },
            showThumbnails: { [weak self] in self?.showOutputThumbnails() },
            excludedWindowNumbers: { [weak self] in self?.currentCaptureExcludedWindowNumbers() ?? [] }
        )
    )
    private lazy var outputCoordinator = ScreenshotOutputCoordinator(
        dependencies: .init(
            resolveTargetScreen: { [weak self] in self?.preferredOutputScreen() }
        )
    )
    lazy var overlaySessionCoordinator = OverlaySessionCoordinator(
        dependencies: .init(
            overlayControllers: { [weak self] in self?.overlayControllers ?? [] }
        )
    )
    lazy var scrollCaptureFlowCoordinator = ScrollCaptureFlowCoordinator(
        dependencies: .init(
            overlayControllers: { [weak self] in self?.overlayControllers ?? [] },
            dismissOverlays: { [weak self] in self?.dismissOverlays() },
            handleCompletedImage: { [weak self] image in self?.completeScrollCapture(with: image) },
            showError: { [weak self] message in self?.showStatusError(message: message) }
        )
    )

    func applicationDidFinishLaunching(_ aNotification: Notification) {
        migrateSoundSettings()
        HotkeyManager.shared.onRegistrationFailure = { [weak self] slots in
            let labels = slots.map(\.label).joined(separator: ", ")
            self?.showStatusError(message: String.localizedStringWithFormat(
                L("Hotkey registration failed: %@. It may conflict with another app — change it in Settings."),
                labels
            ))
        }
        NSApp.servicesProvider = self
        NSUpdateDynamicServices()
        guard launchCoordinator.applicationDidFinishLaunching() else { return }
        menuCaptureShortcut = MenuTrackingCaptureShortcut(
            shouldTrack: { [weak self] menu in
                guard let self else { return false }
                return self.statusBarController.isShowingMenu(menu) || self.settingsController?.window?.isKeyWindow == true
            },
            capture: { [weak self] menu in
                guard let self else { return }
                let statusScreen = self.statusBarController.isShowingMenu(menu)
                    ? self.statusBarController.interactionScreen : nil
                self.captureFlowCoordinator.beginAreaCapture(
                    tracking: menu,
                    on: statusScreen,
                    triggerOrigin: CaptureTriggerOrigin.hotkey.rawValue
                )
            }
        )
    }

    /// Migrate old sound settings to new semantic keys.
    private func migrateSoundSettings() {
        let oldKey = "playCopySound"
        let newCaptureKey = SoundSettings.captureEnabled

        // Only migrate if new key doesn't exist but old key does
        if UserDefaults.standard.object(forKey: newCaptureKey) == nil,
           let oldValue = UserDefaults.standard.object(forKey: oldKey) as? Bool {
            UserDefaults.standard.set(oldValue, forKey: newCaptureKey)
        }
    }

    private func showOnboarding(on preferredScreen: NSScreen? = nil) {
        launchCoordinator.showOnboarding(on: preferredScreen)
    }

    private func defaultInteractionScreen() -> NSScreen? {
        if let interactionScreen = statusBarController.interactionScreen {
            return interactionScreen
        }
        if let mouseScreen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) {
            return mouseScreen
        }
        return NSScreen.main ?? NSScreen.screens.first
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        launchCoordinator.applicationShouldHandleReopen(hasVisibleWindows: flag)
    }

    func setMenuBarIconVisible(_ visible: Bool) {
        statusBarController.setVisible(visible)
    }

    func updateDockIconVisibility() {
        let hasVisibleWindows = NSApp.windows.contains {
            $0.isVisible && $0.styleMask.contains(.titled)
        }
        NSApp.setActivationPolicy(
            AppVisibilityPreferences.shouldShowDockIcon && hasVisibleWindows ? .regular : .accessory
        )
    }

    func applicationWillTerminate(_ aNotification: Notification) {
        launchCoordinator.applicationWillTerminate()
    }

    deinit {
        MainActor.assumeIsolated {
            launchCoordinator.applicationWillTerminate()
        }
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
        return true
    }

    /// True when floating thumbnails or pin windows are visible.
    var hasVisibleFloatingPanels: Bool {
        outputCoordinator.hasVisibleFloatingPanels
    }

    private func preferredOutputScreen() -> NSScreen? {
        captureFlowCoordinator.currentCaptureTargetScreen()
    }

    private func currentCaptureExcludedWindowNumbers() -> [CGWindowID] {
        outputCoordinator.excludedWindowNumbers
    }

    private func hideOutputThumbnails() {
        outputCoordinator.hideThumbnails()
    }

    private func showOutputThumbnails() {
        outputCoordinator.showThumbnails()
    }

    private func showStatusError(message: String) {
        outputCoordinator.showStatusError(message: message)
    }

    private func isRecordingInProgress() -> Bool {
        false
    }

    /// Call when a macshot window closes. If no titled windows remain,
    /// switches to accessory activation policy and returns focus to
    /// the previous app (or the next regular app in line).
    func returnFocusIfNeeded() {
        focusCoordinator.returnFocusIfNeeded(
            isRecordingInProgress: { [weak self] in self?.isRecordingInProgress() ?? false },
            visibleWindows: { NSApp.windows }
        )
    }

    /// Activate another app using the modern cooperative activation API.
    static func activateApp(_ app: NSRunningApplication) {
        FocusCoordinator.activateApp(app)
    }

    // MARK: - Capture

    private func beginCapture(intent: CaptureIntent, triggerOrigin: CaptureTriggerOrigin) {
        captureFlowCoordinator.beginCapture(intent: intent, triggerOrigin: triggerOrigin.rawValue)
    }

    @objc private func showHistoryOverlay() {
        if let existing = historyOverlayController {
            existing.dismiss()
            historyOverlayController = nil
            return
        }
        let controller = HistoryOverlayController()
        controller.onDismiss = { [weak self] in
            self?.historyOverlayController = nil
        }
        controller.show()
        historyOverlayController = controller
    }

    private var overlayControllers: [OverlayWindowController] {
        captureFlowCoordinator.overlayControllers
    }

    func dismissOverlays(refocusPreviousApp: Bool = true) {
        scrollCaptureFlowCoordinator.handleOverlaysDismissed()
        captureFlowCoordinator.dismissOverlays(refocusPreviousApp: refocusPreviousApp)
    }

    func showFloatingThumbnail(image: NSImage, annotationData: CaptureAnnotationData? = nil, historyEntryID: String? = nil) {
        outputCoordinator.showFloatingThumbnail(
            image: image,
            annotationData: annotationData,
            historyEntryID: historyEntryID
        )
    }

    func refreshThumbnail(for entryID: String, image: NSImage) {
        outputCoordinator.refreshThumbnail(for: entryID, image: image)
    }

    func performScreenshotPostActions(
        image: NSImage,
        annotationData: CaptureAnnotationData?,
        historyEntryID: String?,
        windowTitle: String?,
        context: CaptureCompletionContext
    ) {
        outputCoordinator.performScreenshotPostActions(
            image: image,
            annotationData: annotationData,
            historyEntryID: historyEntryID,
            windowTitle: windowTitle,
            context: context
        )
    }

    func recognizeCaptureText(in image: CGImage, output: CaptureOCROutput) {
        latestCaptureOCRRequestID += 1
        let requestID = latestCaptureOCRRequestID
        let showsWindow = output.showsResultWindow
        let copiesToClipboard = output.copiesToClipboard
        dismissOverlays(refocusPreviousApp: !showsWindow)

        let resultWindow: OCRResultController?
        if showsWindow {
            ocrController?.close()
            let ocr = OCRResultController.loading()
            ocrController = ocr
            resultWindow = ocr
            ocr.show()
        } else {
            resultWindow = nil
        }

        VisionOCR.recognizeText(in: image) { [weak self, weak resultWindow] result in
            switch result {
            case .success(let text):
                if copiesToClipboard, !text.isEmpty, self?.latestCaptureOCRRequestID == requestID {
                    PasteboardWriter.writeString(text)
                }
                resultWindow?.showRecognizedText(text)
            case .failure(let error):
                resultWindow?.showOCRFailure("\(L("OCR failed")): \(error.localizedDescription)")
            }
        }
    }

    func performFloatingPanelOverlayAction(_ action: () -> Void) {
        let appToRefocus = focusCoordinator.peekPreviousApp()
        // Drain the captured app immediately. Without this, previousApp stays set and
        // a later returnFocusIfNeeded (e.g. when an editor/OCR/settings window closes
        // after the floating panel is shown) would re-activate the stale app at an
        // unrelated time. Mirrors the dismiss+clear pattern in RecordingFlowCoordinator.
        focusCoordinator.clearPreviousApp()
        dismissOverlays(refocusPreviousApp: false)
        action()
        if let app = appToRefocus,
           !app.isTerminated,
           app.bundleIdentifier != Bundle.main.bundleIdentifier {
            DispatchQueue.main.async { AppDelegate.activateApp(app) }
        }
    }

    private func completeScrollCapture(with image: NSImage) {
        ScreenshotHistory.shared.add(image: image)
        let entryID = ScreenshotHistory.shared.entries.first?.id
        performScreenshotPostActions(
            image: image,
            annotationData: nil,
            historyEntryID: entryID,
            windowTitle: nil,
            context: .standard
        )
    }

    func saveImageToPreferredDirectory(
        _ image: NSImage,
        kind: FilenameOutputKind = .screenshot,
        showInFinder: Bool = false,
        showFailureToast: Bool = true,
        completion: ((Result<URL, Error>) -> Void)? = nil
    ) {
        outputCoordinator.saveImageToPreferredDirectory(
            image,
            kind: kind,
            showInFinder: showInFinder,
            showFailureToast: showFailureToast,
            completion: completion
        )
    }

    func showSaveResultToast(_ result: Result<URL, Error>, showFailureToast: Bool = true) {
        outputCoordinator.showSaveResultToast(result, showFailureToast: showFailureToast)
    }

    // MARK: - Upload

    func uploadImage(_ image: NSImage) {
        outputCoordinator.uploadImage(image)
    }

    private func handleLanguageChange() {
        // Language changes can originate from an AppKit popup menu, so defer
        // rebuilding the status menu until that tracking loop has unwound.
        DispatchQueue.main.async { [weak self] in
            self?.statusBarController.rebuildMenu()
        }

        // Update OCR result window if open
        ocrController?.updateLocalization()

        // Update history overlay if open
        historyOverlayController?.updateLocalization()

        outputCoordinator.updateLocalization()
        launchCoordinator.updateLocalization()
    }

    func showPin(image: NSImage) {
        outputCoordinator.showPin(image: image)
    }

    func showPin(image: NSImage, at origin: NSPoint) {
        outputCoordinator.showPin(image: image, at: origin)
    }

    // MARK: - Open Image

    /// Handle files opened via Finder "Open With", drag-to-dock, or command line.
    func application(_ application: NSApplication, open urls: [URL]) {
        launchCoordinator.handleOpen(urls: urls)
    }

    // MARK: - Services

    /// Handles Finder Services / Quick Actions: "在 MacShot 编辑器中打开"
    @objc func openInMacShotEditor(_ pboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        var urls: [URL] = []
        if let fileURLs = pboard.readObjects(forClasses: [NSURL.self], options: nil) as? [URL] {
            urls = fileURLs
        } else if let filenames = pboard.propertyList(forType: NSPasteboard.PasteboardType("NSFilenamesPboardType")) as? [String] {
            urls = filenames.map { URL(fileURLWithPath: $0) }
        }

        guard !urls.isEmpty else {
            error.pointee = "No valid image files found" as NSString
            return
        }

        DispatchQueue.main.async { [weak self] in
            self?.routeHandler.handleOpen(urls: urls)
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    // MARK: - Settings

    @objc private func openSettings() {
        if settingsController == nil {
            settingsController = SettingsWindowController(onHotkeyChanged: { [weak self] in
                self?.launchCoordinator.registerHotkey()
                self?.statusBarController.rebuildMenu()
            })
        }
        settingsController?.showWindow()
    }

    // MARK: - Quit

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }

    /// Show a confirmation dialog before clearing all history. Reused by history panel trash button.
    func confirmClearHistory() {
        historyMenuController.confirmClearHistory()
    }
}
