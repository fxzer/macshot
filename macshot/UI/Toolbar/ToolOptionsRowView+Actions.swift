//
//  ToolOptionsRowView+Actions.swift
//  macshot
//
//  Action handlers for tool options controls.
//

import Cocoa

extension ToolOptionsRowView {
    private func applyNumberStartValue(_ rawValue: Int) {
        guard let ov = overlayView else { return }
        let clampedValue = NumberToolConfiguration.clampedStartValue(rawValue)
        ov.numberStartAt = clampedValue
        UserDefaults.standard.set(clampedValue, forKey: "numberStartAt")

        if let field = viewWithTag(ToolOptionTag.numberStartValueField.rawValue) as? NSTextField,
           field.integerValue != clampedValue
        {
            field.integerValue = clampedValue
        }

        if let stepper = viewWithTag(ToolOptionTag.numberStartStepper.rawValue) as? NSStepper,
           stepper.integerValue != clampedValue
        {
            stepper.integerValue = clampedValue
        }

        ov.needsDisplay = true
    }

    // Dead code removed
    @objc func drawColorClicked(_ sender: NSButton) {
        guard let ov = overlayView else { return }
        ov.showColorPickerPopover(target: .drawColor, anchorView: sender)
    }

    @objc func strokeSliderChanged(_ sender: NSSlider) {
        guard let ov = overlayView else { return }
        let val = CGFloat(sender.floatValue)
        let tool = editingAnnotation?.tool ?? currentTool
        if let ann = editingAnnotation {
            ensureSnapshot()
            if ann.tool == .loupe {
                let center = NSPoint(x: ann.boundingRect.midX, y: ann.boundingRect.midY)
                ann.startPoint = NSPoint(x: center.x - val / 2, y: center.y - val / 2)
                ann.endPoint = NSPoint(x: center.x + val / 2, y: center.y + val / 2)
                ann.bakeLoupe()
            } else {
                ann.strokeWidth = val
            }
            ov.invalidateCommittedAnnotationRendering()
        }
        if let tool { ov.setActiveStrokeWidth(val, for: tool) }
        if let label = viewWithTag(ToolOptionTag.strokeValueLabel.rawValue) as? NSTextField {
            label.stringValue = tool == .loupe ? "\(Int(val))" : "\(Int(val))px"
        }
        ov.needsDisplay = true
    }

    @objc func loupeZoomSliderChanged(_ sender: NSSlider) {
        guard let ov = overlayView else { return }
        let val = CGFloat(sender.floatValue)
        let rounded = (round(val * 10) / 10)
        if let ann = editingAnnotation, ann.tool == .loupe {
            ensureSnapshot()
            ann.loupeMagnification = rounded
            ann.bakeLoupe()
            ov.invalidateCommittedAnnotationRendering()
        }
        if let label = viewWithTag(ToolOptionTag.loupeZoomValueLabel.rawValue) as? NSTextField {
            label.stringValue = String(format: "%.1f×", rounded).replacingOccurrences(of: ".0×", with: "×")
        }
        ov.needsDisplay = true
    }

    @objc func lineStyleChanged(_ sender: NSSegmentedControl) {
        guard let ov = overlayView else { return }
        guard let style = LineStyle(rawValue: sender.selectedSegment) else { return }
        let tool = editingAnnotation?.tool ?? currentTool ?? .line
        if let ann = editingAnnotation {
            ensureSnapshot()
            ann.lineStyle = style
            ov.invalidateCommittedAnnotationRendering()
        }
        ov.setLineStyle(style, for: tool)
        ov.needsDisplay = true
    }

    @objc func arrowStyleChanged(_ sender: NSSegmentedControl) {
        guard let ov = overlayView else { return }
        guard let style = ArrowStyle(rawValue: sender.selectedSegment) else { return }
        let tool = editingAnnotation?.tool ?? currentTool ?? .arrow
        if let ann = editingAnnotation {
            ensureSnapshot()
            ann.arrowStyle = style
            if style == .thick {
                ann.lineStyle = .solid
            }
            ov.invalidateCommittedAnnotationRendering()
        }
        ov.setArrowStyle(style, for: tool)
        if style == .thick {
            ov.setLineStyle(.solid, for: tool)
        }
        if let ann = editingAnnotation {
            rebuild(forAnnotation: ann)
        } else {
            rebuild(for: tool)
        }
        ov.needsDisplay = true
    }

    @objc func shapeFillChanged(_ sender: NSSegmentedControl) {
        guard let ov = overlayView else { return }
        guard let style = RectFillStyle(rawValue: sender.selectedSegment) else { return }
        let tool = editingAnnotation?.tool ?? currentTool ?? .rectangle
        if let ann = editingAnnotation {
            ensureSnapshot()
            ann.rectFillStyle = style
            ov.invalidateCommittedAnnotationRendering()
        }
        ov.setRectFillStyle(style, for: tool)
        ov.needsDisplay = true
    }

