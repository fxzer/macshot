import AppKit

final class MenuTrackingCaptureShortcut: NSObject {
    private let shouldTrack: (NSMenu) -> Bool
    private weak var trackingMenu: NSMenu?
    private let capture: (NSMenu) -> Void
    private var runLoopObserver: CFRunLoopObserver?
    private var localMonitor: Any?
    private var captureRequested = false

    init(shouldTrack: @escaping (NSMenu) -> Bool, capture: @escaping (NSMenu) -> Void) {
        self.shouldTrack = shouldTrack
        self.capture = capture
        super.init()
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(menuDidBeginTracking(_:)), name: NSMenu.didBeginTrackingNotification, object: nil)
        center.addObserver(self, selector: #selector(menuDidEndTracking(_:)), name: NSMenu.didEndTrackingNotification, object: nil)
        center.addObserver(self, selector: #selector(stopTracking), name: NSApplication.didResignActiveNotification, object: NSApp)
    }

    @objc private func menuDidBeginTracking(_ notification: Notification) {
        guard trackingMenu == nil, let menu = notification.object as? NSMenu, shouldTrack(menu),
              HotkeyManager.shared.suspendAreaHotkeyForMenu() else { return }
        trackingMenu = menu
        CaptureDiagnostics.log("[macshot-perf][hotkey] monitoring area shortcut during menu tracking")

        let observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeSources.rawValue, true, 0) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.checkQueuedKey() }
        }
        runLoopObserver = observer
        let mode = CFRunLoopMode(RunLoop.Mode.eventTracking.rawValue as CFString)
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, mode)
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            self?.handleKey(event) == true ? nil : event
        }
    }

    @objc private func menuDidEndTracking(_ notification: Notification) {
        guard let menu = notification.object as? NSMenu, menu === trackingMenu else { return }
        stopTracking()
    }

    @objc private func stopTracking() {
        guard runLoopObserver != nil else { return }
        trackingMenu = nil
        captureRequested = false
        if let runLoopObserver { CFRunLoopObserverInvalidate(runLoopObserver) }
        runLoopObserver = nil
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        localMonitor = nil
        HotkeyManager.shared.resumeAreaHotkeyAfterMenu()
    }

    private func checkQueuedKey() {
        // 只查看队首。搜索整条队列会抢走菜单正在处理的鼠标事件。
        let mode = RunLoop.Mode.eventTracking
        guard let head = NSApp.nextEvent(matching: .any, until: nil, inMode: mode, dequeue: false),
              HotkeyManager.shared.matchesLocalCaptureAreaKey(head),
              let event = NSApp.nextEvent(matching: .keyDown, until: nil, inMode: mode, dequeue: true) else { return }
        _ = handleKey(event)
    }

    private func handleKey(_ event: NSEvent) -> Bool {
        guard let trackingMenu, HotkeyManager.shared.matchesLocalCaptureAreaKey(event) else { return false }
        if !captureRequested, !event.isARepeat {
            captureRequested = true
            capture(trackingMenu)
        }
        return true
    }
}
