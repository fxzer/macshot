import Cocoa

// 保留最新一帧作为尾部。只有找到可信接缝后，才提交上一帧的对应区域。
@MainActor
final class ScrollCaptureEngine {

    // MARK: - Public state

    private(set) var stripCount: Int = 0
    private(set) var stitchedPixelSize: CGSize = .zero
    // MARK: - Lifecycle state machine

    enum SessionState: Equatable {
        case idle
        case preparing
        case active
        case finishing
        case stopped
    }

    private(set) var sessionState: SessionState = .idle
    var isActive: Bool { sessionState == .active }
    enum CompletionNotice { case memoryLimit, stripUnavailable }
    private(set) var completionNotice: CompletionNotice?

    // MARK: - Callbacks

    var onStripAdded:  ((Int) -> Void)?
    var onSessionDone: ((NSImage?) -> Void)?
    var onAutoScrollStarted: (() -> Void)?
    var onPreviewUpdated: ((NSImage) -> Void)?

    // MARK: - Config

    var excludedWindowIDs: [CGWindowID] = []

    // MARK: - Settings

    private var autoScrollEnabled: Bool = false
    private var autoScrollSpeed: Int = 3
    private(set) var maxScrollHeight: Int = 30000
    private var constrainedByMemory = false
    private var frozenDetectionEnabled: Bool = true

    // MARK: - Private

    private let captureRect: NSRect
    private let screen: NSScreen
    private let backingScale: CGFloat

    // Dedicated serial queue for capture-and-compare (off main thread)
    private let captureQueue = DispatchQueue(label: "macshot.scrollcapture", qos: .userInitiated)

    private let previewQueue = DispatchQueue(label: "macshot.scrollcapture.preview", qos: .utility)
    private var lastFrame: ScrollCaptureAlignment.Frame?
    private var tailStart = 0
    private var committedRows = 0
    private var strips: [ScrollCaptureStrip] = []
    private nonisolated(unsafe) var finishTask: Task<Void, Never>?
    private var previewInProgress = false
    private var previewPending = false
    private var manualSettlement = ScrollCaptureSettlement()

    // Match tracking
    private var matchNotFoundCount: Int = 0
    private let maxMatchNotFound: Int = 8  // stop after 8 consecutive failures

    // Scroll monitors (for manual scroll).
    // `nonisolated(unsafe)`: written only on MainActor; deinit (last reference
    // release) is the only off-main access, and ARC guarantees no concurrent
    // writer at that point. Lets deinit tear down leaked monitors/tasks.
    private nonisolated(unsafe) var scrollMonitorGlobal: Any?
    private nonisolated(unsafe) var scrollMonitorLocal:  Any?

    /// Defensive cleanup if the engine is released without an explicit
    /// stopSession()/cancelSession() (e.g. overlay dismissed mid-capture).
    /// Without this, global NSEvent monitors leak (system resource) and the
    /// autoScrollTask keeps posting CGEvents to whatever is under the cursor.
    deinit {
        autoScrollTask?.cancel()
        settlementTimer?.invalidate()
        pendingCaptureTask?.cancel()
        finishTask?.cancel()
        if let m = scrollMonitorGlobal { NSEvent.removeMonitor(m) }
        if let m = scrollMonitorLocal { NSEvent.removeMonitor(m) }
    }

    // Auto-scroll.
    // `nonisolated(unsafe)` for the Task/Timer so deinit can cancel them.
    private(set) var autoScrollActive: Bool = false
    private nonisolated(unsafe) var autoScrollTask: Task<Void, Never>?

    // Manual scroll throttle
    private let manualCaptureInterval: TimeInterval = 0.055
    private var lastCaptureTime: TimeInterval = 0
    private nonisolated(unsafe) var pendingCaptureTask: Task<Void, Never>?
    private nonisolated(unsafe) var settlementTimer: Timer?
    private let settlementInterval: TimeInterval = 0.25

    // Guard: only one capture at a time
    private var isCapturing: Bool = false

    // Target app for scroll events
    private var targetAppPID: pid_t = 0

    // CGWindowList capture config
    private var captureRectCG: CGRect = .zero  // CG coordinates (top-left origin)

    // MARK: - Init

    init(captureRect: NSRect, screen: NSScreen) {
        self.captureRect = captureRect
        self.screen      = screen
        self.backingScale = screen.backingScaleFactor
    }

    // MARK: - Session

