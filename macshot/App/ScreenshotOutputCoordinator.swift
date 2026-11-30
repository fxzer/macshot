import Cocoa
import UniformTypeIdentifiers

@MainActor
final class ScreenshotOutputCoordinator: NSObject, PinWindowControllerDelegate, StatusToastHost {

    struct Dependencies {
        let resolveTargetScreen: () -> NSScreen?
    }

    private let dependencies: Dependencies

    private var pinControllers: [PinWindowController] = []
    private var thumbnailControllers: [FloatingThumbnailController] = []
    // `internal` to satisfy `StatusToastHost.uploadToastController`; access stays
    // within the coordinator layer.
    var uploadToastController: UploadToastController?

    init(dependencies: Dependencies) {
        self.dependencies = dependencies
        super.init()
    }

    private var resolveTargetScreen: NSScreen? {
        dependencies.resolveTargetScreen()
    }

    var hasVisibleFloatingPanels: Bool {
        !thumbnailControllers.isEmpty || !pinControllers.isEmpty
    }

    var excludedWindowNumbers: [CGWindowID] {
        Array(Set(thumbnailControllers.compactMap { $0.windowNumberForCaptureExclusion })).sorted()
    }

    func hideThumbnails() {
        for controller in thumbnailControllers {
            controller.hideWindow()
        }
    }

    func showThumbnails() {
        for controller in thumbnailControllers {
            controller.showWindow()
        }
    }

    func updateLocalization() {
        for thumbnail in thumbnailControllers {
            thumbnail.updateLocalization()
        }
        for pin in pinControllers {
            pin.updateLocalization()
        }
        uploadToastController?.updateLocalization()
    }

    func showStatusError(message: String) {
        makeStatusToast().showError(message: message)
    }