    @objc func cornerRadiusChanged(_ sender: NSSlider) {
        guard let ov = overlayView else { return }
        let val = CGFloat(sender.floatValue)
        let tool = editingAnnotation?.tool ?? currentTool ?? .rectangle
        if let ann = editingAnnotation {
            ensureSnapshot()
            ann.rectCornerRadius = val
            ov.invalidateCommittedAnnotationRendering()
        }
        ov.setRectCornerRadius(val, for: tool)
        if let label = viewWithTag(ToolOptionTag.cornerRadiusLabel.rawValue) as? NSTextField {
            label.stringValue = "\(Int(val))px"
        }
        ov.needsDisplay = true
    }

    @objc func censorModeChanged(_ sender: NSSegmentedControl) {
        let modes = CensorMode.orderedCases
        guard let ov = overlayView,
              sender.selectedSegment >= 0,
              sender.selectedSegment < modes.count else { return }
        let mode = modes[sender.selectedSegment]
        UserDefaults.standard.set(mode.rawValue, forKey: "censorMode")
        guard let ann = editingAnnotation,
              ann.tool == .pixelate || ann.tool == .blur
        else {
            rebuild(for: currentTool ?? .pixelate)
            ov.repositionToolbars()
            ov.needsDisplay = true
            return
        }

        let previousMode = ann.censorMode
        ensureSnapshot()
        ann.censorMode = mode
        if previousMode != .solid && mode == .solid {
            ann.color = ov.toolState.censor.color
            ann.strokeGradient = nil
        }
        if ann.sourceImage == nil {
            let excluded = Set(ov.annotations.filter {
                ($0 === ann) || (($0.tool == .pixelate || $0.tool == .blur) && $0.bakedBlurNSImage == nil)
            }.map { ObjectIdentifier($0) })
            ann.sourceImage = (mode == .solid)
                ? ov.screenshotImage
                : ov.compositedImage(excluding: excluded)
        }
        ann.sourceImageBounds = ov.captureDrawRect
        ann.bakedBlurNSImage = nil
        ann.bakePixelate()
        if (previousMode == .solid) != (mode == .solid) {
            rebuild(forAnnotation: ann)
            ov.repositionToolbars()
        }
        ov.invalidateCommittedAnnotationRendering()
        ov.needsDisplay = true
    }

    @objc func numberFormatChanged(_ sender: NSSegmentedControl) {
        guard let ov = overlayView else { return }
        if let fmt = NumberFormat(rawValue: sender.selectedSegment) {
            ov.currentNumberFormat = fmt
            UserDefaults.standard.set(fmt.rawValue, forKey: "numberFormat")
            ov.needsDisplay = true
        }
    }

    @objc func numberStartChanged(_ sender: NSStepper) {
        applyNumberStartValue(sender.integerValue)
    }

    @objc func numberStartFieldSubmitted(_ sender: NSTextField) {
        let value = ToolOptionsRowView.numberStartFormatter.number(from: sender.stringValue)?.intValue
            ?? sender.integerValue
        applyNumberStartValue(value)
    }

    @objc func boldToggled() {
        overlayView?.textEditor.toggleBold()
        overlayView.map { ov in
            ov.applyTextFormattingToSelectedAnnotations()
            ov.needsDisplay = true
            updateFormattingButtons()
        }
    }

    @objc func italicToggled() {
        overlayView?.textEditor.toggleItalic()
        overlayView.map { ov in
            ov.applyTextFormattingToSelectedAnnotations()
            ov.needsDisplay = true
            updateFormattingButtons()
        }
    }

    @objc func underlineToggled() {
        overlayView?.textEditor.toggleUnderline()
        overlayView.map { ov in
            ov.applyTextFormattingToSelectedAnnotations()
            ov.needsDisplay = true
            updateFormattingButtons()
        }
    }

    @objc func strikethroughToggled() {
        overlayView?.textEditor.toggleStrikethrough()
        overlayView.map { ov in
            ov.applyTextFormattingToSelectedAnnotations()
            ov.needsDisplay = true
            updateFormattingButtons()
        }
    }

    @objc func measureUnitChanged(_ sender: NSSegmentedControl) {
        guard let ov = overlayView else { return }
        ov.currentMeasureInPoints = sender.selectedSegment == 1
        UserDefaults.standard.set(ov.currentMeasureInPoints, forKey: "measureInPoints")
        if let ann = editingAnnotation, ann.tool == .measure {
            ensureSnapshot()
            ann.measureInPoints = ov.currentMeasureInPoints
            ov.invalidateCommittedAnnotationRendering()
        }
        ov.needsDisplay = true
    }

