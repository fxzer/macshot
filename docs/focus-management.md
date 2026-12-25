# 焦点与浮窗

MacShot 是菜单栏应用。焦点恢复的目标是让用户继续操作截图前的应用，同时保留需要显示的窗口。

## 按结束方式选择入口

| 场景 | 使用的入口 |
| --- | --- |
| 普通确认或取消 | [CaptureFlowCoordinator.dismissOverlays()](../macshot/App/CaptureFlowCoordinator.swift) 默认恢复焦点，撤销监听并在 `autoreleasepool` 内关闭浮层。 |
| 关闭编辑器、设置或 OCR 等普通窗口 | 通过 [AppDelegate.returnFocusIfNeeded()](../macshot/AppDelegate.swift) 交给焦点协调器。不要在各窗口关闭回调中另写激活策略。 |
| 钉图或上传 | 复用 `AppDelegate.performFloatingPanelOverlayAction`。参考[钉图和上传调用方](../macshot/App/AppDelegate+OverlayWindowControllerDelegate.swift)。 |

## 焦点如何恢复

[FocusCoordinator](../macshot/App/FocusCoordinator.swift) 保存本次截图前的应用，并独立跟踪最近激活的外部应用。普通恢复先取出并清空 `previousApp`。回到主队列后若仍有可见的标题窗口，保留当前焦点。否则切到 `.accessory`，依次尝试原应用、最近的外部应用、当前活跃的外部应用。只有都不可用时才调用 `NSApp.hide(nil)`。

浮窗路径先取出并清空本次记录，调用 `dismissOverlays(refocusPreviousApp: false)`，执行创建浮窗的动作，再异步激活仍有效的原应用。遗漏清空步骤会让以后关闭其他窗口时错误地切回旧应用。激活复用 `FocusCoordinator.activateApp`，保留 `.activateIgnoringOtherApps`。

要跨应用保留的浮窗设置 `hidesOnDeactivate = false`。[钉图窗口](../macshot/UI/Windows/PinWindowController.swift) 用 `orderFrontRegardless()`，避免抢焦点。`NSApp.hide(nil)` 会隐藏整个应用，包括这些浮窗。

## 实机验收

- 在外部应用输入文字，分别触发截图取消和完成，检查后续输入仍进入预期窗口。
- 钉图后切换应用，检查钉图持续可见。再切到另一应用，打开并关闭设置，确认不会跳回截图时的旧应用。
- 保留一个编辑器再关闭另一个，确认仍可操作前者。关闭最后一个窗口后检查菜单栏模式和焦点。
- 涉及上传时用已授权的测试环境或模拟结果验证提示窗，记录覆盖范围。