    func showFloatingThumbnail(
        image: NSImage,
        annotationData: CaptureAnnotationData? = nil,
        historyEntryID: String? = nil
    ) {
        var memory = MemoryDiagnostics.makeScope(
            "ScreenshotOutput.showFloatingThumbnail",
            images: [
                ("image", image),
                ("annotationRawImage", annotationData?.rawImage)
            ],
            metadata: "historyEntryID=\(historyEntryID ?? "nil") thumbnails=\(thumbnailControllers.count)"
        )
        let enabled = UserDefaults.standard.object(forKey: "showFloatingThumbnail") as? Bool ?? true
        guard enabled else { return }

        let stacking = UserDefaults.standard.object(forKey: "thumbnailStacking") as? Bool ?? true
        if !stacking {
            thumbnailControllers.forEach { $0.dismiss() }
            thumbnailControllers.removeAll()
        }

        guard let screen = resolveTargetScreen ?? NSScreen.main ?? NSScreen.screens.first else { return }
        let displayID = screenDisplayID(for: screen)
        let screenFrame = screen.visibleFrame
        let padding: CGFloat = 16
        let gap: CGFloat = 8

        let screenControllers = thumbnailControllers.filter { $0.anchorDisplayID == displayID }
        var yOrigin = screenFrame.minY + padding
        if let topController = screenControllers.last {
            yOrigin = topController.windowFrame.maxY + gap
        }

        // Memory optimization: keep only a downscaled display image in the floating panel.
        // The drag/export actions still resolve the full screenshot lazily from history.
        let scale = CGFloat(UserDefaults.standard.object(forKey: "thumbnailScale") as? Double ?? 1.0)
        let thumbnailSize = NSSize(width: round(240 * scale), height: round(160 * scale))
        let thumbnailImage = makeThumbnailDisplayImage(from: image, targetSize: thumbnailSize)
        let exportImageProvider: () -> NSImage?
        if let historyEntryID {
            exportImageProvider = { [weak self] in
                self?.loadImageFromHistory(entryID: historyEntryID)
            }
        } else {
            exportImageProvider = { image }
        }

        let controller = FloatingThumbnailController(
            image: thumbnailImage,
            exportImageProvider: exportImageProvider
        )
        controller.historyEntryID = historyEntryID
        controller.onDismiss = { [weak self, weak controller] in
            guard let controller else { return }
            self?.thumbnailControllers.removeAll { $0 === controller }
            self?.reflowThumbnails(onDisplayID: controller.anchorDisplayID)
        }
        controller.onCopy = { [weak self, weak controller] in
            guard let controller, let image = self?.thumbnailOutput(from: controller) else { return }
            ImageEncoder.copyToClipboard(image) { [weak self, weak controller] changeCount in
                if changeCount != nil { controller?.dismiss() }
                else { self?.showStatusError(message: L("Could not copy the screenshot.")) }
            }
        }
        controller.onSave = { [weak self, weak controller] in
            guard let controller, let image = self?.thumbnailOutput(from: controller) else { return }
            self?.saveImageToPreferredDirectory(image) { [weak controller] result in
                if case .success = result { controller?.dismiss() }
            }
        }
        controller.onPin = { [weak self, weak controller] in
            guard let controller, let image = self?.thumbnailOutput(from: controller) else { return }
            self?.showPin(image: image)
            controller.dismiss()
        }
        let fallbackAnnotationData = (historyEntryID == nil) ? annotationData : nil
        controller.onEdit = { [weak self, weak controller] in
            guard let controller, let image = self?.thumbnailOutput(from: controller) else { return }
            if let fallbackAnnotationData {
                DetachedEditorWindowController.open(
                    image: fallbackAnnotationData.rawImage, annotations: fallbackAnnotationData.annotations
                )
            } else {
                self?.openEditorFromHistory(entryID: historyEntryID, fallbackImage: image)
            }
            controller.dismiss()
        }
        controller.onUpload = { [weak self, weak controller] in
            guard let controller, let image = self?.thumbnailOutput(from: controller) else { return }
            let provider = UploadProvider.current
            guard provider.confirmManualUpload(from: nil) else { return }
            self?.uploadImage(image, provider: provider)
            controller.dismiss()
        }
        controller.onCloseAll = { [weak self] in
            let all = self?.thumbnailControllers ?? []
            self?.thumbnailControllers.removeAll()
            for controller in all {
                controller.dismiss()
            }
        }
        controller.onSaveAll = { [weak self] in
            self?.saveAllThumbnailsToFolder()
        }
        thumbnailControllers.append(controller)
        controller.show(on: screen, atY: yOrigin)
        memory.finish(
            "thumbnail shown",
            images: [("thumbnailImage", thumbnailImage)],
            metadata: "thumbnails=\(thumbnailControllers.count) historyBackedEdit=\(historyEntryID != nil)"
        )
    }

    func refreshThumbnail(for entryID: String, image: NSImage) {
        for controller in thumbnailControllers where controller.historyEntryID == entryID {
            controller.updateImage(makeThumbnailDisplayImage(from: image, targetSize: controller.windowFrame.size))
        }
    }

