import Cocoa

// MARK: - Custom Window subclass

class OverlayWindow: NSPanel {
    var isSavingCapture = false

    override func sendEvent(_ event: NSEvent) {
        if isSavingCapture && CaptureSaveInput.blocks(event.type) { return }
        super.sendEvent(event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if isSavingCapture && CaptureSaveInput.blocks(event.type) { return true }
        return super.performKeyEquivalent(with: event)
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override var autorecalculatesKeyViewLoop: Bool {
        get { false }
        set { }
    }

    /// Tags on `OverlayView` inline numeric `NSTextField`s (zoom). Field editor stays transparent so rounded pills drawn in `OverlayView` remain visible.
    private static let overlayInlineNumericFieldTags: Set<Int> = [889]

    override func fieldEditor(_ createFlag: Bool, for obj: Any?) -> NSText? {
        let editor = super.fieldEditor(createFlag, for: obj)
        guard let textView = editor as? NSTextView,
              let field = obj as? NSTextField,
              Self.overlayInlineNumericFieldTags.contains(field.tag)
        else { return editor }

        let font =
            field.font
            ?? NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        // Transparent so `OverlayView.drawSizeLabel` / `drawZoomLabel` rounded pills stay visible; opaque editor would hide corner radius and look taller.
        textView.drawsBackground = false
        textView.backgroundColor = .clear
        textView.textColor = .white
        textView.insertionPointColor = .white
        textView.typingAttributes = [
            .font: font,
            .foregroundColor: NSColor.white,
        ]
        textView.selectedTextAttributes = [
            .backgroundColor: NSColor.white.withAlphaComponent(0.35),
            .foregroundColor: NSColor.white,
        ]
        return textView
    }
}

enum CaptureSaveInput {
    static func blocks(_ type: NSEvent.EventType) -> Bool {
        switch type {
        case .keyDown, .keyUp, .flagsChanged, .leftMouseDown, .leftMouseUp, .leftMouseDragged,
             .rightMouseDown, .rightMouseUp, .rightMouseDragged, .otherMouseDown, .otherMouseUp, .otherMouseDragged,
             .scrollWheel, .beginGesture, .endGesture, .gesture, .magnify, .swipe, .rotate, .pressure:
            return true
        default:
            return false
        }
    }
}

/// 倒计时接收 Escape，但不激活应用，避免目标设置窗口在截图前隐藏。
final class CaptureCountdownPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}
