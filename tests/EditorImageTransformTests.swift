import AppKit
import CoreImage

enum AnnotationTool { case stamp, number, loupe, blur, pixelate, measure, select, rectangle, filledRectangle }

final class Annotation {
    let tool: AnnotationTool
    var startPoint: NSPoint
    var endPoint: NSPoint
    var points: [NSPoint]?
    var anchorPoints: [NSPoint]?
    var controlPoint: NSPoint?
    var loupeSourcePoint: NSPoint?
    var stampImage: NSImage?
    var bakedBlurNSImage: NSImage?
    var sourceImage: NSImage?
    var sourceImageBounds: NSRect = .zero
    var groupID: UUID?
    var rotation: CGFloat = 0

    init(tool: AnnotationTool, startPoint: NSPoint, endPoint: NSPoint, color: NSColor, strokeWidth: CGFloat) {
        self.tool = tool
        self.startPoint = startPoint
        self.endPoint = endPoint
    }

    var boundingRect: NSRect {
        NSRect(x: startPoint.x, y: startPoint.y, width: abs(endPoint.x - startPoint.x), height: abs(endPoint.y - startPoint.y))
    }

    func move(dx: CGFloat, dy: CGFloat) {
        startPoint.x += dx
        startPoint.y += dy
        endPoint.x += dx
        endPoint.y += dy
    }

    func propertyChangeSnapshot() -> Annotation { self }
    func copyProperties(from _: Annotation) {}
    func bakeLoupe() {}
    func bakePixelate() {}
}

final class OverlayView: NSView {
    enum State { case idle, selected }
    static let sharedCIContext = CIContext()
    var screenshotImage: NSImage?
    var displayCGImage: CGImage?
    var originalCGImage: CGImage?
    var colorSamplingCGImage: CGImage?
    var _loupeSourceCGImage: CGImage?
    var cachedCompositedImage: NSImage?
    var cachedOpaqueRect: NSRect?
    var annotations: [Annotation] = []
    var undoStack: [UndoEntry] = []
    var redoStack: [UndoEntry] = []
    var selectedAnnotation: Annotation?
    var selectedAnnotations: [Annotation] = []
    var hoveredAnnotation: Annotation?
    var hoveredAnnotationClearTimer: Timer?
    var currentTool: AnnotationTool = .select
    var isEditorMode = true
    var isInsideScrollView = true
    var numberCounter = 0
    var state: State = .selected
    var hasPendingAutoAction = false
    var showToolbars = true
    var selectionRect: NSRect = .zero
    var captureDrawRect: NSRect { selectionRect }
    var lastSyncedPixelSize: CGSize?
    var syncResetMagnificationHistory: [Bool] = []

    func invalidateRegionSnapCache() {}
    func invalidateAnnotationCaches() {}
    func ensureCensorAndLoupeAnnotationsBaked() {}
    func requestToolbarRebuild(reason: String) {}
    func syncToolOptionsForCurrentSelection() {}
    func resetZoom() {}
    func syncEditorLayoutAfterImageSizeChange(pixelWidth: Int, pixelHeight: Int, resetMagnification: Bool) {
        lastSyncedPixelSize = CGSize(width: pixelWidth, height: pixelHeight)
        syncResetMagnificationHistory.append(resetMagnification)
    }
}

@main
struct TransformTests {
    static func main() {
        let view = OverlayView(frame: NSRect(x: 0, y: 0, width: 50, height: 40))
        let original = makeImage(width: 50, height: 40)
        view.replaceScreenshotImage(original, size: view.frame.size)
        view.selectionRect = view.bounds
        let mark = Annotation(tool: .loupe, startPoint: NSPoint(x: 2, y: 5), endPoint: NSPoint(x: 8, y: 11), color: .black, strokeWidth: 1)
        mark.controlPoint = NSPoint(x: 3, y: 6)
        mark.anchorPoints = [mark.startPoint, mark.endPoint]
        mark.points = [mark.startPoint, mark.endPoint]
        mark.loupeSourcePoint = NSPoint(x: 6, y: 10)
        mark.rotation = 0.35
        view.annotations = [mark]

        view.flipImageHorizontally()
        precondition(mark.startPoint.x == 48 && mark.controlPoint?.x == 47 && mark.loupeSourcePoint?.x == 44)
        precondition(mark.anchorPoints?.first?.x == 48 && mark.points?.last?.x == 42)
        precondition(abs(mark.rotation - (-0.35)) < 1e-6, "水平翻转应同步镜像旋转角度")
        view.undo()
        precondition(view.originalCGImage === original && mark.startPoint.x == 2 && mark.controlPoint?.x == 3)
        precondition(mark.anchorPoints?.last?.x == 8 && mark.points?.first?.x == 2 && mark.loupeSourcePoint?.x == 6)
        precondition(abs(mark.rotation - 0.35) < 1e-6, "翻转撤销应恢复原始旋转角度")
        precondition(view.syncResetMagnificationHistory.last == false, "等尺寸翻转撤销不应重置缩放")
        view.redo()
        precondition(mark.startPoint.x == 48 && view.originalCGImage !== original)
        precondition(abs(mark.rotation - (-0.35)) < 1e-6, "翻转重做应再次镜像旋转角度")
        view.undo()

        let undoBeforeAdd = view.undoStack.count
        view.addCaptureImage(NSImage(cgImage: makeImage(width: 20, height: 10), size: NSSize(width: 20, height: 10)))
        precondition(view.undoStack.count == undoBeforeAdd + 1, "追加截图与画布扩展必须合并为单条原子撤销记录")
        let stamp = view.annotations.last!
        precondition(view.annotations.count == 2 && view.selectionRect.height == 50 && stamp.startPoint.y == 0 && mark.startPoint.y == 15)
        precondition(view.lastSyncedPixelSize == CGSize(width: 50, height: 50))
        view.undo()
        precondition(view.annotations.count == 1 && !view.annotations.contains(where: { $0 === stamp }),
                     "单次撤销追加截图必须同时移除贴图，不能留下画布外孤儿贴图")
        precondition(view.selectionRect.height == 40 && mark.startPoint.y == 5)
        precondition(view.lastSyncedPixelSize == CGSize(width: 50, height: 40))
        precondition(view.syncResetMagnificationHistory.last == true, "尺寸变更撤销应同步布局并刷新顶栏尺寸")
        view.redo()
        precondition(view.annotations.count == 2 && view.annotations.contains(where: { $0 === stamp }))
        precondition(view.selectionRect.height == 50 && stamp.startPoint.y == 0 && mark.startPoint.y == 15)
        precondition(view.lastSyncedPixelSize == CGSize(width: 50, height: 50))
        print("图像撤销重做：底图、画布、旋转角、原子追加贴图与尺寸同步全部一致")
    }

    static func makeImage(width: Int, height: Int) -> CGImage {
        let bitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        let image = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: bitmapInfo
        )!
        image.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        image.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return image.makeImage()!
    }
}
