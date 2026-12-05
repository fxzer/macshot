import AppKit

struct EditorCropSelection {
    struct Drag {
        let handle: OverlayView.ResizeHandle
        let point: NSPoint
        let rect: NSRect
    }

    var rect: NSRect
    let previousTool: AnnotationTool
    var drag: Drag?

    func handle(at point: NSPoint, tolerance: CGFloat) -> OverlayView.ResizeHandle {
        guard rect.insetBy(dx: -tolerance, dy: -tolerance).contains(point) else { return .none }
        let dxLeft = abs(point.x - rect.minX)
        let dxRight = abs(point.x - rect.maxX)
        let dyTop = abs(point.y - rect.maxY)
        let dyBottom = abs(point.y - rect.minY)
        let left = dxLeft <= tolerance && dxLeft <= dxRight
        let right = dxRight <= tolerance && dxRight < dxLeft
        let top = dyTop <= tolerance && dyTop <= dyBottom
        let bottom = dyBottom <= tolerance && dyBottom < dyTop
        switch (left, right, top, bottom) {
        case (true, _, true, _): return .topLeft
        case (_, true, true, _): return .topRight
        case (true, _, _, true): return .bottomLeft
        case (_, true, _, true): return .bottomRight
        case (_, _, true, _): return .top
        case (_, _, _, true): return .bottom
        case (true, _, _, _): return .left
        case (_, true, _, _): return .right
        default: return .none
        }
    }
}

extension EditorView {
    private var cropMagnification: CGFloat { enclosingScrollView?.magnification ?? 1 }

    var hasPendingCrop: Bool {
        guard let cropSelection else { return false }
        return cropSelection.rect != selectionRect
    }

    func cropToolDidChange(from previousTool: AnnotationTool) {
        if currentTool == .crop {
            guard !selectionRect.isEmpty else { return }
            commitTextFieldIfNeeded()
            selectedAnnotations = []
            cropSelection = EditorCropSelection(rect: selectionRect, previousTool: previousTool)
            window?.makeFirstResponder(self)

            // 长图在放大查看时，进入裁剪先缩到能看见边框的比例。
            if let scrollView = enclosingScrollView {
                let insets = scrollView.contentInsets
                let visibleW = scrollView.frame.width - insets.left - insets.right - 16
                let visibleH = scrollView.frame.height - insets.top - insets.bottom - 16
                let fit = min(visibleW / frame.width, visibleH / frame.height)
                if fit > 0, fit < scrollView.magnification {
                    let scale = max(scrollView.minMagnification, fit)
                    scrollView.magnification = scale
                    findTopBar()?.updateZoom(scale)
                }
            }
        } else {
            cropSelection = nil
        }
        findTopBar()?.setCropControlsVisible(cropSelection != nil)
        needsDisplay = true
    }

    @discardableResult
    func finishCrop(apply: Bool) -> Bool {
        guard let crop = cropSelection else { return true }
        if apply, crop.rect != selectionRect, !commitCrop(viewRect: crop.rect) {
            showOverlayError(L("Export failed"))
            return false
        }
        currentTool = crop.previousTool
        rebuildToolbarLayout()
        needsDisplay = true
        return true
    }

    func captureSelectionForOutput() -> NSImage? {
        guard canExportWhileRedacting(), finishCrop(apply: true) else { return nil }
        return captureSelectedRegion()
    }

    func cropCursor(at point: NSPoint) -> NSCursor? {
        guard let crop = cropSelection else { return nil }
        let handle = crop.handle(at: point, tolerance: 7 / cropMagnification)
        if handle != .none { return cursorForHandle(handle) }
        if crop.rect != selectionRect && crop.rect.contains(point) { return .openHand }
        return selectionRect.contains(point) ? .crosshair : .arrow
    }

    // 图片边缘可能落在 NSScrollView 的内边距中，窗口先分发裁剪事件。
    func routeCropEvent(_ event: NSEvent) -> Bool {
        guard let crop = cropSelection, !isSharingActive else { return false }
        let windowPoint = event.locationInWindow
        let point = viewToCanvas(convert(windowPoint, from: nil))
        switch event.type {
        case .leftMouseDown, .mouseMoved:
            guard let scrollView = enclosingScrollView,
                  scrollView.convert(scrollView.bounds, to: nil).contains(windowPoint) else { return false }
            for chrome in [bottomStripView as NSView?, rightStripView as NSView?, toolOptionsRowView as NSView?] {
                if let chrome, !chrome.isHidden, chrome.convert(chrome.bounds, to: nil).contains(windowPoint) {
                    return false
                }
            }
            if event.type == .mouseMoved {
                cropCursor(at: point)?.set()
            } else {
                beginCropDrag(at: point, clickCount: event.clickCount)
            }
            return true
        case .leftMouseDragged:
            guard crop.drag != nil else { return false }
            updateCropDrag(to: point)
            return true
        case .leftMouseUp:
            guard crop.drag != nil else { return false }
            updateCropDrag(to: point)
            endCropDrag(at: point)
            return true
        default:
            return false
        }
    }