    func startSession() async {
        guard sessionState == .idle else { return }
        sessionState = .preparing

        let ud = UserDefaults.standard
        autoScrollEnabled = ud.object(forKey: "scrollAutoScrollEnabled") as? Bool ?? false
        autoScrollSpeed = ud.object(forKey: "scrollAutoScrollSpeed") as? Int ?? 3
        maxScrollHeight = ud.object(forKey: "scrollMaxHeight") as? Int ?? 30000
        frozenDetectionEnabled = ud.object(forKey: "scrollFrozenDetection") as? Bool ?? true

        // Convert AppKit coords to CG coords (top-left origin) for CGWindowListCreateImage
        let primaryScreenH = NSScreen.screens.first?.frame.height ?? screen.frame.height
        captureRectCG = CGRect(
            x: captureRect.origin.x,
            y: primaryScreenH - captureRect.maxY,
            width: captureRect.width,
            height: captureRect.height
        )

        // Find the target window and owning app under the capture region in a single IPC call
        targetAppPID = ScrollCaptureSource(rect: captureRectCG, excludedWindowIDs: excludedWindowIDs).targetAppPID()

        // Capture first settled frame
        guard let firstFrame = await captureSettledFrame() else {
            guard sessionState == .preparing else { return }
            sessionState = .stopped
            onSessionDone?(nil)
            return
        }

        // Abort if session was stopped or cancelled while settling the first frame
        guard sessionState == .preparing else {
            return
        }

        guard let sampledFrame = await sample(firstFrame), sessionState == .preparing else {
            if sessionState == .preparing {
                sessionState = .stopped
                onSessionDone?(nil)
            }
            return
        }
        let safeHeight = ScrollCaptureStrip.maximumHeight(width: firstFrame.width)
        constrainedByMemory = maxScrollHeight <= 0 || maxScrollHeight > safeHeight
        maxScrollHeight = constrainedByMemory ? safeHeight : maxScrollHeight

        lastFrame = sampledFrame
        sessionState = .active
        stripCount = 1
        stitchedPixelSize = CGSize(width: firstFrame.width, height: min(firstFrame.height, maxScrollHeight))
        schedulePreview()
        onStripAdded?(stripCount)

        if reachedHeightLimit {
            stopSession()
        } else if autoScrollEnabled {
            startAutoScroll()
        } else {
            startManualScrollMonitors()
        }
    }

    func stopSession() {
        guard sessionState == .preparing || isActive else { return }
        let wasPreparing = sessionState == .preparing
        if !autoScrollActive && !reachedHeightLimit && completionNotice == nil {
            manualSettlement.finishScrolling()
        } else {
            manualSettlement.cancel()
        }
        autoScrollActive = false
        stopAcceptingFrames()
        guard !wasPreparing else {
            sessionState = .stopped
            onSessionDone?(nil)
            return
        }

        sessionState = .finishing
        continueAfterFrame()
    }

    private func stopAcceptingFrames() {
        settlementTimer?.invalidate()
        settlementTimer = nil
        if let monitor = scrollMonitorGlobal { NSEvent.removeMonitor(monitor); scrollMonitorGlobal = nil }
        if let monitor = scrollMonitorLocal { NSEvent.removeMonitor(monitor); scrollMonitorLocal = nil }
    }

    private func continueAfterFrame() {
        guard canProcessAcceptedFrame, !isCapturing else { return }
        if !autoScrollActive && !reachedHeightLimit && manualSettlement.takeReadyFrame(isCapturing: isCapturing) {
            queueManualCapture(settled: true)
            return
        }
        guard sessionState == .finishing, finishTask == nil else { return }
        let parts = strips
        let size = stitchedPixelSize
        let tail = currentTail()
        if reachedHeightLimit && constrainedByMemory { completionNotice = .memoryLimit }
        finishTask = Task { [weak self] in
            guard let self else { return }
            let image = await render(parts, tail: tail, size: size, isPreview: false)
            guard sessionState == .finishing, !Task.isCancelled else { return }
            sessionState = .stopped
            strips.removeAll()
            lastFrame = nil
            let final = image.map {
                NSImage(cgImage: $0, size: CGSize(width: size.width / self.backingScale, height: size.height / self.backingScale))
            }
            onSessionDone?(final)
        }
    }

    func cancelSession() {
        guard sessionState != .stopped else { return }
        sessionState = .stopped
        autoScrollActive = false
        manualSettlement.cancel()
        stopAcceptingFrames()
        autoScrollTask?.cancel()
        pendingCaptureTask?.cancel()
        finishTask?.cancel()
        strips.removeAll()
        lastFrame = nil
    }

    private var reachedHeightLimit: Bool {
        maxScrollHeight > 0 && stitchedPixelSize.height >= CGFloat(maxScrollHeight)
    }

    private var canProcessAcceptedFrame: Bool { isActive || sessionState == .finishing }

