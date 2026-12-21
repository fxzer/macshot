import Cocoa
import UniformTypeIdentifiers

extension OverlayView {
    func showBeautifyPopover(anchorView: NSView? = nil, anchorRect: NSRect = .zero) {
        let content = BeautifyPopoverView(overlayView: self)
        presentOverlayPopover(
            content,
            size: content.preferredSize,
            type: .beautify,
            edge: .minX,
            anchorView: anchorView,
            anchorRect: anchorRect,
            fallbackPoint: NSPoint(x: anchorRect.midX, y: anchorRect.midY)
        )
        loadWallpaperBeautifyBackground(refreshIfInactive: false)
    }

    func showBeautifyGradientPopover(anchorView: NSView? = nil, anchorRect: NSRect = .zero) {
        let picker = BeautifyBackgroundPickerView(
            selectedIndex: beautifyStyleIndex,
            columns: 6,
            horizontalPadding: 8,
            wallpaperImage: BeautifyWallpaperProvider.cachedThumbnail(for: window?.screen, size: 28)
                ?? wallpaperBeautifyBackground
        )
        picker.onSelect = { [weak self] index in
            self?.applyBeautifyStyleSelection(index)
        }
        picker.onCustomImage = { [weak self] in
            PopoverHelper.dismiss()
            self?.pickCustomBeautifyBackground()
        }
        picker.onRemoveCustomImage = { [weak self] in
            self?.removeCustomBeautifyBackgroundSelection()
            PopoverHelper.dismiss()
        }

        presentOverlayPopover(
            picker,
            size: picker.preferredSize,
            type: .beautifyGradient,
            edge: .minY,
            anchorView: anchorView,
            anchorRect: anchorRect,
            fallbackPoint: NSPoint(x: anchorRect.midX, y: anchorRect.midY)
        )
        loadWallpaperBeautifyBackground(refreshIfInactive: false)
    }

    /// Beautify style shortcuts.
    /// Overlay windows stay key even while the popover is open (`.semitransient`),
    /// so arrow keys would otherwise nudge the selection instead of changing styles.
    @discardableResult
    func handleBeautifyStyleKeys(with event: NSEvent) -> Bool {
        let popoverType = PopoverHelper.currentType
        let pickerOpen = popoverType == .beautify || popoverType == .beautifyGradient
        if pickerOpen, let picker = PopoverHelper.findContentView(BeautifyBackgroundPickerView.self) {
            if picker.handlePickerKey(event) {
                return true
            }
            // Keep leftover arrows from nudging the selection while the picker is open.
            return event.keyCode >= 123 && event.keyCode <= 126
        }

        guard beautifyEnabled, state == .selected, textEditView == nil else { return false }
        guard selectedAnnotations.isEmpty else { return false }
        guard !event.modifierFlags.contains(.shift) else { return false }
        guard !event.modifierFlags.contains(.command) else { return false }
        guard event.keyCode == 123 || event.keyCode == 124 else { return false }

        cycleBeautifyStyle(delta: event.keyCode == 123 ? -1 : 1)
        return true
    }

    func lastBeautifyGradientIndex() -> Int {
        let saved = UserDefaults.standard.object(forKey: BeautifyConfig.lastGradientStyleIndexKey) as? Int ?? 0
        return BeautifyConfig.normalizedGradientIndex(saved)
    }

    func cycleBeautifyStyle(delta: Int) {
        let hasCustom = BeautifyBackgroundStore.hasCustomBackground()
        var order = Array(0..<beautifyStyles.count)
        order.append(BeautifyConfig.wallpaperStyleIndex)
        if hasCustom {
            order.append(BeautifyConfig.customImageStyleIndex)
        }
        guard !order.isEmpty else { return }

        let currentPos = order.firstIndex(of: beautifyStyleIndex) ?? 0
        var nextPos = (currentPos + delta) % order.count
        if nextPos < 0 { nextPos += order.count }
        applyBeautifyStyleSelection(order[nextPos])
    }

    func pickCustomBeautifyBackground(completion: (() -> Void)? = nil) {
        guard let window else { return }

        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false

        let savedLevel = window.level
        window.level = .normal
        panel.beginSheetModal(for: window) { [weak self] response in
            self?.window?.level = savedLevel
            guard let self, response == .OK, let url = panel.url, let image = NSImage(contentsOf: url) else { return }
            self.applyCustomBeautifyBackground(image)
            completion?()
        }
    }

    func loadCustomBeautifyBackground() {
        guard let image = BeautifyBackgroundStore.loadImage() else { return }

        customBeautifyBackground = image
        prepareBeautifyBackgroundCache()
    }

    func loadWallpaperBeautifyBackground(
        forceRefresh: Bool = false,
        refreshIfInactive: Bool = true,
        completion: (() -> Void)? = nil
    ) {
        if !forceRefresh, let cached = BeautifyWallpaperProvider.cachedImage(for: window?.screen) {
            let changed = wallpaperBeautifyBackground == nil
            wallpaperBeautifyBackground = cached
            if beautifyStyleIndex == BeautifyConfig.wallpaperStyleIndex {
                prepareBeautifyBackgroundCache()
                if changed || refreshIfInactive {
                    refreshBeautifyRendering()
                }
            }
            if let picker = PopoverHelper.findContentView(BeautifyBackgroundPickerView.self) {
                picker.setWallpaperThumbnail(
                    BeautifyWallpaperProvider.cachedThumbnail(for: window?.screen, size: 28) ?? cached
                )
            }
            completion?()
            return
        }

        if isLoadingWallpaperBackground && !forceRefresh {
            return
        }

        wallpaperLoadGeneration += 1
        let generation = wallpaperLoadGeneration
        isLoadingWallpaperBackground = true

        BeautifyWallpaperProvider.loadWallpaper(for: window?.screen, forceRefresh: forceRefresh) { [weak self] image in
            guard let self else { return }
            guard self.wallpaperLoadGeneration == generation else { return }
            self.isLoadingWallpaperBackground = false

            guard let image else {
                if self.beautifyStyleIndex == BeautifyConfig.wallpaperStyleIndex && self.beautifyEnabled {
                    self.showOverlayError(L("Could not load system wallpaper"))
                }
                completion?()
                return
            }

            self.wallpaperBeautifyBackground = image
            if let picker = PopoverHelper.findContentView(BeautifyBackgroundPickerView.self) {
                picker.setWallpaperThumbnail(
                    BeautifyWallpaperProvider.cachedThumbnail(for: self.window?.screen, size: 28) ?? image
                )
            }
            if self.beautifyStyleIndex == BeautifyConfig.wallpaperStyleIndex {
                self.prepareBeautifyBackgroundCache()
                self.refreshBeautifyRendering()
            }
            completion?()
        }
    }

    func removeCustomBeautifyBackgroundSelection() {
        let fallbackIndex = lastBeautifyGradientIndex()
        BeautifyBackgroundStore.removeImage()
        customBeautifyBackground = nil
        cachedBeautifyBgCGImage = nil
        beautifyStyleIndex = fallbackIndex
        UserDefaults.standard.set(fallbackIndex, forKey: "beautifyStyleIndex")
        refreshBeautifyRendering()
    }
}