    @objc func quickEmojiClicked(_ sender: NSButton) {
        guard let ov = overlayView else { return }
        ov.currentStampImage = StampEmojis.renderEmoji(sender.title)
        ov.currentStampEmoji = sender.title
        ov.needsDisplay = true
    }

    @objc func moreEmojisClicked(_ sender: NSButton) {
        guard let ov = overlayView else { return }
        ov.showEmojiPopover(anchorView: sender)
    }

    @objc func loadImageClicked() {
        guard let ov = overlayView else { return }
        StampEmojis.loadStampImage { [weak ov] image in
            ov?.currentStampImage = image
            ov?.currentStampEmoji = nil
            ov?.needsDisplay = true
        }
    }

    @objc func drawModeChanged(_ sender: NSSegmentedControl) {
        guard let ov = overlayView else { return }
        let textOnly = sender.selectedSegment == 1
        UserDefaults.standard.set(textOnly, forKey: "censorTextOnly")
        guard let ann = editingAnnotation,
              ann.tool == .pixelate || ann.tool == .blur
        else {
            ov.needsDisplay = true
            return
        }

        ensureSnapshot()
        ann.censorDrawScope = textOnly ? .textOnly : .all
        if ann.censorMode != .solid {
            ann.sourceImage = ann.sourceImage ?? ov.screenshotImage
            ann.sourceImageBounds = ov.captureDrawRect
        }
        ann.bakedBlurNSImage = nil
        ann.bakePixelate()
        ov.invalidateCommittedAnnotationRendering()
        ov.needsDisplay = true
    }

    @objc func pencilSmoothModeChanged(_ sender: NSSegmentedControl) {
        let mode = sender.selectedSegment
        overlayView?.pencilSmoothMode = mode
        UserDefaults.standard.set(mode, forKey: "pencilSmoothMode")
    }

    @objc func redactAllTextClicked() {
        overlayView?.performRedactAllText()
    }

    @objc func redactPIIClicked() {
        overlayView?.performAutoRedact()
    }

    @objc func redactFacesClicked() {
        overlayView?.performRedactFaces()
    }

    @objc func redactPeopleClicked() {
        overlayView?.performRedactPeople()
    }

    @objc func redactTypesClicked(_ sender: NSView) {
        guard let ov = overlayView else { return }
        ov.showRedactTypePopover(anchorRect: .zero, anchorView: sender)
    }

    @objc func fontFamilyClicked(_ sender: NSButton) {
        guard let ov = overlayView else { return }
        let picker = FontPickerView(selectedFamily: ov.textEditor.fontFamily)
        picker.onSelect = { [weak ov] family in
            guard let ov = ov else { return }
            ov.textEditor.fontFamily = family
            UserDefaults.standard.set(family, forKey: "textFontFamily")
            ov.textEditor.applyFontSizeChange()
            ov.applyTextFormattingToSelectedAnnotations()
            ov.requestToolbarRebuild(reason: "fontFamily")
            ov.needsDisplay = true
            PopoverHelper.dismiss()
        }
        PopoverHelper.show(picker, size: picker.preferredSize, relativeTo: sender.bounds, of: sender, preferredEdge: .maxY, type: .fontFamily)
        DispatchQueue.main.async {
            picker.scrollToSelected()
        }
    }

    @objc func alignmentChanged(_ sender: NSButton) {
        guard let ov = overlayView else { return }
        if let align = NSTextAlignment(rawValue: sender.tag) {
            ov.textEditor.alignment = align
            ov.textEditor.applyAlignment()
            ov.applyTextFormattingToSelectedAnnotations()
            updateFormattingButtons()
            ov.needsDisplay = true
        }
    }

    private func setTextFontSize(_ size: CGFloat, updateField: Bool = true) {
        guard let ov = overlayView else { return }
        let clamped = max(Self.textFontSizeMin, min(Self.textFontSizeMax, size.rounded()))
        ov.textEditor.fontSize = clamped
        UserDefaults.standard.set(Double(clamped), forKey: "textFontSize")
        ov.textEditor.applyFontSizeChange()
        ov.textEditor.resizeToFit()
        ov.applyTextFormattingToSelectedAnnotations()
        if updateField,
           let field = viewWithTag(ToolOptionTag.textFontSizeLabel.rawValue) as? NSTextField
        {
            field.stringValue = "\(Int(clamped))"
        }
        ov.needsDisplay = true
    }

    private func commitTextFontSizeField(_ field: NSTextField) {
        guard let ov = overlayView else { return }
        let text = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let value = Int(text) else {
            field.stringValue = "\(Int(ov.textEditor.fontSize))"
            return
        }
        setTextFontSize(CGFloat(value), updateField: true)
    }