    func performScreenshotPostActions(
        image: NSImage,
        annotationData: CaptureAnnotationData?,
        historyEntryID: String?,
        windowTitle: String?,
        context: CaptureCompletionContext
    ) {
        let actions = PostCaptureActionPreferences.screenshotActions
        var memory = MemoryDiagnostics.makeScope(
            "ScreenshotOutput.performPostActions",
            images: [("image", image), ("annotationRawImage", annotationData?.rawImage)],
            metadata: "historyEntryID=\(historyEntryID ?? "nil") context=\(context)"
        )

        if context == .copyOnly {
            ImageEncoder.copyToClipboard(image)
            SoundManager.shared.playCapture()
            return
        }
        let isSavingToFile = (actions.saveToFile && context != .manualSave) || context == .manualSave
        let shouldCopyPathOnSave = PostCaptureActionPreferences.copyPathOnSave && isSavingToFile

        if actions.copyToClipboard && !shouldCopyPathOnSave && !actions.uploadAndCopyLink {
            ImageEncoder.copyToClipboard(image)
            memory.step("copyToClipboard")
        }
        if actions.saveToFile && context != .manualSave {
            let showInFinder = UserDefaults.standard.bool(forKey: "screenshotShowInFinder")
            saveImageToPreferredDirectory(image, showInFinder: showInFinder, copyPath: !actions.uploadAndCopyLink)
            memory.step("saveToFile", metadata: "showInFinder=\(showInFinder)")
        }
        if actions.uploadAndCopyLink {
            uploadImage(image)
            memory.step("upload")
        }
        if actions.pinToScreen {
            showPin(image: image)
            memory.step("pin")
        }
        if actions.openEditor {
            if let data = annotationData {
                DetachedEditorWindowController.open(
                    image: data.rawImage,
                    annotations: data.annotations,
                    historyEntryID: historyEntryID
                )
            } else {
                DetachedEditorWindowController.open(
                    image: image,
                    tool: .select,
                    historyEntryID: historyEntryID,
                    disableBeautify: true
                )
            }
            memory.step("openEditor")
        }
        if actions.showQuickAccessOverlay {
            showFloatingThumbnail(image: image, annotationData: annotationData, historyEntryID: historyEntryID)
            memory.step("showQuickAccessOverlay", metadata: "thumbnails=\(thumbnailControllers.count)")
        }

        SoundManager.shared.playCapture()
        memory.finish(
            "post actions complete",
            metadata: "copy=\(actions.copyToClipboard) save=\(actions.saveToFile) upload=\(actions.uploadAndCopyLink) pin=\(actions.pinToScreen) editor=\(actions.openEditor) thumbnail=\(actions.showQuickAccessOverlay)"
        )
    }

    func saveImageToPreferredDirectory(
        _ image: NSImage,
        kind: FilenameOutputKind = .screenshot,
        showInFinder: Bool = false,
        showFailureToast: Bool = true,
        copyPath: Bool = true,
        completion: ((Result<URL, Error>) -> Void)? = nil
    ) {
        let clipboardIntent = copyPath && PostCaptureActionPreferences.copyPathOnSave ? PasteboardWriter.beginWrite() : nil
        ImageSaveService.saveToDefaultDirectoryAsync(image, kind: kind) { [weak self] result in
            self?.showSaveResultToast(result, showFailureToast: showFailureToast)
            if case .success(let fileURL) = result {
                if let clipboardIntent {
                    PasteboardWriter.writeString(fileURL.path, ifCurrent: clipboardIntent)
                }
                if showInFinder {
                    _ = FinderRevealService.reveal(fileURL)
                }
            }
            completion?(result)
        }
    }

    func showSaveResultToast(_ result: Result<URL, Error>, showFailureToast: Bool = true) {
        let toast = makeStatusToast()
        switch result {
        case .success(let fileURL):
            toast.showSaveSuccess(fileURL: fileURL)
        case .failure(let error):
            guard showFailureToast else { return }
            let message = error.localizedDescription.isEmpty ? L("Save failed") : error.localizedDescription
            toast.showSaveError(message: message)
        }
    }

    func uploadImage(_ image: NSImage, provider: UploadProvider? = nil) {
        showUploadProgress(image: image, provider: provider ?? .current)
    }

    func showPin(image: NSImage, at origin: NSPoint? = nil) {
        MemoryDiagnostics.snapshot(
            "ScreenshotOutput.showPin",
            images: [("image", image)],
            metadata: "pinsBefore=\(pinControllers.count)"
        )
        let pin = PinWindowController(image: image, at: origin)
        pin.delegate = self
        pin.show()
        pinControllers.append(pin)
        MemoryDiagnostics.snapshot("ScreenshotOutput.showPin.after", metadata: "pins=\(pinControllers.count)")
    }

    func pinWindowDidClose(_ controller: PinWindowController) {
        pinControllers.removeAll { $0 === controller }
    }

