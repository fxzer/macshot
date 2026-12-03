//
//  OverlayView+ImageTransforms.swift
//  macshot
//
//  Editor image transforms and canvas expansion helpers.
//

import AppKit
import CoreImage

struct ImageTransformState {
    let image: NSImage
    let selection: NSRect
    let annotations: [Annotation]
    let geometry: [AnnotationGeometry]

    struct AnnotationGeometry {
        let annotation: Annotation
        let start: NSPoint
        let end: NSPoint
        let points: [NSPoint]?
        let anchors: [NSPoint]?
        let control: NSPoint?
        let loupeSource: NSPoint?
        let rotation: CGFloat

        init(_ annotation: Annotation) {
            self.annotation = annotation
            start = annotation.startPoint
            end = annotation.endPoint
            points = annotation.points
            anchors = annotation.anchorPoints
            control = annotation.controlPoint
            loupeSource = annotation.loupeSourcePoint
            rotation = annotation.rotation
        }

        func restore() {
            annotation.startPoint = start
            annotation.endPoint = end
            annotation.points = points
            annotation.anchorPoints = anchors
            annotation.controlPoint = control
            annotation.loupeSourcePoint = loupeSource
            annotation.rotation = rotation
        }
    }
}

extension OverlayView {

    // MARK: - Editor Image Transforms

    func setDisplayCGImage(_ cgImage: CGImage) {
        displayCGImage = cgImage
        if colorSamplingCGImage == nil {
            originalCGImage = cgImage
        }
        _loupeSourceCGImage = nil
        invalidateRegionSnapCache()
    }

    func setOriginalCGImage(_ cgImage: CGImage) {
        setDisplayCGImage(cgImage)
        originalCGImage = cgImage
    }

    func setColorSamplingCGImage(_ cgImage: CGImage) {
        colorSamplingCGImage = cgImage
        originalCGImage = cgImage
        _loupeSourceCGImage = cgImage
        invalidateRegionSnapCache()
    }

    func updateColorAccurateImage(_ cgImage: CGImage) {
        setColorSamplingCGImage(cgImage)
    }

    func replaceScreenshotImage(_ cgImage: CGImage, size: NSSize) {
        screenshotImage = NSImage(cgImage: cgImage, size: size)
        displayCGImage = cgImage
        colorSamplingCGImage = cgImage
        originalCGImage = cgImage
        _loupeSourceCGImage = cgImage
        cachedOpaqueRect = nil
        invalidateRegionSnapCache()
    }

    func flipImageHorizontally() { flipImage(horizontally: true) }

    func flipImageVertically() { flipImage(horizontally: false) }