    @objc func fontSizeDecreased() {
        guard let ov = overlayView else { return }
        setTextFontSize(ov.textEditor.fontSize - 1)
    }

    @objc func fontSizeIncreased() {
        guard let ov = overlayView else { return }
        setTextFontSize(ov.textEditor.fontSize + 1)
    }

    @objc func fontSizeFieldSubmitted(_ sender: NSTextField) {
        commitTextFontSizeField(sender)
    }

    @objc func textBgToggled(_ sender: NSButton) {
        guard let ov = overlayView else { return }
        ov.textEditor.bgEnabled = sender.state == .on
        UserDefaults.standard.set(ov.textEditor.bgEnabled, forKey: "textBgEnabled")
        if let swatch = viewWithTag(ToolOptionTag.textBgColorSwatch.rawValue) { swatch.layer?.opacity = ov.textEditor.bgEnabled ? 1.0 : 0.3 }
        ov.applyTextBgOutlineToSelectedAnnotations()
        ov.needsDisplay = true
    }

    @objc func textOutlineToggled(_ sender: NSButton) {
        guard let ov = overlayView else { return }
        ov.textEditor.outlineEnabled = sender.state == .on
        UserDefaults.standard.set(ov.textEditor.outlineEnabled, forKey: "textOutlineEnabled")
        if let swatch = viewWithTag(ToolOptionTag.textOutlineColorSwatch.rawValue) { swatch.layer?.opacity = ov.textEditor.outlineEnabled ? 1.0 : 0.3 }
        ov.applyTextBgOutlineToSelectedAnnotations()
        ov.needsDisplay = true
    }

    @objc func textBgColorClicked(_ sender: NSButton) {
        guard let ov = overlayView else { return }
        ov.showColorPickerPopover(target: .textBg, anchorView: sender)
    }

    @objc func textOutlineColorClicked(_ sender: NSButton) {
        guard let ov = overlayView else { return }
        ov.showColorPickerPopover(target: .textOutline, anchorView: sender)
    }

    @objc func annotationOutlineToggled(_ sender: NSButton) {
        guard let ov = overlayView else { return }
        let isOn = sender.state == .on
        let tool = editingAnnotation?.tool ?? ov.currentTool
        ov.setOutlineEnabled(isOn, for: tool)
        if let swatch = viewWithTag(ToolOptionTag.annotationOutlineColorSwatch.rawValue) { swatch.layer?.opacity = isOn ? 1.0 : 0.3 }
        if let ann = editingAnnotation {
            ensureSnapshot()
            ann.outlineColor = isOn ? ToolOptionsRowView.savedOutlineColor : nil
            ov.invalidateCommittedAnnotationRendering()
        }
        if tool == .rectangle || tool == .ellipse {
            if let ann = editingAnnotation {
                rebuild(forAnnotation: ann)
            } else {
                rebuild(for: tool)
            }
        }
        ov.needsDisplay = true
    }

    @objc func annotationOutlineColorClicked(_ sender: NSButton) {
        guard let ov = overlayView else { return }
        ov.showColorPickerPopover(target: .annotationOutline, anchorView: sender)
    }

    @objc func textCancelClicked() {
        overlayView?.cancelTextEditing()
    }

    @objc func textConfirmClicked() {
        overlayView?.commitTextFieldIfNeeded()
    }
}

extension ToolOptionsRowView: NSTextFieldDelegate {
    func controlTextDidChange(_ notification: Notification) {
        guard let textField = notification.object as? NSTextField,
              textField.tag == ToolOptionTag.textFontSizeLabel.rawValue
        else { return }

        let text = textField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let value = Int(text),
              CGFloat(value) >= Self.textFontSizeMin,
              CGFloat(value) <= Self.textFontSizeMax
        else { return }
        setTextFontSize(CGFloat(value), updateField: false)
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        guard let textField = notification.object as? NSTextField else { return }
        switch textField.tag {
        case ToolOptionTag.numberStartValueField.rawValue:
            numberStartFieldSubmitted(textField)
        case ToolOptionTag.textFontSizeLabel.rawValue:
            commitTextFontSizeField(textField)
        default:
            return
        }
    }
}

// MARK: - Static Properties

extension ToolOptionsRowView {
    static var savedOutlineColor: NSColor {
        if let data = UserDefaults.standard.data(forKey: "annotationOutlineColor"),
           let c = try? NSKeyedUnarchiver.unarchivedObject(ofClass: NSColor.self, from: data) { return c }
        return .white
    }
}

// Helper for toggle closures
class ToggleHandler: NSObject {
    let action: (Bool) -> Void
    init(action: @escaping (Bool) -> Void) { self.action = action }
    @objc func toggled(_ sender: NSButton) { action(sender.state == .on) }
}
