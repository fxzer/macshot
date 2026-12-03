import Cocoa
import Combine
import Carbon

enum ShortcutConflictAlert {
    static func confirmReplacement(title: String, shortcut: String, existingAction: String, newAction: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = String.localizedStringWithFormat(
            L("Shortcut conflict message"),
            shortcut,
            existingAction,
            newAction
        )
        alert.alertStyle = .warning
        alert.addButton(withTitle: L("Replace"))
        alert.addButton(withTitle: L("Cancel"))
        return alert.runModal() == .alertFirstButtonReturn
    }

    static func showMessage(title: String, message: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.alertStyle = .warning
        alert.addButton(withTitle: L("OK"))
        alert.runModal()
    }
}

// MARK: - Global Hotkey Recording Model

class HotkeyRecordingModel: ObservableObject {
    @Published var recordingSlot: HotkeyManager.HotkeySlot?
    @Published var displayStrings: [HotkeyManager.HotkeySlot: String] = [:]

    private var localMonitor: Any?
    private var mouseMonitor: Any?
    private var mouseDownPosition: NSPoint?
    var onHotkeyChanged: (() -> Void)?

    init() {
        refreshAll()
    }

    func refreshAll() {
        for slot in HotkeyManager.HotkeySlot.allCases {
            displayStrings[slot] = HotkeyManager.displayString(for: slot)
        }
    }

    func startRecording(slot: HotkeyManager.HotkeySlot) {
        stopRecording()
        recordingSlot = slot

        localMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self = self else { return event }

            // Escape cancels (bare Esc only — ⌘+Esc etc. can be assigned as global shortcuts)
            if event.isBareEscapeForShortcutRecording {
                self.stopRecording()
                return nil
            }

            // Delete/Backspace clears
            if event.keyCode == 51 || event.keyCode == 117 {
                self.clearShortcut(slot: slot)
                return nil
            }

            let modifiers = event.modifierFlags
            var carbonMods: UInt32 = 0
            if modifiers.contains(.command) { carbonMods |= UInt32(cmdKey) }
            if modifiers.contains(.shift)   { carbonMods |= UInt32(shiftKey) }
            if modifiers.contains(.option)  { carbonMods |= UInt32(optionKey) }
            if modifiers.contains(.control) { carbonMods |= UInt32(controlKey) }
            let keyCode = UInt32(event.keyCode)
            if carbonMods == 0 && !HotkeyManager.isFunctionKey(keyCode) { return nil }
            self.assignShortcut(slot: slot, keyCode: keyCode, modifiers: carbonMods)
            return nil
        }

        // Track mouse down position to detect drags vs clicks
        mouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseUp, .leftMouseDown]) { [weak self] event in
            guard let self = self else { return event }

            if event.type == .leftMouseDown {
                // Record mouse down position
                self.mouseDownPosition = event.locationInWindow
                return event
            }

            if event.type == .leftMouseUp {
                if event.shouldCancelShortcutRecording(from: self.mouseDownPosition) { self.stopRecording() }
                self.mouseDownPosition = nil
                return event
            }

            return event
        }
    }

    func clearShortcut(slot: HotkeyManager.HotkeySlot) {
        stopRecording()
        HotkeyManager.disableHotkey(for: slot)
        displayStrings[slot] = L("None")
        onHotkeyChanged?()
    }

    func resetShortcut(slot: HotkeyManager.HotkeySlot) {
        stopRecording()
        assignShortcut(slot: slot, keyCode: slot.defaultKeyCode, modifiers: slot.defaultModifiers)
    }

    func stopRecording() {
        recordingSlot = nil
        if let m = localMonitor { NSEvent.removeMonitor(m); localMonitor = nil }
        if let m = mouseMonitor { NSEvent.removeMonitor(m); mouseMonitor = nil }
        mouseDownPosition = nil
    }

    deinit {
        if let m = localMonitor { NSEvent.removeMonitor(m) }
        if let m = mouseMonitor { NSEvent.removeMonitor(m) }
    }

    private func assignShortcut(slot: HotkeyManager.HotkeySlot, keyCode: UInt32, modifiers: UInt32) {
        stopRecording()

        if let conflictSlot = HotkeyManager.conflictingSlot(for: keyCode, modifiers: modifiers, excluding: slot) {
            let shortcut = HotkeyManager.modifierString(from: modifiers) + HotkeyManager.keyString(from: keyCode)
            let shouldReplace = ShortcutConflictAlert.confirmReplacement(
                title: L("Shortcut Conflict"),
                shortcut: shortcut,
                existingAction: conflictSlot.label,
                newAction: slot.label
            )
            guard shouldReplace else { return }
            HotkeyManager.disableHotkey(for: conflictSlot)
        }

        HotkeyManager.saveHotkey(for: slot, keyCode: keyCode, modifiers: modifiers)
        refreshAll()
        onHotkeyChanged?()
    }
}

// MARK: - Tool Shortcut Recording Model

class ToolShortcutRecordingModel: ObservableObject {
    @Published var recordingAction: ToolShortcutManager.Action?
    @Published var displayStrings: [ToolShortcutManager.Action: String] = [:]

    private var localMonitor: Any?
    private var mouseMonitor: Any?
    private var mouseDownPosition: NSPoint?

    init() {
        refreshAll()
    }

    func refreshAll() {
        for action in ToolShortcutManager.Action.allCases {
            displayStrings[action] = ToolShortcutManager.displayString(for: action)
        }
    }

