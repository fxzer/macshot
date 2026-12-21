import Cocoa

final class BeautifyPopoverView: NSView {
    private let contentWidth: CGFloat = 280
    private var currentY: CGFloat = 12

    weak var overlayView: OverlayView?

    override var isFlipped: Bool { true }
    var preferredSize: NSSize { frame.size }

    init(overlayView: OverlayView) {
        self.overlayView = overlayView
        super.init(frame: .zero)
        rebuild()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func rebuild() {
        subviews.forEach { $0.removeFromSuperview() }
        currentY = 12

        guard let overlayView else {
            frame.size = NSSize(width: contentWidth, height: 120)
            return
        }

        addTitleRow(L("Beautify"), isOn: overlayView.beautifyEnabled) { [weak self] isOn in
            guard let overlayView = self?.overlayView else { return }
            overlayView.beautifyEnabled = isOn
            UserDefaults.standard.set(isOn, forKey: "beautifyEnabled")
            if overlayView.isEditorMode {
                overlayView.updateEditorFrameForBeautify()
            } else {
                overlayView.refreshBeautifyRendering()
            }
            self?.rebuild()
        }

        if !overlayView.selectionIsWindowSnap {
            let segmented = makeOverlaySegmented(
                [L("Window"), L("Rounded")],
                selected: overlayView.beautifyMode == .window ? 0 : 1
            ) { [weak self] index in
                guard let overlayView = self?.overlayView else { return }
                overlayView.beautifyMode = index == 0 ? .window : .rounded
                UserDefaults.standard.set(overlayView.beautifyMode.rawValue, forKey: "beautifyMode")
                if overlayView.isEditorMode {
                    overlayView.updateEditorFrameForBeautify()
                } else {
                    overlayView.refreshBeautifyRendering()
                }
                self?.rebuild()
            }
            segmented.cell?.refusesFirstResponder = true
            segmented.frame = NSRect(x: 14, y: currentY, width: contentWidth - 28, height: 24)
            addSubview(segmented)
            currentY += 34
        }

        let hasCustomImage = BeautifyBackgroundStore.hasCustomBackground()
        let isWallpaper = overlayView.beautifyStyleIndex == BeautifyConfig.wallpaperStyleIndex
        let isCustomImage = overlayView.beautifyStyleIndex == BeautifyConfig.customImageStyleIndex
        let isImageBackground = isWallpaper || isCustomImage

        let bgLabels = hasCustomImage
            ? [L("Gradient"), L("Wallpaper"), L("Custom")]
            : [L("Gradient"), L("Wallpaper")]
        let selectedBgSegment = isWallpaper ? 1 : (isCustomImage && hasCustomImage ? 2 : 0)
        let bgSegmented = makeOverlaySegmented(bgLabels, selected: selectedBgSegment) { [weak self] index in
            guard let self, let overlayView = self.overlayView else { return }
            let targetIndex: Int
            if index == 1 {
                targetIndex = BeautifyConfig.wallpaperStyleIndex
            } else if index == 2 && hasCustomImage {
                targetIndex = BeautifyConfig.customImageStyleIndex
            } else {
                targetIndex = overlayView.lastBeautifyGradientIndex()
            }
            overlayView.applyBeautifyStyleSelection(targetIndex)
            self.rebuild()
        }
        bgSegmented.cell?.refusesFirstResponder = true
        let refreshButtonWidth: CGFloat = isWallpaper ? 28 : 0
        let bgSegmentedWidth = contentWidth - 28 - (isWallpaper ? refreshButtonWidth + 6 : 0)
        bgSegmented.frame = NSRect(x: 14, y: currentY, width: bgSegmentedWidth, height: 24)
        addSubview(bgSegmented)

        if isWallpaper {
            let refreshButton = NSButton(frame: NSRect(
                x: 14 + bgSegmentedWidth + 6,
                y: currentY,
                width: refreshButtonWidth,
                height: 24
            ))
            refreshButton.bezelStyle = .rounded
            refreshButton.isBordered = true
            refreshButton.image = NSImage(systemSymbolName: "arrow.clockwise", accessibilityDescription: L("Refresh Wallpaper"))
            refreshButton.imagePosition = .imageOnly
            refreshButton.toolTip = L("Refresh Wallpaper")
            refreshButton.cell?.refusesFirstResponder = true
            refreshButton.bindOverlayAction { [weak self] _ in
                self?.overlayView?.loadWallpaperBeautifyBackground(forceRefresh: true)
            }
            addSubview(refreshButton)
        }
        currentY += 34

        addSlider(L("Padding"), value: overlayView.beautifyPadding, range: 16...96) { [weak self] value in
            self?.overlayView?.beautifyPadding = value
            UserDefaults.standard.set(Double(value), forKey: "beautifyPadding")
            self?.overlayView?.refreshBeautifyRendering()
        }

        if !overlayView.selectionIsWindowSnap {
            addSlider(L("Radius"), value: overlayView.beautifyCornerRadius, range: 0...100) { [weak self] value in
                self?.overlayView?.beautifyCornerRadius = value
                UserDefaults.standard.set(Double(value), forKey: "beautifyCornerRadius")
                self?.overlayView?.refreshBeautifyRendering()
            }
        }

        addSlider(L("Shadow"), value: overlayView.beautifyShadowRadius, range: 0...100) { [weak self] value in
            self?.overlayView?.beautifyShadowRadius = value
            UserDefaults.standard.set(Double(value), forKey: "beautifyShadowRadius")
            self?.overlayView?.refreshBeautifyRendering()
        }

        if isImageBackground {
            addSlider(L("Blur"), value: overlayView.beautifyBackgroundBlur, range: 0...50) { [weak self] value in
                self?.overlayView?.beautifyBackgroundBlur = value
                UserDefaults.standard.set(Double(value), forKey: "beautifyBgBlur")
                self?.overlayView?.refreshBeautifyRendering()
            }
        } else {
            addSlider(L("Grain"), value: overlayView.beautifyGrain, range: 0...35) { [weak self] value in
                self?.overlayView?.beautifyGrain = value
                UserDefaults.standard.set(Double(value), forKey: "beautifyGrain")
                self?.overlayView?.refreshBeautifyRendering()
            }
        }

        let picker = BeautifyBackgroundPickerView(
            selectedIndex: overlayView.beautifyStyleIndex,
            columns: 8,
            horizontalPadding: 0,
            wallpaperImage: BeautifyWallpaperProvider.cachedThumbnail(for: overlayView.window?.screen, size: 28)
                ?? overlayView.wallpaperBeautifyBackground
        )
        picker.onSelect = { [weak self] index in
            let prevIndex = self?.overlayView?.beautifyStyleIndex ?? 0
            let prevCategory = min(prevIndex, 0)
            let nextCategory = min(index, 0)
            self?.overlayView?.applyBeautifyStyleSelection(index)
            // Rebuild when switching between gradient, wallpaper, and custom image modes.
            if prevCategory != nextCategory {
                self?.rebuild()
            }
        }
        picker.onCustomImage = { [weak self] in
            self?.overlayView?.pickCustomBeautifyBackground { [weak self] in
                self?.rebuild()
            }
        }
        picker.onRemoveCustomImage = { [weak self] in
            self?.overlayView?.removeCustomBeautifyBackgroundSelection()
            self?.rebuild()
        }
        picker.frame.origin = NSPoint(x: 14, y: currentY)
        addSubview(picker)
        currentY += picker.frame.height + 12

        frame.size = NSSize(width: contentWidth, height: currentY)
    }

    private func addTitleRow(_ title: String, isOn: Bool, onToggle: @escaping (Bool) -> Void) {
        let label = NSTextField(labelWithString: title)
        label.font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        label.textColor = ToolbarLayout.iconColor
        label.frame = NSRect(x: 14, y: currentY + 2, width: 200, height: 18)
        addSubview(label)

        let toggle = makeOverlayCheckbox("", isOn: isOn, onChange: onToggle)
        toggle.cell?.refusesFirstResponder = true
        toggle.frame = NSRect(x: contentWidth - 28, y: currentY + 2, width: 24, height: 18)
        addSubview(toggle)
        currentY += 28
    }

    private func addSlider(_ title: String, value: CGFloat, range: ClosedRange<CGFloat>, onChange: @escaping (CGFloat) -> Void) {
        let titleLabel = NSTextField(labelWithString: title)
        titleLabel.font = OverlayPopoverPalette.labelFont
        titleLabel.textColor = OverlayPopoverPalette.label
        titleLabel.frame = NSRect(x: 14, y: currentY + 2, width: 60, height: 16)
        addSubview(titleLabel)

        let slider = NSSlider(
            value: Double(value),
            minValue: Double(range.lowerBound),
            maxValue: Double(range.upperBound),
            target: nil,
            action: nil
        )
        slider.frame = NSRect(x: 78, y: currentY, width: 140, height: 20)
        slider.isContinuous = true
        slider.cell?.refusesFirstResponder = true
        addSubview(slider)

        let valueLabel = NSTextField(labelWithString: "\(Int(value))")
        valueLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        valueLabel.alignment = .right
        valueLabel.textColor = OverlayPopoverPalette.value
        valueLabel.frame = NSRect(x: 224, y: currentY + 2, width: 40, height: 16)
        addSubview(valueLabel)

        slider.bindOverlayAction {
            let value = CGFloat(($0 as? NSSlider)?.floatValue ?? Float(range.lowerBound))
            valueLabel.stringValue = "\(Int(value))"
            onChange(value)
        }
        currentY += 28
    }
}
