import Cocoa

extension OverlayView {
    func performRedaction(_ target: AutoRedactor.Target, emptyHint: String) {
        guard let context = currentRedactionContext, redactionRequestID == nil else { return }
        let id = UUID()
        redactionRequestID = id
        showOverlayHint(L("Detecting sensitive regions…"))
        cancelRedactionRequest = AutoRedactor.redact(
            target,
            screenshot: context.screenshot,
            selectionRect: context.selectionRect,
            captureDrawRect: context.captureDrawRect,
            tool: context.redactTool,
            color: context.color,
            sourceImage: context.sourceImage
        ) { [weak self] result in
            guard let self, self.redactionRequestID == id else { return }
            self.redactionRequestID = nil
            self.cancelRedactionRequest = nil
            guard self.state == .selected, self.screenshotImage === context.screenshot else { return }
            switch result {
            case .success(let annotations) where annotations.isEmpty:
                self.showOverlayHint(emptyHint)
            case .success(let annotations):
                self.appendAnnotations(annotations)
                self.showOverlayHint(L("Redaction applied"))
            case .failure:
                self.showOverlayError(L("Redaction failed. Review the selection before exporting."))
            }
        }
    }

    func cancelPendingRedaction() {
        redactionRequestID = nil
        cancelRedactionRequest?()
        cancelRedactionRequest = nil
    }

    func canExportWhileRedacting() -> Bool {
        guard redactionRequestID == nil else {
            showOverlayHint(L("Wait for redaction to finish before exporting."))
            return false
        }
        return true
    }

    func performAutoRedact() {
        performRedaction(.sensitiveText, emptyHint: L("No sensitive content detected"))
    }

    func performRedactAllText() {
        performRedaction(.allText, emptyHint: L("No text detected"))
    }

    func performRedactFaces() {
        performRedaction(.faces, emptyHint: L("No faces detected"))
    }

    func performRedactPeople() {
        performRedaction(.people, emptyHint: L("No people detected"))
    }
}
