import AppKit

extension DetachedEditorWindowController {
    func saveImageToDirectory(_ image: NSImage, onSaved: @escaping () -> Void) {
        if let appDelegate = NSApp.delegate as? AppDelegate {
            appDelegate.saveImageToPreferredDirectory(image) { result in
                if case .success = result { onSaved() }
            }
        } else {
            ImageSaveService.saveToDefaultDirectoryAsync(image) { [weak self] result in
                switch result {
                case .success: onSaved()
                case .failure(let error): self?.overlayView?.showOverlayError(error.localizedDescription)
                }
            }
        }
    }

    func saveAndClose(showThumbnail: Bool = false) {
        guard let window, !window.isSavingCapture, let view = overlayView else { return }
        guard view.canExportWhileRedacting(), view.finishCrop(apply: true) else { return }
        view.commitTextFieldIfNeeded()
        if historySaveInProgress {
            // 等待当前后台历史写入结束后自动续接保存/关窗，不再吞掉用户的关闭意图。
            window.isSavingCapture = true
            pendingSaveAndCloseShowThumbnail = showThumbnail
            view.showOverlayHint(L("Saving screenshot…"))
            return
        }
        guard let composited = view.captureSelectedRegion() else {
            view.showOverlayError(L("Save failed"))
            return
        }
        let image = applyPostProcessing(composited)
        let history = ScreenshotHistory.shared
        if historyEntry.map({ !history.isCurrent($0) }) == true {
            view.showOverlayHint(ScreenshotHistory.WriteError.conflict.message)
            presentFileSave(image) { [weak window] in window?.close() }
            return
        }
        if historyEntry == nil && history.maxEntries == 0 {
            presentFileSave(image) { [weak window] in window?.close() }
            return
        }
        window.isSavingCapture = true
        view.showOverlayHint(L("Saving screenshot…"))
        saveToHistory(image) { [weak self, weak window] result in
            guard let self, let window, self.window === window else { return }
            window.isSavingCapture = false
            switch result {
            case .success(let entry):
                guard self.overlayView?.documentRevision == self.savedDocumentRevision else { return }
                window.close()
                if showThumbnail {
                    (NSApp.delegate as? AppDelegate)?.showFloatingThumbnail(image: image, historyEntryID: entry.id)
                }
            case .failure(let error) where error == .conflict || error == .disabled:
                self.overlayView?.showOverlayHint(error.message)
                self.presentFileSave(image) { [weak window] in window?.close() }
            case .failure(let error):
                self.overlayView?.showOverlayError(error.message)
            }
        }
    }

    func presentFileSave(_ image: NSImage, onSaved: @escaping () -> Void) {
        guard let window, !window.isSavingCapture else { return }
        let format = ImageEncoder.format
        let panel = NSSavePanel()
        panel.allowedContentTypes = [format.utType]
        panel.nameFieldStringValue = FilenameTemplateEngine.makeFilename(
            kind: .screenshot, fileExtension: format.fileExtension
        )
        panel.directoryURL = SaveDirectoryAccess.directoryHint()
        panel.beginSheetModal(for: window) { [weak self, weak window] response in
            guard response == .OK, let url = panel.url, let self, let window, !window.isSavingCapture else { return }
            window.isSavingCapture = true
            self.overlayView?.showOverlayHint(L("Saving screenshot…"))
            ImageSaveService.saveAsync(image, to: url, format: format) { [weak self, weak window] result in
                guard let self, let window, self.window === window else { return }
                window.isSavingCapture = false
                (NSApp.delegate as? AppDelegate)?.showSaveResultToast(result)
                if case .success = result { onSaved() }
                if case .failure(let error) = result {
                    self.overlayView?.showOverlayError(error.localizedDescription)
                }
            }
        }
    }

    func autoSaveToHistoryIfNeeded(compositedImage: NSImage) {
        screenshotNeverOutput = false
        if historySaveInProgress {
            // 前一次写入尚未完成时做脏标记，完成后补写最新状态，避免静默丢编辑。
            pendingAutoSave = true
            return
        }
        saveToHistory(compositedImage)
    }

    private func saveToHistory(_ image: NSImage, completion: ScreenshotHistory.WriteCompletion? = nil) {
        guard let view = overlayView else { completion?(.failure(.failed)); return }
        let history = ScreenshotHistory.shared
        let annotations = view.annotations.filter(\.isMovable)
        let raw = annotations.isEmpty ? nil : view.captureSelectedRegionRaw()
        let revision = view.documentRevision
        historySaveInProgress = true
        let finish: ScreenshotHistory.WriteCompletion = { [weak self] result in
            guard let self else {
                completion?(result)
                return
            }
            self.historySaveInProgress = false
            if case .success(let entry) = result {
                self.historyEntry = entry
                self.savedDocumentRevision = revision
                self.topBar?.showDoneButton()
                self.topBar?.onDone = { [weak self] in self?.saveAndClose(showThumbnail: true) }
                (NSApp.delegate as? AppDelegate)?.refreshThumbnail(for: entry.id, image: image)
            }
            completion?(result)
            self.drainPendingHistorySave(lastResult: result, lastImage: image)
        }
        if let historyEntry {
            history.updateEntry(historyEntry, compositedImage: image, rawImage: raw, annotations: annotations, completion: finish)
        } else {
            history.add(image: image, rawImage: raw, annotations: annotations, completion: finish)
        }
    }

    private func drainPendingHistorySave(lastResult: Result<HistoryEntry, ScreenshotHistory.WriteError>, lastImage: NSImage) {
        guard let window, let view = overlayView else { return }
        if let showThumbnail = pendingSaveAndCloseShowThumbnail {
            pendingSaveAndCloseShowThumbnail = nil
            pendingAutoSave = false
            window.isSavingCapture = false
            if case .success(let entry) = lastResult, view.documentRevision == savedDocumentRevision {
                window.close()
                if showThumbnail {
                    (NSApp.delegate as? AppDelegate)?.showFloatingThumbnail(image: lastImage, historyEntryID: entry.id)
                }
            } else {
                saveAndClose(showThumbnail: showThumbnail)
            }
            return
        }
        if pendingAutoSave {
            pendingAutoSave = false
            guard view.documentRevision != savedDocumentRevision,
                  let raw = view.captureSelectedRegion() else { return }
            saveToHistory(applyPostProcessing(raw))
        }
    }
}