    private func beginCropDrag(at point: NSPoint, clickCount: Int) {
        guard var crop = cropSelection else { return }
        if clickCount == 2, crop.rect.contains(point), crop.rect != selectionRect {
            finishCrop(apply: true)
            return
        }
        var handle = crop.handle(at: point, tolerance: 7 / cropMagnification)
        if handle == .none {
            guard selectionRect.contains(point) else { return }
            if crop.rect != selectionRect, crop.rect.contains(point) {
                handle = .move
                NSCursor.closedHand.set()
            }
        }
        crop.drag = EditorCropSelection.Drag(handle: handle, point: point, rect: crop.rect)
        cropSelection = crop
    }

    private func updateCropDrag(to point: NSPoint) {
        guard var crop = cropSelection, let drag = crop.drag else { return }
        let delta = NSPoint(x: point.x - drag.point.x, y: point.y - drag.point.y)
        let image = selectionRect
        let minimum = min(2, image.width, image.height)
        switch drag.handle {
        case .move:
            crop.rect.origin = NSPoint(
                x: min(image.maxX - drag.rect.width, max(image.minX, drag.rect.minX + delta.x)),
                y: min(image.maxY - drag.rect.height, max(image.minY, drag.rect.minY + delta.y))
            )
        case .none:
            guard hypot(delta.x, delta.y) * cropMagnification > 3 else {
                crop.rect = drag.rect
                break
            }
            let x = min(image.maxX, max(image.minX, point.x))
            let y = min(image.maxY, max(image.minY, point.y))
            let rect = NSRect(x: min(x, drag.point.x), y: min(y, drag.point.y),
                              width: abs(x - drag.point.x), height: abs(y - drag.point.y))
            if rect.width >= minimum, rect.height >= minimum { crop.rect = rect }
        default:
            let rect = drag.rect
            let adjustsLeft = [.left, .topLeft, .bottomLeft].contains(drag.handle)
            let adjustsRight = [.right, .topRight, .bottomRight].contains(drag.handle)
            let adjustsTop = [.top, .topLeft, .topRight].contains(drag.handle)
            let adjustsBottom = [.bottom, .bottomLeft, .bottomRight].contains(drag.handle)
            let x = (adjustsLeft ? rect.minX : rect.maxX) + delta.x
            let y = (adjustsBottom ? rect.minY : rect.maxY) + delta.y
            let minX = adjustsLeft ? min(rect.maxX - minimum, max(image.minX, x)) : rect.minX
            let maxX = adjustsRight ? max(rect.minX + minimum, min(image.maxX, x)) : rect.maxX
            let minY = adjustsBottom ? min(rect.maxY - minimum, max(image.minY, y)) : rect.minY
            let maxY = adjustsTop ? max(rect.minY + minimum, min(image.maxY, y)) : rect.maxY
            crop.rect = NSRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
        }
        cropSelection = crop
        needsDisplay = true
    }

    private func endCropDrag(at point: NSPoint) {
        cropSelection?.drag = nil
        cropCursor(at: point)?.set()
    }

    func drawCropSelection() {
        guard let crop = cropSelection else { return }
        let rect = crop.rect
        let unit = 1 / cropMagnification
        let mask = NSBezierPath(rect: selectionRect)
        mask.appendRect(rect)
        mask.windingRule = .evenOdd
        NSColor.black.withAlphaComponent(0.45).setFill()
        mask.fill()

        let border = NSBezierPath(rect: rect)
        NSColor.black.withAlphaComponent(0.75).setStroke()
        border.lineWidth = 3 * unit
        border.stroke()
        NSColor.white.setStroke()
        border.lineWidth = unit
        border.stroke()

        for x in [rect.minX, rect.midX, rect.maxX] {
            for y in [rect.minY, rect.midY, rect.maxY] where x != rect.midX || y != rect.midY {
                let width = (x == rect.midX ? 22 : 7) * unit
                let height = (y == rect.midY ? 22 : 7) * unit
                let gripX = max(selectionRect.minX, min(selectionRect.maxX - width, x - width / 2))
                let gripY = max(selectionRect.minY, min(selectionRect.maxY - height, y - height / 2))
                let handle = NSBezierPath(roundedRect: NSRect(x: gripX, y: gripY, width: width, height: height),
                                          xRadius: 2 * unit, yRadius: 2 * unit)
                NSColor.white.setFill()
                handle.fill()
                NSColor.black.withAlphaComponent(0.75).setStroke()
                handle.lineWidth = unit
                handle.stroke()
            }
        }
    }
}
