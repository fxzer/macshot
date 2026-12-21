import Cocoa

private func tintedBeautifyPickerImage(_ image: NSImage, color: NSColor) -> NSImage {
    let copy = image.copy() as! NSImage
    copy.lockFocus()
    color.set()
    NSRect(origin: .zero, size: copy.size).fill(using: .sourceAtop)
    copy.unlockFocus()
    return copy
}

final class BeautifyBackgroundPickerView: NSView {
    private let selectedRingInset: CGFloat = 2
    private let columns: Int
    private let horizontalPadding: CGFloat
    private let verticalPadding: CGFloat
    private let swatchSize: CGFloat = 28
    private let gap: CGFloat = 4
    private let hasCustomImage: Bool
    private var swatchImages = Array<NSImage?>(repeating: nil, count: beautifyStyles.count)
    private var cachedThumbnail: NSImage?
    private var wallpaperThumbnail: NSImage?
    private let wallpaperIcon: NSImage?
    private let plusIcon: NSImage?

    var selectedIndex: Int
    var onSelect: ((Int) -> Void)?
    var onCustomImage: (() -> Void)?
    var onRemoveCustomImage: (() -> Void)?

    private var wallpaperSlotIndex: Int { beautifyStyles.count }
    private var customImageSlotIndex: Int { beautifyStyles.count + 1 }
    private var addImageSlotIndex: Int { beautifyStyles.count + 1 + (hasCustomImage ? 1 : 0) }
    private var totalSlots: Int { addImageSlotIndex + 1 }