    private func flipImage(horizontally: Bool) {
        guard let original = screenshotImage,
              let source = original.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }
        let width = source.width
        let height = source.height
        let bitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: ImageRasterizer.safeRGBOutputColorSpace(for: source.colorSpace), bitmapInfo: bitmapInfo
        ) else { return }
        context.translateBy(x: horizontally ? CGFloat(width) : 0, y: horizontally ? 0 : CGFloat(height))
        context.scaleBy(x: horizontally ? -1 : 1, y: horizontally ? 1 : -1)
        context.draw(source, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let flipped = context.makeImage() else { return }

        recordImageTransform(original)
        replaceScreenshotImage(flipped, size: original.size)

        let rect = selectionRect
        func mirror(_ point: NSPoint) -> NSPoint {
            horizontally
                ? NSPoint(x: rect.minX + (rect.maxX - point.x), y: point.y)
                : NSPoint(x: point.x, y: rect.minY + (rect.maxY - point.y))
        }
        for annotation in annotations {
            annotation.startPoint = mirror(annotation.startPoint)
            annotation.endPoint = mirror(annotation.endPoint)
            annotation.points = annotation.points?.map(mirror)
            annotation.anchorPoints = annotation.anchorPoints?.map(mirror)
            annotation.controlPoint = annotation.controlPoint.map(mirror)
            annotation.loupeSourcePoint = annotation.loupeSourcePoint.map(mirror)
            if annotation.rotation != 0 {
                annotation.rotation = -annotation.rotation
            }
        }

        invalidateSourceDependentAnnotations()
        ensureCensorAndLoupeAnnotationsBaked()
        invalidateAnnotationCaches()
        cachedCompositedImage = nil
        needsDisplay = true
    }

    func recordImageTransform(_ image: NSImage) {
        undoStack.append(.imageTransform(imageTransformState(image)))
        redoStack.removeAll()
    }

    private func imageTransformState(_ image: NSImage) -> ImageTransformState {
        ImageTransformState(
            image: image,
            selection: selectionRect,
            annotations: annotations,
            geometry: annotations.map { ImageTransformState.AnnotationGeometry($0) }
        )
    }

    func restoreImageTransform(_ state: ImageTransformState) -> UndoEntry? {
        guard let original = screenshotImage,
              let pixels = state.image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let inverse = imageTransformState(original)
        let sizeChanged = original.size != state.image.size
        let removed = annotations.filter { current in
            !state.annotations.contains(where: { $0 === current })
        }
        replaceScreenshotImage(pixels, size: state.image.size)
        selectionRect = state.selection
        if isInsideScrollView { frame.size = state.image.size }
        annotations = state.annotations
        state.geometry.forEach { $0.restore() }
        if !removed.isEmpty { clearHoverIfNeeded(removed) }
        invalidateSourceDependentAnnotations()
        syncEditorLayoutAfterImageSizeChange(
            pixelWidth: pixels.width,
            pixelHeight: pixels.height,
            resetMagnification: sizeChanged
        )
        return .imageTransform(inverse)
    }

    func invalidateSourceDependentAnnotations() {
        for annotation in annotations where annotation.tool == .pixelate || annotation.tool == .blur || annotation.tool == .loupe {
            annotation.sourceImage = nil
            annotation.bakedBlurNSImage = nil
        }
    }

    /// Add a captured image as a draggable stamp annotation, placed below the current canvas.
    /// The canvas auto-expands to fit. Used by "Add Capture" in the editor.
    func addCaptureImage(_ newImage: NSImage) {
        let imgW = newImage.size.width
        let imgH = newImage.size.height
        let placeY = -imgH
        let beforeState = screenshotImage.map { imageTransformState($0) }

        let ann = Annotation(
            tool: .stamp,
            startPoint: NSPoint(x: 0, y: placeY),
            endPoint: NSPoint(x: imgW, y: placeY + imgH),
            color: NSColor.white.withAlphaComponent(0),
            strokeWidth: 0)
        ann.stampImage = newImage

        annotations.append(ann)
        cachedCompositedImage = nil

        currentTool = .select
        selectedAnnotation = ann

        // 将新增贴图与画布扩展合并为单条原子撤销记录，避免撤销一次留下画布外孤儿贴图。
        if expandCanvasToFitAnnotations(recordUndo: false), let beforeState {
            undoStack.append(.imageTransform(beforeState))
        } else {
            undoStack.append(.added(ann))
        }
        redoStack.removeAll()
        requestToolbarRebuild(reason: "imageTransform")
        needsDisplay = true
    }

    /// Resizes the canvas to tightly fit the original image content plus all annotations.
    /// Grows or shrinks as needed. Shifts everything so origin stays at (0,0).
    /// Only runs the expensive pixel scan when add-capture stamps are present.
    @discardableResult
    func expandCanvasToFitAnnotations(recordUndo: Bool = true) -> Bool {
        guard isEditorMode, let original = screenshotImage,
            let oldCG = original.cgImage(forProposedRect: nil, context: nil, hints: nil)
        else { return false }

        let hasImageStamps = annotations.contains { $0.tool == .stamp && $0.stampImage != nil }
        guard hasImageStamps else { return false }

        let scale = CGFloat(oldCG.width) / original.size.width

        let opaqueRect: NSRect
        if let cached = cachedOpaqueRect {
            opaqueRect = cached
        } else {
            opaqueRect = opaqueContentRect(of: oldCG, scale: scale)
            cachedOpaqueRect = opaqueRect
        }

        var minX: CGFloat = opaqueRect.minX
        var minY: CGFloat = opaqueRect.minY
        var maxX: CGFloat = opaqueRect.maxX
        var maxY: CGFloat = opaqueRect.maxY

        for ann in annotations {
            let r = ann.boundingRect
            guard r.width > 0, r.height > 0 else { continue }
            minX = min(minX, r.minX)
            minY = min(minY, r.minY)
            maxX = max(maxX, r.maxX)
            maxY = max(maxY, r.maxY)
        }

        let targetRect = NSRect(
            x: minX, y: minY, width: maxX - minX, height: maxY - minY)

        if abs(minX) < 1 && abs(minY) < 1
            && abs(maxX - selectionRect.width) < 1
            && abs(maxY - selectionRect.height) < 1
        {
            return false
        }

        let newPtW = targetRect.width
        let newPtH = targetRect.height
        // Pixel-align the crop: opaque-rect scans and annotation bounding boxes are
        // fractional points, and a fractional device-space draw rect makes CoreGraphics
        // bilinear-resample the entire screenshot. Round everything to whole pixels.
        let newPxW = max(1, Int((newPtW * scale).rounded()))
        let newPxH = max(1, Int((newPtH * scale).rounded()))

        let cs = ImageRasterizer.safeRGBOutputColorSpace(for: oldCG.colorSpace)
        guard let ctx = CGContext(
            data: nil, width: newPxW, height: newPxH,
            bitsPerComponent: 8, bytesPerRow: 0, space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return false }

        let drawX = (-(targetRect.origin.x * scale)).rounded()
        let drawY = (-(targetRect.origin.y * scale)).rounded()
        ctx.draw(
            oldCG,
            in: CGRect(x: drawX, y: drawY, width: CGFloat(oldCG.width), height: CGFloat(oldCG.height)))

        guard let newCG = ctx.makeImage() else { return false }
        let shiftDx = drawX / scale
        let shiftDy = drawY / scale
        if recordUndo {
            recordImageTransform(original)
        }

        // Point size derived from pixel size keeps pixelScale(of:) exact so later
        // output renders stay pixel-aligned.
        let newPtSize = NSSize(width: CGFloat(newPxW) / scale, height: CGFloat(newPxH) / scale)
        replaceScreenshotImage(newCG, size: newPtSize)

        if shiftDx != 0 || shiftDy != 0 {
            for ann in annotations {
                ann.move(dx: shiftDx, dy: shiftDy)
            }
        }

        selectionRect = NSRect(origin: .zero, size: newPtSize)
        frame.size = newPtSize
        invalidateSourceDependentAnnotations()
        ensureCensorAndLoupeAnnotationsBaked()
        invalidateAnnotationCaches()
        cachedCompositedImage = nil
        syncEditorLayoutAfterImageSizeChange(pixelWidth: newPxW, pixelHeight: newPxH, resetMagnification: false)
        return true
    }

    /// Returns the bounding rect (in point coords) of non-transparent pixels in the image.
    /// Uses fast row/column scanning on the raw pixel data.
    private func opaqueContentRect(of cgImage: CGImage, scale: CGFloat) -> NSRect {
        let w = cgImage.width
        let h = cgImage.height
        let full = NSRect(x: 0, y: 0, width: CGFloat(w) / scale, height: CGFloat(h) / scale)
        guard w > 0, h > 0, cgImage.bitsPerComponent == 8, cgImage.bitsPerPixel == 32,
              let data = cgImage.dataProvider?.data, let ptr = CFDataGetBytePtr(data) else { return full }
        let bytesPerRow = cgImage.bytesPerRow
        let alphaInfo = cgImage.alphaInfo
        let logicalOffset: Int
        switch alphaInfo {
        case .premultipliedFirst, .first: logicalOffset = 0
        case .premultipliedLast, .last: logicalOffset = 3
        default: return full
        }
        let alphaOffset = cgImage.bitmapInfo.intersection(.byteOrderMask) == .byteOrder32Little
            ? 3 - logicalOffset : logicalOffset

        var minRow = h
        var maxRow = 0
        var minCol = w
        var maxCol = 0

        for row in 0..<h {
            let rowBase = row * bytesPerRow
            for col in 0..<w {
                let alpha = ptr[rowBase + col * 4 + alphaOffset]
                if alpha > 0 {
                    if row < minRow { minRow = row }
                    if row > maxRow { maxRow = row }
                    if col < minCol { minCol = col }
                    if col > maxCol { maxCol = col }
                }
            }
        }

        guard minRow <= maxRow else { return full }

        let ptMinX = CGFloat(minCol) / scale
        let ptMinY = CGFloat(h - 1 - maxRow) / scale
        let ptMaxX = CGFloat(maxCol + 1) / scale
        let ptMaxY = CGFloat(h - minRow) / scale
        return NSRect(
            x: ptMinX, y: ptMinY, width: ptMaxX - ptMinX, height: ptMaxY - ptMinY)
    }

    func invertImageColors() {
        guard let original = screenshotImage,
            let cgImage = original.cgImage(forProposedRect: nil, context: nil, hints: nil)
        else { return }

        let ciImage = CIImage(cgImage: cgImage)
        guard let filter = CIFilter(name: "CIColorInvert") else { return }
        filter.setValue(ciImage, forKey: kCIInputImageKey)
        guard let output = filter.outputImage else { return }

        guard let inverted = Self.sharedCIContext.createCGImage(
            output, from: output.extent, format: .RGBA8, colorSpace: cgImage.colorSpace) else {
            return
        }

        recordImageTransform(original)
        replaceScreenshotImage(inverted, size: original.size)
        invalidateSourceDependentAnnotations()
        ensureCensorAndLoupeAnnotationsBaked()
        invalidateAnnotationCaches()
        cachedCompositedImage = nil
        needsDisplay = true
    }
}
