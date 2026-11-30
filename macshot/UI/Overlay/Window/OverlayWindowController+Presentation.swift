import Cocoa

extension OverlayWindowController {
    func presentWindow(_ window: OverlayWindow, acceptInputIfReady: Bool) {
        window.orderFrontRegardless()
        if acceptInputIfReady {
            makeKey()
        }
    }

    func makeKey() {
        guard !isDismissed, captureAsset != nil,
              let window = overlayWindow, window.isVisible,
              let view = overlayView, view.screenshotImage != nil,
              !view.suppressBackdropUntilCapture else { return }

        // 非激活面板取得键盘焦点时，系统仍可能结束菜单跟踪。先绘制含菜单的截图底图，
        // 避免透明占位窗在菜单关闭与截图画面出现之间露出桌面。
        guard !isWaitingForFirstFrameToMakeKey else { return }
        guard view.hasEmittedFirstFrame else {
            isWaitingForFirstFrameToMakeKey = true
            return
        }
        window.ignoresMouseEvents = false
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(view)
        view.refreshWindowSnapHoverAtMouseLocation()
        CaptureDiagnostics.log("[macshot-perf][overlay] INPUT READY total=\(String(format: "%.1f", (CFAbsoluteTimeGetCurrent() - presentationStartedAt) * 1000))ms key=\(window.isKeyWindow) active=\(NSApp.isActive)")
        if window.isKeyWindow {
            onInputReady?()
        }
    }

    func firstFrameDidDraw() {
        overlayView?.prepareRegionSnapBitmap()
        onFirstFrameShown?()
        onFirstFrameShown = nil

        guard isWaitingForFirstFrameToMakeKey else { return }
        // 等绘制回调返回，让 AppKit 完成这次窗口更新，再接管输入。
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.isWaitingForFirstFrameToMakeKey = false
            self.makeKey()
        }
    }
}
