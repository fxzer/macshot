# MacShot 项目指令

MacShot 是原生 macOS 菜单栏截图与标注工具。Swift 5，最低 macOS 13.0。Bundle ID 为 `com.fxzer.macshot.macshot`。保留 App Sandbox、屏幕录制权限和现有 entitlements。

## 按任务查阅

只读取与本次改动相关的章节。遇到文档与代码不一致，先核对当前源码、工程设置和实际行为。

| 任务 | 入口 |
| --- | --- |
| 截图流程、工具、撤销、设置、存储、上传 | [架构与代码入口](docs/architecture.md) |
| 缩放、裁剪、绘制、像素映射、跨屏 | [画布与坐标](docs/coordinates.md) |
| 窗口、钉图、焦点恢复 | [焦点与浮窗](docs/focus-management.md) |
| 选择回归脚本、交互与性能验收 | [测试清单](docs/testing.md) |
| Release 编译、版本、标签、CI | [构建与发布](docs/release.md) |

## 本机构建与安装

- 安装或更新 `/Applications/MacShot.app` **只能**在仓库根目录直接运行 `./build.sh`。脚本默认构建 Release，会停止旧版、自签名、安装、清理多余的 LaunchServices 注册并重启应用。
- 禁止绕过脚本安装，禁止用 `cp`、`ditto` 手工复制应用，避免破坏签名、entitlements 和屏幕录制权限。
- 仅验证编译时按[构建说明](docs/release.md)运行 `xcodebuild`，必须指定 `-derivedDataPath /Users/fxj/m/macshot/DerivedData`，避免默认目录产生额外应用副本。不得用验证产物安装。
- 打标签前必须通过 Release 构建。检查构建退出码，不能只看过滤后的错误输出。发布前核对 `CHANGELOG.md` 和目标版本。
- 常用 Git、GitHub CLI 和文件检查命令加 `rtk` 前缀。`./build.sh` 和 `xcodebuild` 直接运行。

## 画布与标注

- `OverlayView` 和 `EditorView` 共享画布逻辑。通过 `isEditorMode` 和既有覆盖点处理差异。独立功能按职责放在 `UI/Overlay/` 的扩展中。
- 图像到像素的映射、合成、Vision 裁剪和特效的 `sourceImageBounds` 使用 `captureDrawRect`，禁止直接用视图 `bounds`。
- 视图点调用一次 `viewToCanvas()`。`startAnnotation(at:)` 接收画布点，禁止重复转换。定位文本框等子视图用 `canvasToView()`。编辑器缩放由 `NSScrollView` 处理，开启美化后还要考虑画布偏移。
- 新标注工具在 `macshot/UI/Tools/` 实现 `AnnotationToolHandler`，通过 `AnnotationCanvas` 访问状态，注册到 `toolHandlers`，避免把工具创建分支堆进 `OverlayView`。
- `AnnotationTool` 的整数编号写入历史和偏好，禁止重排或复用已废弃的编号 14。新增工具使用未占用的新编号。
- `Annotation` 是引用类型。快照使用 `clone()`。新增持久化属性时同步检查属性声明、`clone()` 和 `AnnotationCodable.swift` 中的 `CodableAnnotation`、`toCodable()`、`fromCodable()`。验证旧记录可读、新记录重开不丢字段、撤销重做一致。

## 窗口与交互

- 截图浮层、编辑器和工具栏沿用 AppKit。设置页沿用 `NSHostingView` 承载的 SwiftUI。优先使用原生控件、`NSTextView`、`NSPopover` 和 SF Symbols，避免自行绘制标准控件及重写命中逻辑。
- 工具栏和弹窗固定深色。使用自适应文字颜色前核对深色背景对比度。工具栏改动在系统浅色和深色外观下都要检查。
- 工具光标由鼠标所在窗口通过 `mouseMoved` 和 `updateCursorForPoint()` 更新。多屏上避免其他窗口抢设光标。
- 普通窗口关闭走 `AppDelegate.returnFocusIfNeeded()` 和 `FocusCoordinator`。钉图、上传复用 `performFloatingPanelOverlayAction`，避免残留旧焦点或调用 `NSApp.hide(nil)` 隐藏浮窗。
- 需要跨应用保留的浮窗设置 `hidesOnDeactivate = false`。钉图使用 `orderFrontRegardless()`，避免抢占键盘焦点。

## 并发、内存与数据

- 工程默认启用 MainActor 隔离。窗口、视图和交互状态在主线程更新。耗时截图、识别、编码和文件操作沿用现有后台路径，回主线程前检查请求是否已取消或过期。
- 遵守 `@MainActor` 隔离。仅当回调已保证处于目标执行器时才使用 `MainActor.assumeIsolated`。需要新系统 API 时检查可用性并保留最低版本路径。
- 鼠标跟踪热路径复用对象，避免逐事件分配。可能形成引用环的闭包使用 `[weak self]`。截图结束及时移除监听并在 `autoreleasepool` 内释放浮层与大图。
- 偏好使用 `UserDefaults`，凭据使用 `KeychainStore`，目录授权沿用安全作用域书签。打码改动同时检查导出像素和历史原图留存策略。

## 完成与验收

1. 修复问题时先尝试复现并记录触发条件，修复后重复原步骤。无法复现时区分已证实的原因和推断。
2. 按[测试清单](docs/testing.md)运行所有受影响模块的脚本。跨模块取并集。缺少覆盖时补充针对性用例或明确人工复核步骤。
3. UI 改动使用内置 Computer Use 验证关键交互和相邻路径。性能优化先测基线，再用相同条件复测，给出样本量、前后数据和画质等代价。
4. 分别报告实际运行的测试、编译、安装和实机结果。未执行或受阻的部分写明原因及影响，不把脚本通过当成实机通过。
