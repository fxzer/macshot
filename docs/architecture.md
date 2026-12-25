# MacShot 架构与代码入口

下列路径相对 `macshot/`。按问题查入口，完整文件列表可在仓库根目录用 `rtk git ls-files macshot` 查询。Xcode 使用文件系统同步组，通常无需为新增 Swift 文件手改工程文件。

## 从快捷键到截图结果

| 阶段 | 入口和职责 |
| --- | --- |
| 应用启动 | [main.swift](../macshot/main.swift) 和 [AppDelegate](../macshot/AppDelegate.swift) 组装依赖。`App/AppLaunchCoordinator.swift` 处理启动，`App/StatusBarController.swift` 管理菜单栏，`Services/HotkeyManager.swift` 注册全局快捷键。 |
| 发起截图 | [CaptureFlowCoordinator](../macshot/App/CaptureFlowCoordinator.swift) 处理截图意图、菜单跟踪、倒计时、预取结果、请求编号、超时和浮层清理。排查旧任务覆盖新请求时检查编号与 `CaptureRequestWatchdog`。 |
| 取图与跨屏 | [ScreenCaptureManager](../macshot/Capture/ScreenCaptureManager.swift) 和 `Capture/WindowListDisplaySnapshot.swift` 提供取图路径。跟踪目标屏幕、排除窗口、倍率和颜色空间。相邻屏准备见 `prepareAdjacentScreens`。跨屏选区、远端调整和合成见 [OverlaySessionCoordinator](../macshot/App/OverlaySessionCoordinator.swift)。 |
| 交互和回调 | `OverlayViewDelegate` 将画布事件交给窗口控制器。截图窗口通过 `OverlayWindowControllerDelegate` 转到 [AppDelegate 的回调扩展](../macshot/App/AppDelegate+OverlayWindowControllerDelegate.swift)。独立编辑器另走编辑器控制器。 |
| 输出 | [ScreenshotOutputCoordinator](../macshot/App/ScreenshotOutputCoordinator.swift) 管理截图后动作、保存、缩略图、钉图和上传。图片编码查 `Processors/ImageEncoder.swift`，剪贴板、文件保存、分享分别查 `Services/` 中的 `PasteboardWriter`、`ImageSaveService`、`ShareImagePreparation`。 |
| 结束 | 先区分取消、普通输出和需要保留浮窗的输出。按[焦点规则](focus-management.md)恢复原应用并释放浮层资源。 |

## 画布和编辑器

[OverlayView](../macshot/UI/Overlay/Core/OverlayView.swift) 负责选区、交互和绘制。选区通常从 `idle` 进入 `selecting`，完成后进入 `selected`。扩展按职责放在 `UI/Overlay/` 下。

| 目录 | 排查内容 |
| --- | --- |
| `Core/`、`State/` | 生命周期、协议、工具、预览和渲染状态 |
| `Window/`、`Panels/` | 窗口创建、首帧展示、输入接管、分享、HUD、提示与预览 |
| `Input/`、`Selection/` | 键鼠路由、光标、命中、选区拖拽与缩放、比例锁定、区域和窗口吸附 |
| `Editing/` | 标注选择、属性、剪贴板、文本、图像变换和撤销重做 |
| `Rendering/` | [绘制管线](../macshot/UI/Overlay/Rendering/OverlayView+DrawPipeline.swift)、背景与遮罩、选区、标注缓存、辅助线、输出合成。`Renderers/` 存放具体工具的绘制逻辑。 |
| `Controls/`、`Modes/` | 工具栏定位、选项和弹窗、缩放、取色、美化、滚动截图、自动遮盖 |

`UI/Editor/` 中的 `DetachedEditorWindowController` 持有滚动视图、`CenteringClipView`、`EditorView` 和顶栏。通过 `activeControllers` 保持窗口生命周期。浮层与编辑器共享画布逻辑，编辑器隐藏浮层选框。拖拽、平移、裁剪、缩放、美化偏移见[坐标与像素](coordinates.md)。