    init(
        selectedIndex: Int,
        columns: Int,
        horizontalPadding: CGFloat,
        verticalPadding: CGFloat = 8,
        wallpaperImage: NSImage? = nil
    ) {
        self.selectedIndex = selectedIndex
        self.columns = columns
        self.horizontalPadding = horizontalPadding
        self.verticalPadding = verticalPadding
        self.hasCustomImage = BeautifyBackgroundStore.hasCustomBackground()
        if let icon = NSImage(systemSymbolName: "desktopcomputer", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .medium)) {
            self.wallpaperIcon = tintedBeautifyPickerImage(icon, color: ToolbarLayout.iconColor)
        } else {
            self.wallpaperIcon = nil
        }
        if let icon = NSImage(systemSymbolName: "photo.badge.plus", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 14, weight: .medium)) {
            self.plusIcon = tintedBeautifyPickerImage(icon, color: ToolbarLayout.iconColor)
        } else {
            self.plusIcon = nil
        }

        let total = beautifyStyles.count + 1 + (hasCustomImage ? 1 : 0) + 1
        let rows = Int(ceil(Double(total) / Double(columns)))
        let width = horizontalPadding * 2 + CGFloat(columns) * swatchSize + CGFloat(columns - 1) * gap
        let height = verticalPadding * 2 + CGFloat(rows) * swatchSize + CGFloat(max(0, rows - 1)) * gap
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: height))

        if let wallpaperImage {
            self.wallpaperThumbnail = makeSquareThumbnail(from: wallpaperImage)
        }
    }

    func setWallpaperThumbnail(_ image: NSImage?) {
        wallpaperThumbnail = image.map { makeSquareThumbnail(from: $0) }
        needsDisplay = true
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit {
        clearCachedImages()
    }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    var preferredSize: NSSize { frame.size }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else {
            clearCachedImages()
            return
        }
        DispatchQueue.main.async { [weak self] in
            self?.window?.makeFirstResponder(self)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        for index in 0..<beautifyStyles.count {
            drawStyle(at: index)
        }
        drawWallpaperSwatch(at: wallpaperSlotIndex, selected: selectedIndex == BeautifyConfig.wallpaperStyleIndex)
        if hasCustomImage, let thumbnail = customBackgroundThumbnail() {
            drawImageSwatch(thumbnail, at: customImageSlotIndex, selected: selectedIndex == BeautifyConfig.customImageStyleIndex)
        }
        drawAddImageSwatch(at: addImageSlotIndex)
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let point = convert(event.locationInWindow, from: nil)
        for slot in 0..<totalSlots where rect(for: slot).contains(point) {
            if slot == wallpaperSlotIndex {
                selectedIndex = BeautifyConfig.wallpaperStyleIndex
                onSelect?(BeautifyConfig.wallpaperStyleIndex)
            } else if hasCustomImage && slot == customImageSlotIndex {
                selectedIndex = BeautifyConfig.customImageStyleIndex
                onSelect?(BeautifyConfig.customImageStyleIndex)
            } else if slot == addImageSlotIndex {
                onCustomImage?()
            } else {
                guard slot < beautifyStyles.count else { return }
                selectedIndex = slot
                onSelect?(slot)
            }
            needsDisplay = true
            return
        }
    }

    override func keyDown(with event: NSEvent) {
        if handlePickerKey(event) {
            return
        }
        super.keyDown(with: event)
    }

    /// Returns true when the event was consumed (arrow navigation or delete custom image).
    @discardableResult
    func handlePickerKey(_ event: NSEvent) -> Bool {
        let isDelete = event.keyCode == 51 || event.keyCode == 117
        if isDelete, selectedIndex == BeautifyConfig.customImageStyleIndex, hasCustomImage {
            onRemoveCustomImage?()
            return true
        }
        return moveSelection(for: event.keyCode)
    }

    private func rect(for index: Int) -> NSRect {
        let col = index % columns
        let row = index / columns
        return NSRect(
            x: horizontalPadding + CGFloat(col) * (swatchSize + gap),
            y: verticalPadding + CGFloat(row) * (swatchSize + gap),
            width: swatchSize,
            height: swatchSize
        )
    }

    private func drawStyle(at index: Int) {
        let style = beautifyStyles[index]
        let rect = rect(for: index)
        let path = NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6)
        if swatchImages[index] == nil {
            let scale = window?.backingScaleFactor ?? 2.0
            swatchImages[index] = BeautifyRenderer.renderStyleSwatch(at: index, size: swatchSize, scale: scale)
        }
        if let swatch = swatchImages[index] {
            drawImage(swatch, in: rect, clippedBy: path)
        } else if let grad = NSGradient(colors: style.stops.map(\.0), atLocations: style.stops.map(\.1), colorSpace: .displayP3) {
            grad.draw(in: path, angle: style.angle - 90)
        }
        if index == selectedIndex {
            drawSelectionRing(around: rect)
        }
    }

    private func drawWallpaperSwatch(at index: Int, selected: Bool) {
        let rect = rect(for: index)
        let path = NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6)
        if let wallpaperThumbnail {
            drawImage(wallpaperThumbnail, in: rect, clippedBy: path)
        } else {
            ToolbarLayout.iconColor.withAlphaComponent(0.15).setFill()
            path.fill()
            if let wallpaperIcon {
                let iconRect = NSRect(
                    x: rect.midX - wallpaperIcon.size.width / 2,
                    y: rect.midY - wallpaperIcon.size.height / 2,
                    width: wallpaperIcon.size.width,
                    height: wallpaperIcon.size.height
                )
                wallpaperIcon.draw(in: iconRect, from: .zero, operation: .sourceOver, fraction: 0.78)
            }
        }
        if selected {
            drawSelectionRing(around: rect)
        }
    }

    private func drawImageSwatch(_ image: NSImage?, at index: Int, selected: Bool) {
        let rect = rect(for: index)
        drawImage(image, in: rect, clippedBy: NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6))
        if selected {
            drawSelectionRing(around: rect)
        }
    }

    private func drawAddImageSwatch(at index: Int) {
        let rect = rect(for: index)
        let path = NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6)
        ToolbarLayout.iconColor.withAlphaComponent(0.15).setFill()
        path.fill()
        guard let plusIcon else { return }
        let iconRect = NSRect(
            x: rect.midX - plusIcon.size.width / 2,
            y: rect.midY - plusIcon.size.height / 2,
            width: plusIcon.size.width,
            height: plusIcon.size.height
        )
        plusIcon.draw(in: iconRect, from: .zero, operation: .sourceOver, fraction: 0.7)
    }

    private func drawImage(_ image: NSImage?, in rect: NSRect, clippedBy path: NSBezierPath) {
        guard let image else { return }
        NSGraphicsContext.saveGraphicsState()
        path.addClip()
        image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1)
        NSGraphicsContext.restoreGraphicsState()
    }

    private func drawSelectionRing(around rect: NSRect) {
        ToolbarLayout.accentColor.setStroke()
        let ring = NSBezierPath(
            roundedRect: rect.insetBy(dx: -selectedRingInset, dy: -selectedRingInset),
            xRadius: 7,
            yRadius: 7
        )
        ring.lineWidth = 2
        ring.stroke()
    }

    @discardableResult
    private func moveSelection(for keyCode: UInt16) -> Bool {
        let selectable = beautifyStyles.count + 1 + (hasCustomImage ? 1 : 0)
        guard selectable > 0 else { return false }

        let currentSlot: Int
        if selectedIndex == BeautifyConfig.wallpaperStyleIndex {
            currentSlot = wallpaperSlotIndex
        } else if selectedIndex == BeautifyConfig.customImageStyleIndex && hasCustomImage {
            currentSlot = customImageSlotIndex
        } else {
            currentSlot = max(0, min(selectedIndex, beautifyStyles.count - 1))
        }

        let targetSlot: Int?
        switch keyCode {
        case 123:
            targetSlot = currentSlot > 0 ? currentSlot - 1 : nil
        case 124:
            targetSlot = currentSlot < selectable - 1 ? currentSlot + 1 : nil
        case 125:
            targetSlot = verticalMove(from: currentSlot, offset: 1, count: selectable)
        case 126:
            targetSlot = verticalMove(from: currentSlot, offset: -1, count: selectable)
        default:
            targetSlot = nil
        }

        guard let targetSlot else { return false }
        if targetSlot == wallpaperSlotIndex {
            selectedIndex = BeautifyConfig.wallpaperStyleIndex
        } else if hasCustomImage && targetSlot == customImageSlotIndex {
            selectedIndex = BeautifyConfig.customImageStyleIndex
        } else {
            selectedIndex = targetSlot
        }
        onSelect?(selectedIndex)
        needsDisplay = true
        return true
    }

    private func verticalMove(from currentSlot: Int, offset: Int, count: Int) -> Int? {
        let targetRow = currentSlot / columns + offset
        let totalRows = Int(ceil(Double(count) / Double(columns)))
        guard targetRow >= 0, targetRow < totalRows else { return nil }
        let rowStart = targetRow * columns
        let rowCount = min(columns, count - rowStart)
        return rowStart + min(currentSlot % columns, rowCount - 1)
    }

    private func makeSquareThumbnail(from image: NSImage) -> NSImage {
        let thumbnail = NSImage(size: NSSize(width: swatchSize, height: swatchSize))
        thumbnail.lockFocus()
        let srcW = image.size.width
        let srcH = image.size.height
        if srcW > 0, srcH > 0 {
            let fillScale = max(swatchSize / srcW, swatchSize / srcH)
            let drawW = srcW * fillScale
            let drawH = srcH * fillScale
            let drawRect = NSRect(
                x: (swatchSize - drawW) / 2,
                y: (swatchSize - drawH) / 2,
                width: drawW,
                height: drawH
            )
            image.draw(in: drawRect, from: NSRect(origin: .zero, size: image.size), operation: .copy, fraction: 1)
        }
        thumbnail.unlockFocus()
        return thumbnail
    }

    private func customBackgroundThumbnail() -> NSImage? {
        if let cachedThumbnail { return cachedThumbnail }
        guard
            let image = BeautifyBackgroundStore.loadImage()
        else { return nil }

        let thumbnail = makeSquareThumbnail(from: image)
        cachedThumbnail = thumbnail
        return thumbnail
    }

    private func clearCachedImages() {
        swatchImages = Array(repeating: nil, count: swatchImages.count)
        cachedThumbnail = nil
        wallpaperThumbnail = nil
    }
}
