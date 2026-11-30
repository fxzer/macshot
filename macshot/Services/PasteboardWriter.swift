import AppKit

enum PasteboardWriter {
    struct WriteIntent {
        fileprivate let id: UUID
        fileprivate let changeCount: Int
    }

    private static var latestWriteID: UUID?

    static func beginWrite() -> WriteIntent {
        let id = UUID()
        latestWriteID = id
        return WriteIntent(id: id, changeCount: NSPasteboard.general.changeCount)
    }

    private static func isCurrent(_ intent: WriteIntent, on pasteboard: NSPasteboard) -> Bool {
        latestWriteID == intent.id && pasteboard.changeCount == intent.changeCount
    }

    @discardableResult
    static func writeString(_ value: String, ifCurrent intent: WriteIntent? = nil) -> Bool {
        let pasteboard = NSPasteboard.general
        let intent = intent ?? beginWrite()
        guard isCurrent(intent, on: pasteboard) else { return false }
        pasteboard.clearContents()
        return pasteboard.setString(value, forType: .string)
    }

    static func writeImage(_ data: Data, ifCurrent intent: WriteIntent) -> Int? {
        let pasteboard = NSPasteboard.general
        guard isCurrent(intent, on: pasteboard) else { return nil }
        pasteboard.clearContents()
        guard pasteboard.setData(data, forType: .png) else { return nil }
        return pasteboard.changeCount
    }

    /// Simulates Cmd+V keystroke to paste clipboard content into the frontmost application.
    /// Requires Accessibility permission.
    static func simulatePaste() {
        let source = CGEventSource(stateID: .combinedSessionState)
        let cmdKey: CGKeyCode = 55 // kVK_Command
        let vKey: CGKeyCode = 9    // kVK_ANSI_V

        guard let cmdDown = CGEvent(keyboardEventSource: source, virtualKey: cmdKey, keyDown: true),
              let vDown = CGEvent(keyboardEventSource: source, virtualKey: vKey, keyDown: true),
              let vUp = CGEvent(keyboardEventSource: source, virtualKey: vKey, keyDown: false),
              let cmdUp = CGEvent(keyboardEventSource: source, virtualKey: cmdKey, keyDown: false) else {
            return
        }

        vDown.flags = .maskCommand
        vUp.flags = .maskCommand

        cmdDown.post(tap: .cghidEventTap)
        vDown.post(tap: .cghidEventTap)
        vUp.post(tap: .cghidEventTap)
        cmdUp.post(tap: .cghidEventTap)
    }
}
