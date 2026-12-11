import Cocoa
import QuickLookUI

private final class KeyablePanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

/// Drop-down panel showing recent screenshot history as a horizontal scrolling strip.
/// Slides down from the top of the screen. Left-click to copy, right-click for more actions,
/// ESC or click outside to dismiss.
@MainActor
final class HistoryOverlayController: NSObject {

    private var panel: NSPanel?
    private var contentView: HistoryPanelView?
    private var backdropWindow: NSWindow?
    private var targetApp: NSRunningApplication?
    var previewLoadTask: Task<Void, Never>?
    var onDismiss: (() -> Void)?

    private static let panelHeight: CGFloat = 240
    private static let animationDuration: TimeInterval = 0.12

    func show() {
        guard let screen = NSScreen.main else { return }

        // Remember frontmost application before showing history panel to support pasting back
        if let frontmost = NSWorkspace.shared.frontmostApplication,
           frontmost.bundleIdentifier != Bundle.main.bundleIdentifier {
            targetApp = frontmost
        } else {
            targetApp = NSWorkspace.shared.runningApplications.first {
                $0.isActive && $0.bundleIdentifier != Bundle.main.bundleIdentifier
            }
        }

        // Transparent click-catching backdrop (dismisses on click)
        let backdrop = NSWindow(
            contentRect: screen.frame, styleMask: [.borderless],
            backing: .buffered, defer: false)
        backdrop.level = NSWindow.Level(256)
        backdrop.isOpaque = false
        backdrop.backgroundColor = NSColor.black.withAlphaComponent(0.001)
        backdrop.hasShadow = false
        backdrop.ignoresMouseEvents = false
        backdrop.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        backdrop.isReleasedWhenClosed = false

        let backdropView = BackdropView(frame: screen.frame)
        backdropView.controller = self
        backdrop.contentView = backdropView
        backdrop.makeKeyAndOrderFront(nil)
        self.backdropWindow = backdrop

        // Panel window — starts above screen, slides down
        let menuBarHeight = screen.frame.height - screen.visibleFrame.height
            - screen.visibleFrame.origin.y + screen.frame.origin.y
        let panelWidth = min(screen.frame.width - 40, 1200)
        let panelX = screen.frame.midX - panelWidth / 2
        let panelY = screen.frame.maxY - menuBarHeight

        let startFrame = NSRect(x: panelX, y: panelY,
                                width: panelWidth, height: Self.panelHeight)
        let endFrame = NSRect(x: panelX, y: panelY - Self.panelHeight,
                              width: panelWidth, height: Self.panelHeight)

        let win = KeyablePanel(
            contentRect: startFrame, styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: false)
        win.level = NSWindow.Level(257)
        win.isOpaque = false
        win.backgroundColor = .clear
        win.hasShadow = true
        win.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        win.isReleasedWhenClosed = false
        win.isMovableByWindowBackground = false
        win.alphaValue = 0.0

        let view = HistoryPanelView(
            frame: NSRect(origin: .zero, size: startFrame.size))
        view.controller = self
        win.contentView = view
        win.orderFront(nil)

        self.panel = win
        self.contentView = view

        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = Self.animationDuration
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            win.animator().setFrame(endFrame, display: true)
            win.animator().alphaValue = 1.0
        }, completionHandler: {
            win.makeKeyAndOrderFront(nil)
            win.makeFirstResponder(view)
            // Initialize selection to first card
            if !view.filteredIndices.isEmpty {
                view.selectedIndex = 0
                view.needsDisplay = true
            }
        })

        view.loadEntries()

        NotificationCenter.default.addObserver(
            self, selector: #selector(appDidResignActive),
            name: NSApplication.didResignActiveNotification, object: nil)
        NotificationCenter.default.addObserver(
            self, selector: #selector(historyDidChange),
            name: ScreenshotHistory.didChangeNotification, object: nil)
    }

    @objc private func historyDidChange() {
        if panel != nil { contentView?.loadEntries(preserveScroll: true) }
    }

    @objc private func appDidResignActive() {
        dismiss()
    }

    /// Hide windows immediately so drag-and-drop can reach target apps.
    func hideForDrag() {
        backdropWindow?.orderOut(nil)
        panel?.alphaValue = 0.0
    }

    func confirmClearHistory() {
        dismiss()
        MainActor.assumeIsolated {
            (NSApp.delegate as? AppDelegate)?.confirmClearHistory()
        }
    }

    func dismiss(activating appToActivate: NSRunningApplication? = nil, completion: (() -> Void)? = nil) {
        previewLoadTask?.cancel()
        previewLoadTask = nil
        quickLookPendingStem = nil
        NotificationCenter.default.removeObserver(self,
            name: NSApplication.didResignActiveNotification, object: nil)
        NotificationCenter.default.removeObserver(self,
            name: ScreenshotHistory.didChangeNotification, object: nil)

        // Always tear down the backdrop immediately so it never blocks input
        if let bd = backdropWindow {
            bd.orderOut(nil)
            bd.close()
            backdropWindow = nil
        }

        let finish = { [weak self] in
            self?.contentView = nil
            self?.onDismiss?()
            if let target = appToActivate, !target.isTerminated {
                NSApp.setActivationPolicy(.accessory)
                FocusCoordinator.activateApp(target)
            } else {
                (NSApp.delegate as? AppDelegate)?.returnFocusIfNeeded()
            }
            completion?()
        }

        guard let win = panel else {
            finish()
            return
        }
        panel = nil

        let hiddenFrame = NSRect(
            x: win.frame.origin.x, y: win.frame.origin.y + Self.panelHeight,
            width: win.frame.width, height: Self.panelHeight)

        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = Self.animationDuration
            ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
            win.animator().setFrame(hiddenFrame, display: true)
            win.animator().alphaValue = 0.0
        }, completionHandler: {
            win.orderOut(nil)
            win.close()
            finish()
        })
    }

    // MARK: - Actions

    func copyAndDismiss(index: Int) {
        guard let entry = displayedEntry(at: index) else { showUnavailableScreenshot(); return }
        ScreenshotHistory.shared.copyEntry(entry) { [weak self] changeCount in
            guard let self, self.panel != nil else { return }
            if changeCount != nil { self.dismiss() }
            else { self.showUnavailableScreenshot() }
        }
    }

    func copyPasteAndDismiss(index: Int) {
        let appToPaste = targetApp

        guard AXIsProcessTrusted() else {
            copyAndDismiss(index: index)
            SystemPermissionPrompter.requestAccessibilityPermission(
                message: L("MacShot needs Accessibility permission to paste screenshots at your cursor. Please grant access in System Settings, then try again.")
            )
            return
        }

        guard let entry = displayedEntry(at: index) else { showUnavailableScreenshot(); return }
        ScreenshotHistory.shared.copyEntry(entry) { [weak self] changeCount in
            guard let self, self.panel != nil else { return }
            guard let changeCount else {
                self.showUnavailableScreenshot()
                return
            }
            self.dismiss(activating: appToPaste) {
                guard let targetPID = appToPaste?.processIdentifier else { return }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                    guard NSWorkspace.shared.frontmostApplication?.processIdentifier == targetPID,
                          NSPasteboard.general.changeCount == changeCount else { return }
                    PasteboardWriter.simulatePaste()
                }
            }
        }
    }

    private func displayedEntry(at index: Int) -> HistoryEntry? {
        guard let entry = contentView?.entry(at: index), ScreenshotHistory.shared.isCurrent(entry) else { return nil }
        return entry
    }

    private func showUnavailableScreenshot() {
        NSSound.beep()
    }

    func deleteEntry(index: Int) {
        guard let entry = displayedEntry(at: index) else { showUnavailableScreenshot(); return }
        ScreenshotHistory.shared.removeEntry(id: entry.id)
        contentView?.loadEntries()
    }

    func openInEditor(index: Int) {
        guard let entry = displayedEntry(at: index),
              let content = ScreenshotHistory.shared.loadEditorContent(for: entry) else {
            showUnavailableScreenshot()
            return
        }
        dismiss()
        DispatchQueue.main.async {
            DetachedEditorWindowController.open(
                image: content.image, annotations: content.annotations,
                historyEntry: entry, disableBeautify: content.isFlattened
            )
        }
    }

    func pinToScreen(index: Int) {
        guard let entry = displayedEntry(at: index),
              let image = ScreenshotHistory.shared.loadImage(for: entry) else { showUnavailableScreenshot(); return }
        dismiss()
        // Post notification so AppDelegate handles pin creation (it owns pinControllers)
        NotificationCenter.default.post(name: .init("macshot.pinFromHistory"), object: image)
    }

    private var quickLookPendingStem: String?

    func quickLook(index: Int) {
        guard let entry = displayedEntry(at: index) else { showUnavailableScreenshot(); return }
        let stem = entry.fileStem
        guard quickLookPendingStem != stem else { return }
        quickLookPendingStem = stem
        ScreenshotHistory.shared.withFileURL(for: entry) { [weak self] url in
            guard let self, self.panel != nil, self.quickLookPendingStem == stem else { return }
            self.quickLookPendingStem = nil
            guard let url else { self.showUnavailableScreenshot(); return }
            self.dismiss()
            HistoryQuickLookSession.present(url: url)
        }
    }

    func saveToFile(index: Int) {
        guard let entry = displayedEntry(at: index),
              let image = ScreenshotHistory.shared.loadImage(for: entry) else { showUnavailableScreenshot(); return }
        let format = ImageEncoder.format
        let panel = NSSavePanel()
        panel.allowedContentTypes = [format.utType]
        panel.nameFieldStringValue = FilenameTemplateEngine.makeFilename(kind: .screenshot, fileExtension: format.fileExtension)
        FilePanelPresenter.begin(panel, ownerWindow: self.panel) { response in
            guard response == .OK, let url = panel.url else { return }
            ImageSaveService.saveAsync(image, to: url, format: format) { result in
                (NSApp.delegate as? AppDelegate)?.showSaveResultToast(result)
            }
        }
    }

    // MARK: - Context Menu

    func showContextMenu(for globalIndex: Int, at point: NSPoint, in view: NSView) {
        let menu = NSMenu()

        let copyItem = NSMenuItem(title: L("Copy"), action: #selector(contextCopy(_:)), keyEquivalent: "c")
        copyItem.keyEquivalentModifierMask = [.command]
        copyItem.target = self
        copyItem.tag = globalIndex
        menu.addItem(copyItem)

        let saveItem = NSMenuItem(title: L("Save As..."), action: #selector(contextSave(_:)), keyEquivalent: "")
        saveItem.target = self
        saveItem.tag = globalIndex
        menu.addItem(saveItem)

        menu.addItem(NSMenuItem.separator())

        let editorItem = NSMenuItem(title: L("Open in Editor"), action: #selector(contextOpenEditor(_:)), keyEquivalent: "e")
        editorItem.keyEquivalentModifierMask = [.command]
        editorItem.target = self
        editorItem.tag = globalIndex
        menu.addItem(editorItem)

        let pinItem = NSMenuItem(title: L("Pin to Screen"), action: #selector(contextPin(_:)), keyEquivalent: "")
        pinItem.target = self
        pinItem.tag = globalIndex
        menu.addItem(pinItem)

        let qlItem = NSMenuItem(title: L("Quick Look"), action: #selector(contextQuickLook(_:)), keyEquivalent: " ")
        qlItem.target = self
        qlItem.tag = globalIndex
        menu.addItem(qlItem)

        menu.addItem(NSMenuItem.separator())

        let deleteItem = NSMenuItem(title: L("Delete"), action: #selector(contextDelete(_:)), keyEquivalent: "\u{8}")
        deleteItem.target = self
        deleteItem.tag = globalIndex
        menu.addItem(deleteItem)

        if let event = NSApp.currentEvent {
            NSMenu.popUpContextMenu(menu, with: event, for: view)
        }
    }

    @objc private func contextCopy(_ sender: NSMenuItem) { copyAndDismiss(index: sender.tag) }
    @objc private func contextSave(_ sender: NSMenuItem) { saveToFile(index: sender.tag) }
    @objc private func contextOpenEditor(_ sender: NSMenuItem) { openInEditor(index: sender.tag) }
    @objc private func contextPin(_ sender: NSMenuItem) { pinToScreen(index: sender.tag) }
    @objc private func contextQuickLook(_ sender: NSMenuItem) { quickLook(index: sender.tag) }
    @objc private func contextDelete(_ sender: NSMenuItem) { deleteEntry(index: sender.tag) }

    func updateLocalization() {
        // Reload the panel with updated localization
        panel?.title = L("Recent Captures")
        contentView?.updateLocalization()
    }
}

/// Independent Quick Look session retained until the shared QLPreviewPanel closes,
/// preventing dangling assign-pointer UAF after HistoryOverlayController deinits.
private final class HistoryQuickLookSession: NSObject, QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    @MainActor private static var activeSession: HistoryQuickLookSession?

    private nonisolated let fileURL: URL
    @MainActor private var closeObserver: NSObjectProtocol?

    init(fileURL: URL) {
        self.fileURL = fileURL
        super.init()
    }

    @MainActor
    static func present(url: URL) {
        guard let qlPanel = QLPreviewPanel.shared() else { return }

        // Keep the previous session alive until qlPanel's assign pointers are repointed
        // to the new session, avoiding a dangling-pointer window during replacement.
        let previous = activeSession
        if let previous, let observer = previous.closeObserver {
            NotificationCenter.default.removeObserver(observer)
            previous.closeObserver = nil
        }

        let session = HistoryQuickLookSession(fileURL: url)

        session.closeObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: qlPanel,
            queue: .main
        ) { [weak session] notification in
            let panel = notification.object as? QLPreviewPanel
            MainActor.assumeIsolated {
                guard let session else { return }
                if let panel, panel.dataSource === session {
                    panel.dataSource = nil
                    panel.delegate = nil
                }
                if let observer = session.closeObserver {
                    NotificationCenter.default.removeObserver(observer)
                    session.closeObserver = nil
                }
                if activeSession === session {
                    activeSession = nil
                }
            }
        }

        qlPanel.dataSource = session
        qlPanel.delegate = session
        activeSession = session
        _ = previous

        qlPanel.reloadData()
        qlPanel.makeKeyAndOrderFront(nil)
    }

    nonisolated func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { 1 }

    nonisolated func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        fileURL as NSURL
    }
}

// MARK: - Backdrop View

private final class BackdropView: NSView {
    weak var controller: HistoryOverlayController?

    override var acceptsFirstResponder: Bool { true }

    override func mouseDown(with event: NSEvent) {
        controller?.dismiss()
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { // ESC
            controller?.dismiss()
        }
    }
}

// MARK: - Filter Tab

private enum HistoryFilter: String, CaseIterable {
    case all = "All"
    case screenshots = "Screenshots"
    case gifs = "GIFs"

    func matches(_ entry: HistoryEntry) -> Bool {
        switch self {
        case .all: return true
        case .screenshots: return entry.fileExtension == "png"
        case .gifs: return entry.fileExtension == "gif"
        }
    }
}

// MARK: - History Panel View

private final class HistoryPanelView: NSView, NSDraggingSource {

    weak var controller: HistoryOverlayController?

    private var entries: [HistoryEntry] = []
    private var _filteredIndices: [Int] = []
    var filteredIndices: [Int] { _filteredIndices }

    func entry(at index: Int) -> HistoryEntry? {
        entries.indices.contains(index) ? entries[index] : nil
    }
    private var previews: [String: NSImage] = [:]
    private var cardRects: [NSRect] = []
    private var hoveredIndex: Int = -1
    private var isHoveringEditButton: Bool = false
    private var activeFilter: HistoryFilter = .all
    private var filterTabRects: [NSRect] = []

    // Scroll state
    private var scrollOffset: CGFloat = 0
    private var contentWidth: CGFloat = 0

    // Drag state: track mouseDown origin to distinguish click vs drag
    private var mouseDownPoint: NSPoint = .zero
    private var mouseDownCardIndex: Int = -1 // filtered index
    private var mouseDownEditCardIndex: Int = -1 // filtered index
    private var isDragging = false
    private static let dragThreshold: CGFloat = 4

    // Selected card index for keyboard navigation (filtered index)
    var selectedIndex: Int = 0

    // Count of filtered entries for keyboard navigation
    var filteredCount: Int { _filteredIndices.count }

    // Get global index from filtered index
    func filteredIndex(at index: Int) -> Int {
        guard index >= 0, index < _filteredIndices.count else { return -1 }
        return _filteredIndices[index]
    }

    // Scroll selected card into view
    func scrollToCard(at index: Int) {
        guard index >= 0, index < _filteredIndices.count else { return }
        let cardWidth = Self.cardWidth + Self.cardGap
        let viewportWidth = bounds.width - Self.sidePadding * 2
        let maxScroll = max(contentWidth - bounds.width, 0)

        let targetX = CGFloat(index) * cardWidth + Self.sidePadding - scrollOffset
        let cardVisibleWidth = Self.cardWidth

        if targetX < 0 {
            scrollOffset = max(0, scrollOffset + targetX - 8)
        } else if targetX + cardVisibleWidth > viewportWidth {
            scrollOffset = min(maxScroll, scrollOffset + (targetX + cardVisibleWidth - viewportWidth) + 8)
        }
        loadVisiblePreviews()
        needsDisplay = true
    }

    // Layout constants
    private static let cardWidth: CGFloat = 200
    private static let cardHeight: CGFloat = 160
    private static let cardGap: CGFloat = 14
    private static let sidePadding: CGFloat = 24
    private static let topBarHeight: CGFloat = 50
    private static let cornerRadius: CGFloat = 14
    private static let editButtonSize: CGFloat = 24
    private static let editButtonMargin: CGFloat = 12
    private static let editButtonCornerRadius: CGFloat = 6
    private var trashButtonRect: NSRect = .zero

    private func cardRectInView(at index: Int) -> NSRect? {
        guard cardRects.indices.contains(index) else { return nil }
        var rect = cardRects[index]
        rect.origin.x -= scrollOffset
        return rect
    }

    private func editButtonRect(for cardRect: NSRect) -> NSRect {
        NSRect(
            x: cardRect.maxX - Self.editButtonMargin - Self.editButtonSize,
            y: cardRect.minY + Self.editButtonMargin,
            width: Self.editButtonSize,
            height: Self.editButtonSize
        )
    }

    private func drawTintedSymbol(
        _ symbolName: String,
        accessibilityDescription: String? = nil,
        pointSize: CGFloat,
        weight: NSFont.Weight,
        color: NSColor,
        in targetRect: NSRect
    ) {
        let config = NSImage.SymbolConfiguration(pointSize: pointSize, weight: weight)
        guard let symbol = NSImage(systemSymbolName: symbolName, accessibilityDescription: accessibilityDescription)?
            .withSymbolConfiguration(config) else { return }
        let iconSize = symbol.size
        let tinted = NSImage(size: iconSize, flipped: false) { r in
            symbol.draw(in: r, from: .zero, operation: .sourceOver, fraction: 1.0)
            color.setFill()
            r.fill(using: .sourceAtop)
            return true
        }
        // Flip the icon since the view is flipped (isFlipped = true)
        NSGraphicsContext.saveGraphicsState()
        let xform = NSAffineTransform()
        xform.translateX(by: targetRect.midX, yBy: targetRect.midY)
        xform.scaleX(by: 1, yBy: -1)
        xform.translateX(by: -targetRect.midX, yBy: -targetRect.midY)
        xform.concat()
        tinted.draw(
            in: NSRect(
                x: targetRect.midX - iconSize.width / 2,
                y: targetRect.midY - iconSize.height / 2,
                width: iconSize.width,
                height: iconSize.height
            ),
            from: .zero,
            operation: .sourceOver,
            fraction: 1.0
        )
        NSGraphicsContext.restoreGraphicsState()
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = Self.cornerRadius
        layer?.masksToBounds = true

        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self, userInfo: nil)
        addTrackingArea(area)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { true }
    override var isFlipped: Bool { true }

    // MARK: - Data Loading

    func loadEntries(preserveScroll: Bool = false) {
        let selectedID = _filteredIndices.indices.contains(selectedIndex) ? entries[_filteredIndices[selectedIndex]].id : nil
        entries = ScreenshotHistory.shared.entries
        applyFilter(resetScroll: !preserveScroll)
        if preserveScroll {
            selectedIndex = _filteredIndices.firstIndex { entries[$0].id == selectedID }
                ?? min(selectedIndex, max(0, _filteredIndices.count - 1))
        }
    }

    private var previewWindow: [String] = []
    private var fullPreviewStems: Set<String> = []
    private var waitingForPreviewStems: Set<String> = []

    private func loadVisiblePreviews() {
        let stride = Self.cardWidth + Self.cardGap
        let start = max(0, Int(scrollOffset / stride) - 2)
        let end = min(_filteredIndices.count, start + Int(ceil(bounds.width / stride)) + 6)
        let nearby = start < end ? _filteredIndices[start..<end].map { entries[$0] } : []
        let stems = nearby.map(\.fileStem)
        guard previewWindow != stems else { return }
        previewWindow = stems
        let retained = Set(stems)
        previews = previews.filter { retained.contains($0.key) }
        fullPreviewStems.formIntersection(retained)
        let history = ScreenshotHistory.shared
        let directory = history.historyDir
        for entry in nearby where !fullPreviewStems.contains(entry.fileStem) {
            if let image = HistoryPreview.cached(
                historyDir: directory, fileStem: entry.fileStem, fileExtension: entry.fileExtension
            ) {
                applyLoadedPreview(image, stem: entry.fileStem, isFull: true)
            }
        }
        let missing = nearby.filter { !fullPreviewStems.contains($0.fileStem) }
        let pending = missing.filter { history.pendingPNG(for: $0) != nil }
        let waitingStems = Set(pending.map(\.fileStem))
        let onDisk = missing.filter { !waitingStems.contains($0.fileStem) }
        let missingThumbnails = onDisk.filter { previews[$0.fileStem] == nil }

        for entry in pending where waitingForPreviewStems.insert(entry.fileStem).inserted {
            history.withFileURL(for: entry) { [weak self] url in
                guard let self else { return }
                self.waitingForPreviewStems.remove(entry.fileStem)
                guard url != nil, self.previewWindow.contains(entry.fileStem) else { return }
                Task.detached(priority: .userInitiated) { [weak self] in
                    guard let image = HistoryPreview.load(
                        historyDir: directory, fileStem: entry.fileStem, fileExtension: entry.fileExtension
                    ) else { return }
                    await self?.applyLoadedPreview(image, stem: entry.fileStem, isFull: true)
                }
            }
        }
        controller?.previewLoadTask?.cancel()
        guard !onDisk.isEmpty else {
            controller?.previewLoadTask = nil
            return
        }
        controller?.previewLoadTask = Task.detached(priority: .userInitiated) { [weak self] in
            // 先交付附近卡片的小图，再逐张解码较大的预览。
            for entry in missingThumbnails {
                guard !Task.isCancelled else { return }
                let thumbnail = ScreenshotHistory.loadThumbnailInBackground(historyDir: directory, fileStem: entry.fileStem)
                if let thumbnail {
                    await self?.applyLoadedPreview(thumbnail, stem: entry.fileStem, isFull: false)
                }
            }
            for entry in onDisk {
                guard !Task.isCancelled else { return }
                if let image = HistoryPreview.load(
                    historyDir: directory, fileStem: entry.fileStem, fileExtension: entry.fileExtension
                ) {
                    await self?.applyLoadedPreview(image, stem: entry.fileStem, isFull: true)
                }
            }
        }
    }

    private func applyLoadedPreview(_ image: NSImage, stem: String, isFull: Bool) {
        guard previewWindow.contains(stem), !Task.isCancelled else { return }
        if isFull { fullPreviewStems.insert(stem) }
        else if fullPreviewStems.contains(stem) { return }
        previews[stem] = image
        needsDisplay = true
    }

    private func applyFilter(resetScroll: Bool = true) {
        _filteredIndices = entries.enumerated().compactMap { (i, entry) in
            activeFilter.matches(entry) ? i : nil
        }
        layoutCards()
        scrollOffset = resetScroll ? 0 : min(scrollOffset, max(0, contentWidth - bounds.width))
        loadVisiblePreviews()
        needsDisplay = true
    }

    private func layoutCards() {
        let count = _filteredIndices.count
        contentWidth = CGFloat(count) * Self.cardWidth
            + CGFloat(max(count - 1, 0)) * Self.cardGap + Self.sidePadding * 2
        cardRects = (0..<count).map { i in
            let x = Self.sidePadding + CGFloat(i) * (Self.cardWidth + Self.cardGap)
            let y = Self.topBarHeight + 8
            return NSRect(x: x, y: y, width: Self.cardWidth, height: Self.cardHeight)
        }
    }

    // MARK: - Drawing

    override func draw(_ dirtyRect: NSRect) {
        let bg = NSColor(white: 0.10, alpha: 0.92)
        bg.setFill()
        let bgPath = NSBezierPath(roundedRect: bounds, xRadius: Self.cornerRadius, yRadius: Self.cornerRadius)
        bgPath.fill()

        // Subtle border
        NSColor.white.withAlphaComponent(0.08).setStroke()
        let borderPath = NSBezierPath(
            roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5),
            xRadius: Self.cornerRadius, yRadius: Self.cornerRadius)
        borderPath.lineWidth = 1
        borderPath.stroke()

        drawFilterTabs()

        guard let context = NSGraphicsContext.current else { return }

        if _filteredIndices.isEmpty {
            drawEmptyState()
            return
        }

        // Clip card area
        let cardClip = NSRect(x: 0, y: Self.topBarHeight,
                              width: bounds.width, height: bounds.height - Self.topBarHeight)
        context.saveGraphicsState()
        NSBezierPath(rect: cardClip).setClip()

        for (fi, globalIndex) in _filteredIndices.enumerated() {
            guard fi < cardRects.count else { continue }
            var rect = cardRects[fi]
            rect.origin.x -= scrollOffset

            guard rect.maxX > 0, rect.origin.x < bounds.width else { continue }

            let entry = entries[globalIndex]
            let isHovered = (fi == hoveredIndex)
            drawCard(entry: entry, rect: rect, isHovered: isHovered)
        }

        drawScrollFades(in: cardClip)
        context.restoreGraphicsState()
    }

    private func localizedFilterLabel(_ filter: HistoryFilter) -> String {
        switch filter {
        case .all: return L("All")
        case .screenshots: return L("Screenshots")
        case .gifs: return L("GIFs")
        }
    }

    private func drawFilterTabs() {
        let filters = HistoryFilter.allCases
        let tabFont = NSFont.systemFont(ofSize: 13, weight: .medium)
        let tabY: CGFloat = 13
        let tabH: CGFloat = 26
        let tabPadH: CGFloat = 16
        let tabGap: CGFloat = 6

        var tabWidths: [CGFloat] = []
        for filter in filters {
            let str = localizedFilterLabel(filter) as NSString
            let w = str.size(withAttributes: [.font: tabFont]).width + tabPadH * 2
            tabWidths.append(w)
        }
        let totalW = tabWidths.reduce(0, +) + CGFloat(filters.count - 1) * tabGap
        var x = bounds.midX - totalW / 2

        filterTabRects = []
        for (i, filter) in filters.enumerated() {
            let tabRect = NSRect(x: x, y: tabY, width: tabWidths[i], height: tabH)
            filterTabRects.append(tabRect)

            let isActive = filter == activeFilter
            if isActive {
                ToolbarLayout.accentColor.setFill()
            } else {
                NSColor.white.withAlphaComponent(0.10).setFill()
            }
            NSBezierPath(roundedRect: tabRect, xRadius: tabH / 2, yRadius: tabH / 2).fill()

            let textColor = isActive ? NSColor.white : NSColor.white.withAlphaComponent(0.55)
            let str = localizedFilterLabel(filter) as NSString
            let attrs: [NSAttributedString.Key: Any] = [
                .font: tabFont,
                .foregroundColor: textColor,
            ]
            let size = str.size(withAttributes: attrs)
            str.draw(at: NSPoint(x: tabRect.midX - size.width / 2,
                                 y: tabRect.midY - size.height / 2),
                     withAttributes: attrs)

            x += tabWidths[i] + tabGap
        }

        // Trash button (top-right)
        let trashSize: CGFloat = 22
        let trashRect = NSRect(
            x: bounds.maxX - Self.sidePadding - trashSize,
            y: tabY + (tabH - trashSize) / 2,
            width: trashSize, height: trashSize)
        trashButtonRect = trashRect
        drawTintedSymbol(
            "trash",
            accessibilityDescription: L("Clear History"),
            pointSize: 12,
            weight: .medium,
            color: NSColor.white.withAlphaComponent(0.45),
            in: trashRect
        )
    }

    private func drawCard(entry: HistoryEntry, rect: NSRect, isHovered: Bool) {
        let isSelected = (_filteredIndices.firstIndex(of: entries.firstIndex(where: { $0.id == entry.id }) ?? -1) == selectedIndex)

        // Card background
        let bgColor = isSelected
            ? NSColor.white.withAlphaComponent(0.18)
            : (isHovered ? NSColor.white.withAlphaComponent(0.12) : NSColor.white.withAlphaComponent(0.05))
        bgColor.setFill()
        NSBezierPath(roundedRect: rect, xRadius: 10, yRadius: 10).fill()

        // Hover/Selection border
        if isSelected {
            ToolbarLayout.accentColor.setStroke()
            let border = NSBezierPath(roundedRect: rect.insetBy(dx: 1.5, dy: 1.5), xRadius: 8, yRadius: 8)
            border.lineWidth = 2.5
            border.stroke()

            // Inner glow effect
            ToolbarLayout.accentColor.withAlphaComponent(0.15).setFill()
            border.fill()
        } else if isHovered {
            ToolbarLayout.accentColor.withAlphaComponent(0.7).setStroke()
            let border = NSBezierPath(roundedRect: rect.insetBy(dx: 1, dy: 1), xRadius: 9, yRadius: 9)
            border.lineWidth = 1.5
            border.stroke()
        }

        // Image area
        let imgPad: CGFloat = 8
        let labelH: CGFloat = 28
        let imgArea = NSRect(
            x: rect.minX + imgPad,
            y: rect.minY + imgPad,
            width: rect.width - imgPad * 2,
            height: rect.height - labelH - imgPad)

        if let img = previews[entry.fileStem] ?? ScreenshotHistory.shared.loadThumbnail(for: entry) {
            let aspect = img.size.width / max(img.size.height, 1)
            var drawRect: NSRect
            if aspect > imgArea.width / imgArea.height {
                let h = imgArea.width / aspect
                drawRect = NSRect(x: imgArea.minX, y: imgArea.midY - h / 2,
                                  width: imgArea.width, height: h)
            } else {
                let w = imgArea.height * aspect
                drawRect = NSRect(x: imgArea.midX - w / 2, y: imgArea.minY,
                                  width: w, height: imgArea.height)
            }

            let clipPath = NSBezierPath(roundedRect: drawRect, xRadius: 6, yRadius: 6)
            NSGraphicsContext.current?.saveGraphicsState()
            clipPath.setClip()
            img.draw(in: drawRect, from: .zero, operation: .sourceOver, fraction: 1.0,
                     respectFlipped: true,
                     hints: [.interpolation: NSNumber(value: NSImageInterpolation.high.rawValue)])
            NSGraphicsContext.current?.restoreGraphicsState()

            // Dim overlay + hint on hover
            if isHovered {
                NSColor.black.withAlphaComponent(0.35).setFill()
                clipPath.fill()

                // Hint text
                let hint = L("Click to copy · Drag to app") as NSString
                let hintAttrs: [NSAttributedString.Key: Any] = [
                    .font: NSFont.systemFont(ofSize: 10, weight: .semibold),
                    .foregroundColor: NSColor.white.withAlphaComponent(0.9),
                ]
                let hintSize = hint.size(withAttributes: hintAttrs)
                hint.draw(at: NSPoint(x: drawRect.midX - hintSize.width / 2,
                                      y: drawRect.midY - hintSize.height / 2),
                          withAttributes: hintAttrs)
            }
        } else {
            // Loading placeholder
            NSColor.white.withAlphaComponent(0.03).setFill()
            NSBezierPath(roundedRect: imgArea, xRadius: 6, yRadius: 6).fill()
        }

        // Label
        let labelStr = "\(entry.pixelWidth) x \(entry.pixelHeight)  ·  \(entry.timeAgoString)" as NSString
        let labelAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 11, weight: .medium),
            .foregroundColor: NSColor.white.withAlphaComponent(isHovered ? 0.85 : 0.45),
        ]
        let labelSize = labelStr.size(withAttributes: labelAttrs)
        labelStr.draw(
            at: NSPoint(x: rect.midX - labelSize.width / 2,
                        y: rect.maxY - labelH + (labelH - labelSize.height) / 2),
            withAttributes: labelAttrs)

        // Top-right quick edit button on hover
        if isHovered {
            let editRect = editButtonRect(for: rect)
            let bgPath = NSBezierPath(
                roundedRect: editRect,
                xRadius: Self.editButtonCornerRadius,
                yRadius: Self.editButtonCornerRadius
            )
            if isHoveringEditButton {
                ToolbarLayout.accentColor.setFill()
            } else {
                NSColor(white: 0.14, alpha: 0.82).setFill()
            }
            bgPath.fill()

            let borderPath = NSBezierPath(
                roundedRect: editRect.insetBy(dx: 0.375, dy: 0.375),
                xRadius: Self.editButtonCornerRadius,
                yRadius: Self.editButtonCornerRadius
            )
            NSColor.white.withAlphaComponent(isHoveringEditButton ? 0.30 : 0.16).setStroke()
            borderPath.lineWidth = 0.75
            borderPath.stroke()

            drawTintedSymbol(
                "square.and.pencil",
                accessibilityDescription: L("Open in Editor"),
                pointSize: 12,
                weight: .medium,
                color: isHoveringEditButton ? .white : NSColor.white.withAlphaComponent(0.90),
                in: editRect
            )
        }
    }

    private func drawScrollFades(in clipRect: NSRect) {
        let fadeWidth: CGFloat = 30

        if scrollOffset > 0 {
            let fadeRect = NSRect(x: 0, y: clipRect.minY,
                                 width: fadeWidth, height: clipRect.height)
            let gradient = NSGradient(
                starting: NSColor(white: 0.10, alpha: 0.92),
                ending: NSColor(white: 0.10, alpha: 0.0))
            gradient?.draw(in: fadeRect, angle: 0)
        }

        let maxScroll = max(contentWidth - bounds.width, 0)
        if scrollOffset < maxScroll {
            let fadeRect = NSRect(x: bounds.width - fadeWidth, y: clipRect.minY,
                                 width: fadeWidth, height: clipRect.height)
            let gradient = NSGradient(
                starting: NSColor(white: 0.10, alpha: 0.0),
                ending: NSColor(white: 0.10, alpha: 0.92))
            gradient?.draw(in: fadeRect, angle: 0)
        }
    }

    private func drawEmptyState() {
        let str = L("No captures yet") as NSString
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 14, weight: .medium),
            .foregroundColor: NSColor.white.withAlphaComponent(0.3),
        ]
        let size = str.size(withAttributes: attrs)
        str.draw(
            at: NSPoint(x: bounds.midX - size.width / 2,
                        y: bounds.midY - size.height / 2 + Self.topBarHeight / 2),
            withAttributes: attrs)
    }

    // MARK: - Scrolling

    override func scrollWheel(with event: NSEvent) {
        let maxScroll = max(contentWidth - bounds.width, 0)
        guard maxScroll > 0 else { return }

        var delta = event.scrollingDeltaX
        if abs(event.scrollingDeltaY) > abs(event.scrollingDeltaX) {
            delta = event.scrollingDeltaY
        }

        if event.hasPreciseScrollingDeltas {
            scrollOffset = max(0, min(maxScroll, scrollOffset - delta))
        } else {
            scrollOffset = max(0, min(maxScroll, scrollOffset - delta * 8))
        }
        loadVisiblePreviews()
        if let window {
            let point = convert(window.mouseLocationOutsideOfEventStream, from: nil)
            updateHoverState(at: point)
        }
        needsDisplay = true
    }

    // MARK: - Mouse

    private func updateHoverState(at point: NSPoint) {
        let newHovered = cardRects.indices.first(where: { i in
            guard let rect = cardRectInView(at: i) else { return false }
            return rect.contains(point)
        }) ?? -1

        let newHoveringEdit: Bool
        if newHovered >= 0, let cardRect = cardRectInView(at: newHovered) {
            newHoveringEdit = editButtonRect(for: cardRect).insetBy(dx: -2, dy: -2).contains(point)
        } else {
            newHoveringEdit = false
        }

        if newHovered != hoveredIndex || newHoveringEdit != isHoveringEditButton {
            hoveredIndex = newHovered
            isHoveringEditButton = newHoveringEdit
            if newHovered >= 0 {
                NSCursor.pointingHand.set()
            } else {
                NSCursor.arrow.set()
            }
            toolTip = newHoveringEdit ? L("Open in Editor") : nil
            needsDisplay = true
        }
    }

    override func mouseMoved(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        updateHoverState(at: point)
    }

    override func mouseExited(with event: NSEvent) {
        if hoveredIndex != -1 || isHoveringEditButton {
            hoveredIndex = -1
            isHoveringEditButton = false
            toolTip = nil
            NSCursor.arrow.set()
            needsDisplay = true
        }
    }

    // MARK: - NSDraggingSource

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        return context == .outsideApplication ? .copy : .copy
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        // Dismiss regardless of whether drop succeeded — panel is already hidden
        controller?.dismiss()
        isDragging = false
    }

    private func beginDragSession(filterIndex: Int, event: NSEvent) {
        guard filterIndex >= 0, filterIndex < _filteredIndices.count else { return }
        let globalIndex = _filteredIndices[filterIndex]
        let entry = entries[globalIndex]
        let history = ScreenshotHistory.shared
        guard history.isCurrent(entry) else { NSSound.beep(); return }
        let writer: NSPasteboardWriting
        if let pending = history.pendingPNG(for: entry) {
            writer = HistoryDragFilePromise.makeProvider(file: pending, filename: "\(entry.fileStem).png")
        } else if let url = history.fileURL(for: entry) {
            writer = url as NSURL
        } else {
            NSSound.beep()
            return
        }
        let dragItem = NSDraggingItem(pasteboardWriter: writer)

        // Use the preview as the drag image
        var cardRect = cardRects[filterIndex]
        cardRect.origin.x -= scrollOffset
        if let preview = previews[entry.fileStem] ?? history.loadThumbnail(for: entry) {
            dragItem.setDraggingFrame(cardRect, contents: preview)
        }

        // Hide the panel and backdrop so the drag can reach the target app
        // (our windows are above everything and would block drop targets otherwise)
        controller?.hideForDrag()

        beginDraggingSession(with: [dragItem], event: event, source: self)
    }

    // MARK: - Click / Drag

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        isDragging = false

        // Filter tabs — immediate action, no drag
        for (i, tabRect) in filterTabRects.enumerated() {
            if tabRect.contains(point) {
                let filters = HistoryFilter.allCases
                if i < filters.count {
                    activeFilter = filters[i]
                    hoveredIndex = -1
                    isHoveringEditButton = false
                    toolTip = nil
                    applyFilter()
                }
                mouseDownCardIndex = -1
                mouseDownEditCardIndex = -1
                return
            }
        }

        // Trash button — clear all history with confirmation
        if trashButtonRect.insetBy(dx: -4, dy: -4).contains(point) {
            controller?.confirmClearHistory()
            mouseDownCardIndex = -1
            mouseDownEditCardIndex = -1
            return
        }

        // Record for click/drag detection
        mouseDownPoint = point
        let hitCard = cardRects.indices.first(where: { i in
            guard let rect = cardRectInView(at: i) else { return false }
            return rect.contains(point)
        }) ?? -1

        if hitCard >= 0,
           let cardRect = cardRectInView(at: hitCard),
           editButtonRect(for: cardRect).insetBy(dx: -2, dy: -2).contains(point) {
            mouseDownEditCardIndex = hitCard
            mouseDownCardIndex = -1
            return
        }

        mouseDownEditCardIndex = -1
        mouseDownCardIndex = hitCard

        // If clicked outside any card, dismiss immediately
        if mouseDownCardIndex < 0 {
            controller?.dismiss()
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard mouseDownCardIndex >= 0, !isDragging else { return }
        let point = convert(event.locationInWindow, from: nil)
        let dx = point.x - mouseDownPoint.x
        let dy = point.y - mouseDownPoint.y
        if sqrt(dx * dx + dy * dy) >= Self.dragThreshold {
            isDragging = true
            beginDragSession(filterIndex: mouseDownCardIndex, event: event)
        }
    }

    override func mouseUp(with event: NSEvent) {
        if mouseDownEditCardIndex >= 0 {
            let editIndex = mouseDownEditCardIndex
            mouseDownEditCardIndex = -1
            mouseDownCardIndex = -1
            let point = convert(event.locationInWindow, from: nil)
            if editIndex < _filteredIndices.count,
               let cardRect = cardRectInView(at: editIndex),
               editButtonRect(for: cardRect).insetBy(dx: -2, dy: -2).contains(point) {
                let globalIndex = _filteredIndices[editIndex]
                controller?.openInEditor(index: globalIndex)
            }
            return
        }

        defer { mouseDownCardIndex = -1 }
        guard !isDragging, mouseDownCardIndex >= 0,
              mouseDownCardIndex < _filteredIndices.count else { return }

        // Click — copy to clipboard
        let globalIndex = _filteredIndices[mouseDownCardIndex]
        controller?.copyAndDismiss(index: globalIndex)
    }

    override func rightMouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)

        let clickedCard = cardRects.indices.first(where: { i in
            var rect = cardRects[i]
            rect.origin.x -= scrollOffset
            return rect.contains(point)
        }) ?? -1

        guard clickedCard >= 0, clickedCard < _filteredIndices.count else { return }
        let globalIndex = _filteredIndices[clickedCard]
        controller?.showContextMenu(for: globalIndex, at: point, in: self)
    }

    // MARK: - Keyboard

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { // ESC
            controller?.dismiss()
            return
        }

        switch event.keyCode {
        case 49: // Space - Quick Look
            if selectedIndex >= 0, selectedIndex < filteredCount {
                let globalIndex = filteredIndex(at: selectedIndex)
                controller?.quickLook(index: globalIndex)
            }
        case 123: // Left arrow
            if selectedIndex > 0 {
                selectedIndex -= 1
                scrollToCard(at: selectedIndex)
            }
        case 124: // Right arrow
            if selectedIndex < filteredCount - 1 {
                selectedIndex += 1
                scrollToCard(at: selectedIndex)
            }
        case 36, 76: // Return/Enter or Keypad Enter - copy and paste directly to cursor
            if selectedIndex >= 0, selectedIndex < filteredCount {
                let globalIndex = filteredIndex(at: selectedIndex)
                controller?.copyPasteAndDismiss(index: globalIndex)
            }
        default:
            super.keyDown(with: event)
        }
    }

    func updateLocalization() {
        // Reload entries with updated localization
        needsDisplay = true
    }
}