    private func screenDisplayID(for screen: NSScreen?) -> CGDirectDisplayID? {
        guard let screen else { return nil }
        return screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
    }

    private func saveAllThumbnailsToFolder() {
        let images = thumbnailControllers.compactMap { $0.loadExportImage() }
        guard !images.isEmpty else { return }

        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = "Save Here"
        panel.message = "Choose a folder to save \(images.count) screenshot\(images.count == 1 ? "" : "s")"
        FilePanelPresenter.begin(panel) { [weak self] response in
            guard response == .OK, let dirURL = panel.url else { return }

            DispatchQueue.global(qos: .userInitiated).async {
                var firstError: Error?
                for image in images {
                    switch ImageSaveService.save(image, in: dirURL) {
                    case .success:
                        break
                    case .failure(let error):
                        firstError = firstError ?? error
                    }
                }
                DispatchQueue.main.async {
                    guard let self else { return }
                    if let error = firstError {
                        self.makeStatusToast().showSaveError(
                            message: error.localizedDescription.isEmpty ? L("Save failed") : error.localizedDescription
                        )
                    } else {
                        let all = self.thumbnailControllers
                        self.thumbnailControllers.removeAll()
                        for controller in all {
                            controller.dismiss()
                        }
                    }
                }
            }
        }
    }

    private func reflowThumbnails(onDisplayID targetDisplayID: CGDirectDisplayID? = nil) {
        let padding: CGFloat = 16
        let gap: CGFloat = 8

        let displayIDs: [CGDirectDisplayID?]
        if let targetDisplayID {
            displayIDs = [targetDisplayID]
        } else {
            var orderedDisplayIDs: [CGDirectDisplayID?] = []
            for controller in thumbnailControllers where !orderedDisplayIDs.contains(controller.anchorDisplayID) {
                orderedDisplayIDs.append(controller.anchorDisplayID)
            }
            displayIDs = orderedDisplayIDs
        }

        for displayID in displayIDs {
            guard let screen = NSScreen.screens.first(where: { screenDisplayID(for: $0) == displayID })
                ?? NSScreen.main
                ?? NSScreen.screens.first else { continue }
            var y = screen.visibleFrame.minY + padding
            for controller in thumbnailControllers where controller.anchorDisplayID == displayID {
                let height = controller.windowFrame.height
                controller.moveTo(y: y)
                y += height + gap
            }
        }
    }

    private func showUploadProgress(image: NSImage, provider: UploadProvider) {
        let toast = makeStatusToast()
        if let readinessError = provider.readinessErrorText {
            toast.showError(message: readinessError)
            return
        }
        toast.show(status: L("Uploading..."))
        let clipboardIntent = PasteboardWriter.beginWrite()
        let format: ImageEncoder.Format = provider == .imgbb ? .png : ImageEncoder.format
        let filename = provider == .s3
            ? FilenameTemplateEngine.makeUploadFilename(fileExtension: format.fileExtension)
            : FilenameTemplateEngine.makeFilename(kind: .screenshot, fileExtension: format.fileExtension)
        let contentType = format.utType.preferredMIMEType ?? "application/octet-stream"

        DispatchQueue.global(qos: .userInitiated).async {
            let data = ImageEncoder.encode(image, as: format)
            DispatchQueue.main.async {
                guard let data else {
                    toast.showError(message: L("Failed to encode image"))
                    return
                }
                let progress: (Double) -> Void = { toast.updateProgress($0) }
                let complete: (Result<ImageUploadResult, Error>) -> Void = { result in
                    switch result {
                    case .success(let upload):
                        let copied = PasteboardWriter.writeString(upload.link, ifCurrent: clipboardIntent)
                        UploadHistoryStore.append(
                            link: upload.link, deleteURL: upload.deleteURL, provider: provider.rawValue, thumbnail: image
                        )
                        toast.showSuccess(link: upload.link, copied: copied)
                    case .failure(let error):
                        toast.showError(message: error.localizedDescription)
                    }
                }
                let completeLink: (Result<String, Error>) -> Void = { result in
                    complete(result.map { ImageUploadResult(link: $0, deleteURL: "") })
                }
                switch provider {
                case .gdrive:
                    GoogleDriveUploader.shared.upload(
                        data: data, filename: filename, mimeType: contentType, progress: progress, completion: completeLink
                    )
                case .s3:
                    S3Uploader.shared.upload(
                        data: data, filename: filename, contentType: contentType, progress: progress, completion: completeLink
                    )
                case .cfimgbed:
                    CloudflareImgBedUploader.shared.upload(
                        data: data, filename: filename, contentType: contentType, progress: progress, completion: completeLink
                    )
                case .imgbb:
                    ImageUploader.upload(pngData: data, progress: progress, completion: complete)
                }
            }
        }
    }

