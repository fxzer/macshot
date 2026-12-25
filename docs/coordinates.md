# 画布、屏幕与像素

## 从鼠标到标注

1. 将窗口事件转到当前视图。跨屏拖动先用屏幕全局坐标衔接不同窗口，再转回目标视图。不要把全局坐标直接写入标注。
2. 在[鼠标入口](../macshot/UI/Overlay/Input/OverlayView+MouseEvents.swift)调用 `viewToCanvas()`。传给 [startAnnotation(at:)](../macshot/UI/Overlay/Editing/OverlayView+AnnotationInteraction.swift) 的点已在画布中。后续创建、命中、拖动共用这个坐标系。
3. 放置文本框等子视图时用 `canvasToView()` 转回视图坐标。若子视图在别的容器内，再通过 AppKit 转到目标容器。

[缩放转换](../macshot/UI/Overlay/Modes/OverlayView+Zooming.swift)区分两种场景。截图浮层自行处理缩放和平移。独立编辑器由 `NSScrollView` 处理缩放、滚动和居中，不能再乘一次缩放系数。[EditorView](../macshot/UI/Editor/EditorView.swift) 开启美化后，输入点要减去 `beautifyEditorOffset`，绘制和反向转换要加回来。这些操作已包含在现有转换方法中。

从选区转到编辑器时，按截图区域原点同步平移标注。编辑器使用 `isEditorMode` 和既有覆盖点。在 [DetachedEditorWindowController](../macshot/UI/Editor/DetachedEditorWindowController.swift) 中先设置 `chromeParentView`，再调用 `applySelection`，让工具栏留在滚动文档之外。

## 从画布到图像

| 场景 | 约束 |
| --- | --- |
| 底图范围 | 统一取 `captureDrawRect`。浮层对应 `bounds`，编辑器对应 `selectionRect`。美化边距不属于原图。 |
| 合成与输出 | [输出渲染](../macshot/UI/Overlay/Rendering/OverlayView+OutputRendering.swift)按绘图区域的点尺寸乘原图像素倍率分配位图。不要用当前显示器倍率替代原图倍率。 |
| 马赛克、模糊、放大镜 | `sourceImageBounds` 与 `captureDrawRect` 一致。变换、撤销和重做后也需一致。 |
| OCR、条码、自动遮盖 | 按原图绘制范围裁剪，核对点、像素和 Vision 的归一化坐标。 |
| 滚动截图 | 从 AppKit 左下原点转到目标显示器的左上原点时，先消除屏幕原点偏移，再按矩形上边缘换算 Y。仅在 API 要求像素时乘倍率。 |

## 光标与验收

通过 `mouseMoved` 和 [updateCursorForPoint](../macshot/UI/Overlay/Input/OverlayView+Cursor.swift) 管理工具光标。只让鼠标所在窗口更新，避免跨屏闪烁。

在浮层和编辑器对同一处细节做标记，缩放、平移、开关美化后检查命中位置、文本框和导出像素。涉及跨屏时增加不同倍率和非零屏幕原点。自动化用例见[回归测试](testing.md)。