    func startRecording(action: ToolShortcutManager.Action) {
        stopRecording()
        recordingAction = action

        localMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self = self else { return event }

            // Escape cancels (bare Esc only)
            if event.isBareEscapeForShortcutRecording {
                self.stopRecording()
                return nil
            }

            // Delete/Backspace clears
            if event.keyCode == 51 || event.keyCode == 117 {
                self.clearShortcut(action: action)
                return nil
            }

            guard !event.modifierFlags.contains(.command),
                  !event.modifierFlags.contains(.option),
                  !event.modifierFlags.contains(.control),
                  let char = event.charactersIgnoringModifiers?.lowercased(),
                  char.count == 1 else { return nil }

            self.assignShortcut(action: action, key: char)
            return nil
        }

        // Track mouse down position to detect drags vs clicks
        mouseMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseUp, .leftMouseDown, .rightMouseUp, .rightMouseDown, .otherMouseUp, .otherMouseDown]
        ) { [weak self] event in
            guard let self = self else { return event }

            if event.type == .leftMouseDown {
                // Record mouse down position
                self.mouseDownPosition = event.locationInWindow
                return event
            }

            if event.type == .rightMouseDown || event.type == .otherMouseDown {
                self.mouseDownPosition = event.locationInWindow
                return nil
            }

            if event.type == .rightMouseUp || event.type == .otherMouseUp {
                defer { self.mouseDownPosition = nil }
                guard let shortcut = ToolShortcutManager.shortcutValue(forMouseButton: event.buttonNumber) else {
                    return nil
                }
                if event.isShortcutClick(from: self.mouseDownPosition) {
                    self.assignShortcut(action: action, key: shortcut)
                    return nil
                }
                return nil
            }

            if event.type == .leftMouseUp {
                if event.shouldCancelShortcutRecording(from: self.mouseDownPosition) { self.stopRecording() }
                self.mouseDownPosition = nil
                return event
            }

            return event
        }
    }

    func clearShortcut(action: ToolShortcutManager.Action) {
        stopRecording()
        ToolShortcutManager.setKey("", for: action)
        displayStrings[action] = L("None")
    }

    func resetShortcut(action: ToolShortcutManager.Action) {
        stopRecording()
        assignShortcut(action: action, key: action.defaultKey)
    }

    func stopRecording() {
        recordingAction = nil
        if let m = localMonitor { NSEvent.removeMonitor(m); localMonitor = nil }
        if let m = mouseMonitor { NSEvent.removeMonitor(m); mouseMonitor = nil }
        mouseDownPosition = nil
    }

    deinit {
        if let m = localMonitor { NSEvent.removeMonitor(m) }
        if let m = mouseMonitor { NSEvent.removeMonitor(m) }
    }

    private func assignShortcut(action: ToolShortcutManager.Action, key: String) {
        stopRecording()

        let conflictAction = ToolShortcutManager.conflictingAction(for: key, excluding: action)
        let conflictRatio = ToolShortcutManager.isKeyboardShortcut(key)
            ? AspectRatioShortcutManager.conflictingRatio(for: key, excluding: nil) : nil
        if let conflictAction {
            let shouldReplace = ShortcutConflictAlert.confirmReplacement(
                title: L("Shortcut Conflict"),
                shortcut: ToolShortcutManager.displayString(forKey: key),
                existingAction: conflictAction.label,
                newAction: action.label
            )
            guard shouldReplace else { return }
        }

        if let conflictRatio {
            let shouldReplace = ShortcutConflictAlert.confirmReplacement(
                title: L("Shortcut Conflict"),
                shortcut: ToolShortcutManager.displayString(forKey: key),
                existingAction: conflictRatio.displayName,
                newAction: action.label
            )
            guard shouldReplace else { return }
        }

        if let conflictAction { ToolShortcutManager.setKey("", for: conflictAction) }
        if let conflictRatio { AspectRatioShortcutManager.setKey("", for: conflictRatio.id) }
        ToolShortcutManager.setKey(key, for: action)
        refreshAll()
    }


}

// MARK: - Shortcut recording

extension NSEvent {
    /// Escape without Command/Shift/Option/Control — used to cancel shortcut recording so ⌘+Esc can be recorded as a global hotkey.
    var isBareEscapeForShortcutRecording: Bool {
        guard keyCode == 53 else { return false }
        let mask: NSEvent.ModifierFlags = [.command, .shift, .option, .control]
        return modifierFlags.intersection(.deviceIndependentFlagsMask).intersection(mask).isEmpty
    }

    func isShortcutClick(from start: NSPoint?) -> Bool {
        guard let start else { return false }
        return hypot(start.x - locationInWindow.x, start.y - locationInWindow.y) < 5
    }

    func shouldCancelShortcutRecording(from start: NSPoint?) -> Bool {
        guard isShortcutClick(from: start), let contentView = window?.contentView else { return false }
        let point = contentView.superview?.convert(locationInWindow, from: nil) ?? locationInWindow
        guard let hit = contentView.hitTest(point) else { return false }
        let roles = ["Button", "Slider", "TextField", "Segment", "Control"]
        var view: NSView? = hit
        while let current = view, current !== contentView {
            if current is NSControl || roles.contains(where: String(describing: Swift.type(of: current)).contains) {
                return false
            }
            view = current.superview
        }
        return true
    }
}