    private func thumbnailOutput(from controller: FloatingThumbnailController) -> NSImage? {
        let image = controller.loadExportImage()
        if image == nil { showStatusError(message: L("This screenshot is no longer available.")) }
        return image
    }

    // MARK: - History Image Loading Helpers

    private func makeThumbnailDisplayImage(from image: NSImage, targetSize: NSSize) -> NSImage {
        let sourceSize = image.size
        guard sourceSize.width > 0, sourceSize.height > 0,
              targetSize.width > 0, targetSize.height > 0 else {
            return image
        }

        // Rasterized thumbnail — the previous drawing-handler closure captured
        // the full-resolution screenshot and pinned it while the panel was open.
        return ImageRasterizer.downscale(
            image, maxDimension: max(targetSize.width, targetSize.height))
    }

    private func loadImageFromHistory(entryID: String?) -> NSImage? {
        guard let entryID,
              let entry = ScreenshotHistory.shared.entries.first(where: { $0.id == entryID }) else {
            return nil
        }
        return ScreenshotHistory.shared.loadImage(for: entry)
    }

    /// Open editor from history entry, with fallback to provided image
    private func openEditorFromHistory(entryID: String?, fallbackImage: NSImage?) {
        MemoryDiagnostics.snapshot(
            "ScreenshotOutput.openEditorFromHistory.begin",
            images: [("fallbackImage", fallbackImage)],
            metadata: "entryID=\(entryID ?? "nil")"
        )
        if let entryID = entryID,
           let entry = ScreenshotHistory.shared.entries.first(where: { $0.id == entryID }),
           let rawImage = ScreenshotHistory.shared.loadRawImage(for: entry),
           let annotations = ScreenshotHistory.shared.loadAnnotations(for: entry) {
            DetachedEditorWindowController.open(
                image: rawImage,
                annotations: annotations,
                historyEntryID: entryID
            )
            MemoryDiagnostics.snapshot(
                "ScreenshotOutput.openEditorFromHistory.loadedEditable",
                images: [("rawImage", rawImage)],
                metadata: "entryID=\(entryID) annotations=\(annotations.count)"
            )
        } else if let historyImage = loadImageFromHistory(entryID: entryID) {
            DetachedEditorWindowController.open(
                image: historyImage,
                historyEntryID: entryID,
                disableBeautify: true
            )
            MemoryDiagnostics.snapshot(
                "ScreenshotOutput.openEditorFromHistory.loadedComposited",
                images: [("historyImage", historyImage)],
                metadata: "entryID=\(entryID ?? "nil")"
            )
        } else if let fallback = fallbackImage {
            DetachedEditorWindowController.open(
                image: fallback,
                historyEntryID: entryID,
                disableBeautify: true
            )
            MemoryDiagnostics.snapshot(
                "ScreenshotOutput.openEditorFromHistory.fallback",
                images: [("fallbackImage", fallback)],
                metadata: "entryID=\(entryID ?? "nil")"
            )
        }
    }
}