`UI/Toolbar/` 下的 `ToolbarStripView`、`ToolbarButtonView` 和 `ToolOptionsRowView` 是实际子视图。选色、表情、渐变等弹窗见 `UI/Popover/` 与 `PopoverHelper`。设置窗口由 [SettingsWindowController](../macshot/UI/Windows/SettingsWindowController.swift) 承载 [SwiftUISettingsView](../macshot/UI/Windows/Settings/SwiftUISettingsView.swift)。钉图、缩略图、历史、OCR 和上传提示窗口在 `UI/Windows/`。

## 标注和撤销

- [AnnotationTool](../macshot/Model/Annotation.swift) 定义工具及持久化编号。铅笔、线段、箭头、矩形、填充矩形、椭圆、荧光笔、文字、编号、印章、马赛克、模糊、测量、放大镜、选择、裁剪和取色的枚举与工具栏入口不一定一一对应。编号 14 已停用。
- [AnnotationToolHandler](../macshot/UI/Tools/AnnotationToolHandler.swift) 通过 `AnnotationCanvas` 获取颜色、线宽、标注、撤销和辅助线。新工具实现 `start`、`update`、`finish` 并在 `OverlayView.toolHandlers` 注册。选择与交互见 `Editing/`，取色见 `Modes/`，裁剪见 `UI/Editor/EditorView+Crop.swift`。
- 文字命中与创建由画布路由。[TextEditingController](../macshot/UI/Tools/TextEditingController.swift) 经 `TextEditingCanvas` 转换坐标并提交标注，管理 `NSTextView` 生命周期、格式和取消。
- [UndoEntry](../macshot/UI/Overlay/Editing/UndoEntry.swift) 区分 `.added`、`.deleted`、`.deletedBatch`、`.imageTransform`、`.propertyChange`。检查 [UndoRedo](../macshot/UI/Overlay/Editing/OverlayView+UndoRedo.swift) 的双向恢复。连续的分组增删使用 `groupID`，批量删除另存索引与先前选区。属性快照必须独立于仍在修改的实例。

## 图像处理与存储

- 滚动截图从 `App/ScrollCaptureFlowCoordinator.swift` 进入 `Capture/ScrollCaptureEngine.swift`。停稳、帧签名、对齐和条带分别查 `ScrollCaptureSettlement`、`ScrollCaptureFrameSignature`、`ScrollCaptureAlignment` 和 `ScrollCaptureStrip`。测试入口见[回归测试](testing.md)。
- `Services/` 中的 `VisionOCR`、`BarcodeDetector` 和 `AutoRedactor` 分别处理文字、条码和敏感信息。`Processors/` 中的 `BackgroundRemovalProcessor`、`BeautifyRenderer`、`BeautifyShaderEngine` 和 `ImageEffects` 处理抠图、美化和图像效果。
- 普通偏好使用 `UserDefaults`。新程序化键集中在 [DefaultsKey](../macshot/Store/DefaultsKey.swift)。改键前同时搜索旧字符串和 SwiftUI 的 `@AppStorage`，尤其是快捷键、选区、格式、历史、工具可见性和样式。工具偏好还会引用 `enabledTools` 和 `knownToolRawValues`。
- [AnnotationCodable](../macshot/Model/AnnotationCodable.swift) 处理标注序列化。`Store/` 下的 `ScreenshotHistory`、`HistoryEntry` 和 `HistoryPreview` 管理历史、条目和预览。自定义美化背景查 `BeautifyBackgroundStore`，保存目录的安全作用域书签查 `SaveDirectoryAccess`。
- [UploadProvider](../macshot/Upload/UploadProvider.swift) 分派 imgbb、Google Drive、S3 和 Cloudflare ImgBed。令牌与密钥沿用 `Store/KeychainStore.swift`，注意旧偏好的迁移读取。