    private func captureFrame() async -> CGImage? {
        let source = ScrollCaptureSource(rect: captureRectCG, excludedWindowIDs: excludedWindowIDs)
        return await withCheckedContinuation { continuation in
            captureQueue.async { continuation.resume(returning: source.capture()) }
        }
    }

    private func captureSettledFrame() async -> CGImage? {
        let preparing = sessionState == .preparing
        var previous: ScrollCaptureFrameSignature?
        var lastFrame: CGImage?
        var delay: UInt64 = 12_000_000
        for attempt in 0..<30 {
            if sessionState == .finishing && attempt >= 7 { break }
            guard !Task.isCancelled, (preparing ? sessionState == .preparing : canProcessAcceptedFrame) else { return nil }
            if let frame = await captureFrame() {
                lastFrame = frame
                let signature = await frameSignature(for: frame)
                if let signature, let previous, signature.isStable(comparedTo: previous) {
                    return frame
                }
                previous = signature
            }
            try? await Task.sleep(nanoseconds: delay)
            delay = min(delay * 3 / 2, 80_000_000)
        }
        // 初始图没有可配准的前帧，允许使用最后一张有效截图。
        return preparing ? lastFrame : nil
    }

    private func frameSignature(for image: CGImage) async -> ScrollCaptureFrameSignature? {
        await withCheckedContinuation { continuation in
            captureQueue.async { continuation.resume(returning: ScrollCaptureFrameSignature(image)) }
        }
    }

    // MARK: - Auto-scroll

    private func startAutoScroll() {
        autoScrollActive = true
        onAutoScrollStarted?()
        if targetAppPID != 0 {
            NSRunningApplication(processIdentifier: targetAppPID)?.activate(options: .activateIgnoringOtherApps)
        }

        let speeds = [0.18, 0.25, 0.34, 0.44]
        let fraction = speeds[min(max(1, autoScrollSpeed), speeds.count) - 1]
        let step = max(1, Int32(captureRect.height * fraction))

        autoScrollTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 150_000_000)
            guard let self, self.isActive, self.autoScrollActive, !Task.isCancelled else { return }
            await self.autoScrollLoop(step: step)
        }
    }

    private func autoScrollLoop(step: Int32) async {
        while isActive && autoScrollActive && !Task.isCancelled {
            guard !isCapturing else {
                try? await Task.sleep(nanoseconds: 10_000_000)
                continue
            }
            guard let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
                                      wheel1: -step, wheel2: 0, wheel3: 0) else {
                stopSession()
                return
            }
            event.location = CGPoint(x: captureRectCG.midX, y: captureRectCG.midY)
            event.post(tap: .cghidEventTap)

            isCapturing = true
            let success = await captureAndCompare()
            isCapturing = false
            continueAfterFrame()
            guard isActive, autoScrollActive, !Task.isCancelled else { return }

            matchNotFoundCount = success ? 0 : matchNotFoundCount + 1
            if matchNotFoundCount >= maxMatchNotFound {
                stopSession()
                return
            }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
    }

    private func captureAndCompare() async -> Bool {
        try? await Task.sleep(nanoseconds: 50_000_000)
        guard let currentFrame = await captureSettledFrame(), canProcessAcceptedFrame else { return false }
        return await matchAndAppend(currentFrame)
    }

    private func sample(_ image: CGImage) async -> ScrollCaptureAlignment.Frame? {
        await withCheckedContinuation { continuation in
            captureQueue.async { continuation.resume(returning: ScrollCaptureAlignment.Frame(image)) }
        }
    }

    private func matchAndAppend(_ image: CGImage) async -> Bool {
        guard canProcessAcceptedFrame, let previous = lastFrame else { return false }
        let keepingFrom = tailStart
        let remainingRows = maxScrollHeight > 0 ? max(0, maxScrollHeight - committedRows) : Int.max
        let excludeFixedEdges = frozenDetectionEnabled
        let useDisk = inMemoryBudgetExceeded(width: image.width, extraRows: image.height)
        let result: (ScrollCaptureAlignment.Frame, ScrollCaptureAlignment, Int, ScrollCaptureStrip?)? =
            await withCheckedContinuation { continuation in
                captureQueue.async {
                    guard let current = ScrollCaptureAlignment.Frame(image),
                          let alignment = ScrollCaptureAlignment.find(
                            previous: previous, current: current,
                            keepingFrom: keepingFrom, excludeFixedEdges: excludeFixedEdges
                          ) else {
                        continuation.resume(returning: nil)
                        return
                    }
                    let commitEnd = min(alignment.seam, keepingFrom + remainingRows)
                    let strip = commitEnd > keepingFrom
                        ? ScrollCaptureStrip.make(from: previous.image, rows: keepingFrom..<commitEnd, useDisk: useDisk)
                        : nil
                    continuation.resume(returning: (current, alignment, commitEnd, strip))
                }
            }
        guard canProcessAcceptedFrame, !Task.isCancelled, let (current, alignment, commitEnd, strip) = result else { return false }
        if commitEnd > keepingFrom {
            guard let strip else {
                completionNotice = .stripUnavailable
                if isActive { stopSession() }
                return false
            }
            strips.append(strip)
            committedRows += strip.newRows
        }

        lastFrame = current
        tailStart = alignment.seam - alignment.offset
        let targetHeight = committedRows + max(0, current.image.height - tailStart)
        stitchedPixelSize.height = CGFloat(maxScrollHeight > 0 ? min(maxScrollHeight, targetHeight) : targetHeight)
        stripCount += 1
        if isActive {
            schedulePreview()
            onStripAdded?(stripCount)
            if reachedHeightLimit { stopSession() }
        }
        return true
    }

    private func inMemoryBudgetExceeded(width: Int, extraRows: Int) -> Bool {
        committedRows + extraRows > ScrollCaptureStrip.inMemoryRows(width: width)
    }

    private func stopAutoScroll() {
        autoScrollActive = false
        autoScrollTask?.cancel()
        autoScrollTask = nil
    }

    func toggleAutoScroll() {
        guard isActive else { return }
        if autoScrollActive {
            stopAutoScroll()
            startManualScrollMonitors()
        } else {
            stopAcceptingFrames()
            manualSettlement.cancel()
            matchNotFoundCount = 0
            startAutoScroll()
        }
    }

    // MARK: - Manual scroll

    private func startManualScrollMonitors() {
        scrollMonitorGlobal = NSEvent.addGlobalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            self?.onManualScrollEvent(event)
        }
        scrollMonitorLocal = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            self?.onManualScrollEvent(event)
            return event
        }
    }

    private func onManualScrollEvent(_ event: NSEvent) {
        guard isActive, event.scrollingDeltaY != 0,
              let location = event.cgEvent?.location, captureRectCG.contains(location) else { return }

        settlementTimer?.invalidate()
        let generation = manualSettlement.schedule()
        let timer = Timer(timeInterval: settlementInterval, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isActive, !self.autoScrollActive else { return }
                self.manualSettlement.timerFired(for: generation)
                self.continueAfterFrame()
            }
        }
        settlementTimer = timer
        RunLoop.main.add(timer, forMode: .common)

        let now = ProcessInfo.processInfo.systemUptime
        guard !isCapturing, now - lastCaptureTime >= manualCaptureInterval else { return }
        lastCaptureTime = now
        queueManualCapture(settled: false)
    }

    private func queueManualCapture(settled: Bool) {
        guard !isCapturing else { return }
        isCapturing = true
        pendingCaptureTask = Task { [weak self] in
            guard let self else { return }
            if canProcessAcceptedFrame {
                if settled { _ = await captureAndCompare() }
                else if let frame = await captureFrame() { _ = await matchAndAppend(frame) }
            }
            pendingCaptureTask = nil
            isCapturing = false
            continueAfterFrame()
        }
    }

    // MARK: - Preview and output

    private func currentTail() -> CGImage? {
        guard let image = lastFrame?.image else { return nil }
        let rows = Int(stitchedPixelSize.height) - committedRows
        guard rows > 0 else { return nil }
        if tailStart == 0 && rows == image.height { return image }
        return image.cropping(to: CGRect(x: 0, y: tailStart, width: image.width, height: rows))
    }

    private func schedulePreview() {
        guard isActive, onPreviewUpdated != nil else { return }
        if previewInProgress {
            previewPending = true
            return
        }
        previewInProgress = true
        previewPending = false
        let parts = strips
        let size = stitchedPixelSize
        let tail = currentTail()
        Task { [weak self] in
            guard let self else { return }
            let image = await render(parts, tail: tail, size: size, isPreview: true)
            previewInProgress = false
            guard isActive else { return }
            if let image { onPreviewUpdated?(NSImage(cgImage: image, size: CGSize(width: image.width, height: image.height))) }
            if previewPending { schedulePreview() }
        }
    }

    private func render(_ strips: [ScrollCaptureStrip], tail: CGImage?, size: CGSize, isPreview: Bool) async -> CGImage? {
        guard !strips.isEmpty || tail != nil else { return nil }
        let queue = isPreview ? previewQueue : captureQueue
        return await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: ScrollCaptureStrip.render(strips, tail: tail, size: size, isPreview: isPreview)) }
        }
    }
}
