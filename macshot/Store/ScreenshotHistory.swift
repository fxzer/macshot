import Cocoa
import UniformTypeIdentifiers

@MainActor
final class ScreenshotHistory {
    static let shared = ScreenshotHistory()
    static let didChangeNotification = Notification.Name("macshot.screenshotHistory.didChange")

    nonisolated let historyDir: URL
    private let indexFile: URL
    private let persistenceQueue: DispatchQueue
    private let writeBudget: HistoryWriteBudget
    private var fileWaiters: [String: [(URL?) -> Void]] = [:]

    var onAutomaticWriteFailure: ((WriteError) -> Void)?
    private var pendingChangeNotification = false
    private(set) var entries: [HistoryEntry] = [] {
        didSet {
            guard !pendingChangeNotification else { return }
            pendingChangeNotification = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.pendingChangeNotification = false
                NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
            }
        }
    }
    private var committed: [String: HistoryEntry] = [:]
    private var pending: [String: PendingCapture] = [:]
    private let thumbnails = NSCache<NSString, NSImage>()

    enum WriteError: Error {
        case disabled, busy, conflict, failed

        @MainActor var message: String {
            switch self {
            case .disabled: return L("Screenshot history is disabled.")
            case .busy: return L("Screenshot history is busy. Try again in a moment.")
            case .conflict: return L("This screenshot changed in history. Save a separate file to keep your edits.")
            case .failed: return L("Could not save screenshot history.")
            }
        }
    }

    typealias WriteCompletion = (Result<HistoryEntry, WriteError>) -> Void

    private struct PendingCapture {
        let entry: HistoryEntry
        let image: NSImage
        let rawImage: NSImage?
        let write: PendingWrite
        let completion: WriteCompletion?
    }

    private nonisolated final class PendingWrite: Sendable {
        let file: PendingPNG
        let thumbnail: CGImage?
        let raw: PendingPNG?
        let annotationData: Data?

        private let budget: HistoryWriteBudget
        private let cost: Int

        init(file: PendingPNG, thumbnail: CGImage?, raw: PendingPNG?, annotationData: Data?, budget: HistoryWriteBudget, cost: Int) {
            self.file = file
            self.thumbnail = thumbnail
            self.raw = raw
            self.annotationData = annotationData
            self.budget = budget
            self.cost = cost
        }

        deinit {
            budget.release(cost)
        }
    }

    nonisolated struct PendingPNG: Sendable {
        let image: CGImage
        let scale: CGFloat

        func write(to url: URL) throws {
            guard ScreenshotHistory.writePNG(image, to: url, scale: scale) else {
                throw CocoaError(.fileWriteUnknown)
            }
        }
    }

    var maxEntries: Int {
        let stored = UserDefaults.standard.object(forKey: "historySize") as? Int ?? 10
        return max(0, min(stored, 500))
    }

    init(directory: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("com.fxzer.macshot/history"),
         persistenceQueue: DispatchQueue = DispatchQueue(label: "com.fxzer.macshot.history.persistence", qos: .utility),
         maxPendingBytes: Int = 192 * 1024 * 1024
    ) {
        historyDir = directory
        self.persistenceQueue = persistenceQueue
        writeBudget = HistoryWriteBudget(limit: maxPendingBytes)
        indexFile = directory.appendingPathComponent("index.json")
        thumbnails.countLimit = 32
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [
            .posixPermissions: 0o700
        ])
        loadIndex()
    }

    @discardableResult
    func add(
        image: NSImage, rawImage: NSImage? = nil, annotations: [Annotation]? = nil,
        completion: WriteCompletion? = nil
    ) -> String? {
        guard maxEntries > 0 else {
            completion?(.failure(.disabled))
            return nil
        }
        let id = UUID().uuidString
        return persist(id: id, timestamp: Date(), image: image, rawImage: rawImage, annotations: annotations, completion: completion) ? id : nil
    }

    func entry(id: String) -> HistoryEntry? { entries.first { $0.id == id } }

    func updateEntry(
        _ entry: HistoryEntry, compositedImage: NSImage, rawImage: NSImage?, annotations: [Annotation]?,
        completion: WriteCompletion? = nil
    ) {
        guard isCurrent(entry) else {
            completion?(.failure(.conflict))
            return
        }
        _ = persist(
            id: entry.id, timestamp: entry.timestamp, image: compositedImage,
            rawImage: rawImage, annotations: annotations, completion: completion
        )
    }

    private func persist(
        id: String, timestamp: Date, image: NSImage, rawImage: NSImage?, annotations: [Annotation]?,
        completion: WriteCompletion?
    ) -> Bool {
        guard let main = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            reportWriteFailure(.failed, completion: completion)
            return false
        }

        let containsRedaction = annotations?.contains {
            $0.tool == .pixelate || $0.tool == .blur || $0.groupID != nil ||
                $0.tool == .filledRectangle || ($0.tool == .rectangle && $0.rectFillStyle != .stroke)
        } ?? false
        let keepsEditable = !containsRedaction || UserDefaults.standard.bool(forKey: "keepEditableRedactionHistory")
        let rawCandidate = keepsEditable ? rawImage?.cgImage(forProposedRect: nil, context: nil, hints: nil) : nil
        let annotationData = rawCandidate != nil ? annotations.flatMap(AnnotationSerializer.encode) : nil
        let editable = annotationData != nil && !(annotations?.isEmpty ?? true)
        let raw = editable ? rawCandidate : nil
        let cost = main.bytesPerRow * main.height + (raw.map { $0.bytesPerRow * $0.height } ?? 0)
        // 已开始编码的版本继续计入预算，直到后台释放最后一个引用。
        // 仅在真正写入原图时计入 raw 体积；队列空闲时允许单张大图写入，避免长图被永久误判为积压。
        guard writeBudget.reserve(cost) else {
            reportWriteFailure(.busy, completion: completion)
            return false
        }
        let thumb = ImageRasterizer.downscale(image, maxDimension: 36)
        let entry = HistoryEntry(
            id: id, fileExtension: "png", fileStem: "v-\(UUID().uuidString)",
            timestamp: timestamp, pixelWidth: main.width, pixelHeight: main.height,
            hasAnnotations: editable, thumbnail: thumb
        )
        let file = PendingPNG(image: main, scale: Self.storageScale(image, pixelWidth: main.width))
        let rawFile: PendingPNG? = if editable, let raw, let rawImage {
            PendingPNG(image: raw, scale: Self.storageScale(rawImage, pixelWidth: raw.width))
        } else {
            nil
        }
        let write = PendingWrite(
            file: file, thumbnail: thumb.cgImage(forProposedRect: nil, context: nil, hints: nil),
            raw: rawFile, annotationData: editable ? annotationData : nil, budget: writeBudget, cost: cost
        )
        let previous = pending[id]
        let contents = PendingCapture(entry: entry, image: image, rawImage: editable ? rawImage : nil, write: write, completion: completion)
        pending[id] = contents
        if let index = entries.firstIndex(where: { $0.id == id }) {
            entries[index] = entry
        } else {
            entries.insert(entry, at: 0)
        }

        let dir = historyDir
        let stem = entry.fileStem
        // 只有当前待写版本持有像素。排队时被删除或替换的版本直接跳过。
        persistenceQueue.async { [weak self, weak write] in
            guard let write else { return }
            let written = autoreleasepool {
                do {
                    try write.file.write(to: dir.appendingPathComponent("\(stem).png"))
                    if let thumbnail = write.thumbnail {
                        _ = Self.writePNG(thumbnail, to: dir.appendingPathComponent("\(stem)_thumb.png"))
                    }
                    if let raw = write.raw, let annotationData = write.annotationData {
                        try raw.write(to: dir.appendingPathComponent("\(stem)_raw.png"))
                        try annotationData.write(to: dir.appendingPathComponent("\(stem)_annotations.json"), options: .atomic)
                    }
                    HistoryPreview.storePreview(from: write.file.image, in: dir, stem: stem)
                    return true
                } catch {
                    return false
                }
            }
            DispatchQueue.main.async { [weak self] in
                self?.completeWrite(entry, written: written)
            }
        }
        if let previous {
            notifyFileWaiters(for: previous.entry.fileStem, url: nil)
            previous.completion?(.failure(.conflict))
        }
        return true
    }

    private func completeWrite(_ entry: HistoryEntry, written: Bool) {
        let id = entry.id
        defer {
            let url = committed[id]?.fileStem == entry.fileStem ? fileURL(for: entry) : nil
            notifyFileWaiters(for: entry.fileStem, url: url)
        }
        guard let snapshot = pending[id], snapshot.entry.fileStem == entry.fileStem else {
            deleteFiles(entry)
            return
        }

        let old = committed[id]
        var result: Result<HistoryEntry, WriteError> = .failure(.failed)
        defer { snapshot.completion?(result) }
        var updated = committed
        // 缓存仅保留近期小图，历史索引不持有每一项的缩略图。
        var indexed = entry
        indexed.thumbnail = nil
        updated[id] = indexed
        let limit = maxEntries
        let excess = limit > 0 ? Array(ordered(updated).dropFirst(limit)) : []
        for dropped in excess { updated.removeValue(forKey: dropped.id) }
        guard written, saveIndex(updated) else {
            pending.removeValue(forKey: id)
            if let index = entries.firstIndex(where: { $0.id == id }) {
                if let old { entries[index] = old }
                else { entries.remove(at: index) }
            }
            deleteFiles(entry)
            if snapshot.completion == nil { reportWriteFailure(.failed) }
            return
        }

        committed = updated
        pending.removeValue(forKey: id)
        if let thumb = entry.thumbnail { thumbnails.setObject(thumb, forKey: entry.fileStem as NSString) }
        if let index = entries.firstIndex(where: { $0.id == id }) { entries[index] = indexed }
        if let old { deleteFiles(old) }
        for dropped in excess {
            entries.removeAll { $0.id == dropped.id && pending[$0.id] == nil }
            deleteFiles(dropped)
        }
        if committed[id]?.fileStem == indexed.fileStem { result = .success(indexed) }
    }

    func pruneToMax() {
        let limit = maxEntries
        guard limit > 0 else { return }
        removeEntries(Set(ordered(committed).dropFirst(limit).map(\.id)))
    }

    func removeEntry(id: String) { removeEntries([id]) }

    func clear() { removeEntries(Set(entries.map(\.id))) }

    private func removeEntries(_ ids: Set<String>) {
        guard !ids.isEmpty else { return }
        let remaining = committed.filter { !ids.contains($0.key) }
        guard committed.count == remaining.count || saveIndex(remaining) else {
            reportWriteFailure(.failed)
            return
        }
        var removedPending: [PendingCapture] = []
        for id in ids {
            if let entry = committed.removeValue(forKey: id) { deleteFiles(entry) }
            if let snapshot = pending.removeValue(forKey: id) { removedPending.append(snapshot) }
        }
        entries.removeAll { ids.contains($0.id) }
        for item in removedPending {
            notifyFileWaiters(for: item.entry.fileStem, url: nil)
            item.completion?(.failure(.conflict))
        }
    }

    func isCurrent(_ entry: HistoryEntry) -> Bool {
        (pending[entry.id]?.entry.fileStem ?? committed[entry.id]?.fileStem) == entry.fileStem
    }

    func copyEntry(_ entry: HistoryEntry, completion: ((Int?) -> Void)? = nil) {
        guard isCurrent(entry) else { completion?(nil); return }
        let intent = PasteboardWriter.beginWrite()
        if let image = pending[entry.id]?.image {
            ImageEncoder.copyToClipboard(image, intent: intent, shouldWrite: { [weak self] in
                self?.isCurrent(entry) == true
            }, completion: completion)
            return
        }

        let url = fileURL(for: entry)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let image = url.flatMap { NSImage(contentsOf: $0) }
            DispatchQueue.main.async { [weak self] in
                guard let image, self?.isCurrent(entry) == true else {
                    completion?(nil)
                    return
                }
                ImageEncoder.copyToClipboard(image, intent: intent, shouldWrite: { [weak self] in
                    self?.isCurrent(entry) == true
                }, completion: completion)
            }
        }
    }

    func loadImage(for entry: HistoryEntry) -> NSImage? {
        guard isCurrent(entry) else { return nil }
        return pending[entry.id]?.image ?? fileURL(for: entry).flatMap { NSImage(contentsOf: $0) }
    }

    func fileURL(for entry: HistoryEntry) -> URL? {
        guard isCurrent(entry), committed[entry.id]?.fileStem == entry.fileStem else { return nil }
        return historyDir.appendingPathComponent("\(entry.fileStem).\(entry.fileExtension)")
    }

    /// 等待调用时选中的版本。写入失败、删除或被新版本取代时返回 nil。
    func withFileURL(for entry: HistoryEntry, completion: @escaping (URL?) -> Void) {
        if pending[entry.id]?.entry.fileStem == entry.fileStem {
            fileWaiters[entry.fileStem, default: []].append(completion)
        } else if committed[entry.id]?.fileStem == entry.fileStem {
            completion(fileURL(for: entry))
        } else {
            completion(nil)
        }
    }

    func pendingPNG(for entry: HistoryEntry) -> PendingPNG? {
        guard let capture = pending[entry.id], capture.entry.fileStem == entry.fileStem else { return nil }
        return capture.write.file
    }

    private func notifyFileWaiters(for stem: String, url: URL?) {
        let callbacks = fileWaiters.removeValue(forKey: stem) ?? []
        for callback in callbacks { callback(url) }
    }

    func loadEditorContent(for entry: HistoryEntry) -> (image: NSImage, annotations: [Annotation], isFlattened: Bool)? {
        guard isCurrent(entry) else { return nil }
        if entry.hasAnnotations {
            let snapshot = pending[entry.id]
            let stem = entry.fileStem
            let raw = snapshot?.rawImage ?? NSImage(contentsOf: historyDir.appendingPathComponent("\(stem)_raw.png"))
            let data = snapshot?.write.annotationData ?? (try? Data(contentsOf: historyDir.appendingPathComponent("\(stem)_annotations.json")))
            if let raw, let annotations = data.flatMap(AnnotationSerializer.decode) {
                return (raw, annotations, false)
            }
        }
        return loadImage(for: entry).map { ($0, [], true) }
    }

    func loadThumbnail(for entry: HistoryEntry) -> NSImage? {
        entry.thumbnail ?? thumbnails.object(forKey: entry.fileStem as NSString)
    }

    nonisolated static func loadThumbnailInBackground(historyDir: URL, fileStem: String) -> NSImage? {
        NSImage(contentsOf: historyDir.appendingPathComponent("\(fileStem)_thumb.png"))
    }

    private func ordered(_ records: [String: HistoryEntry]) -> [HistoryEntry] {
        records.values.sorted { $0.timestamp > $1.timestamp }
    }

    private func saveIndex(_ records: [String: HistoryEntry]) -> Bool {
        do {
            let data = try JSONEncoder().encode(ordered(records).map(HistoryEntry.IndexEntry.init))
            try data.write(to: indexFile, options: .atomic)
            return true
        } catch {
            return false
        }
    }

    private func loadIndex() {
        guard let data = try? Data(contentsOf: indexFile),
              let index = try? JSONDecoder().decode([HistoryEntry.IndexEntry].self, from: data) else { return }
        for entry in index.compactMap(\.entry) { committed[entry.id] = entry }
        entries = ordered(committed)

        let initial = entries
        let dir = historyDir
        let seenStems = Set(initial.map(\.fileStem))
        persistenceQueue.async { [weak self] in
            let missing = initial.filter {
                !FileManager.default.fileExists(atPath: dir.appendingPathComponent("\($0.fileStem).\($0.fileExtension)").path)
            }
            let recent = initial.prefix(15).compactMap { entry -> (String, NSImage)? in
                Self.loadThumbnailInBackground(historyDir: dir, fileStem: entry.fileStem).map { (entry.fileStem, $0) }
            }
            // 只清理由本版本管理、退出前还未写入索引的临时版本。
            let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
            for file in files where file.lastPathComponent.hasPrefix("v-") {
                let stem = String(file.lastPathComponent.prefix(38))
                if stem.count == 38, UUID(uuidString: String(stem.dropFirst(2))) != nil, !seenStems.contains(stem) {
                    try? FileManager.default.removeItem(at: file)
                }
            }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                for (stem, image) in recent { self.thumbnails.setObject(image, forKey: stem as NSString) }
                let missingIDs = Set(missing.compactMap { entry in
                    self.committed[entry.id]?.fileStem == entry.fileStem && self.pending[entry.id] == nil ? entry.id : nil
                })
                self.removeEntries(missingIDs)
                self.pruneToMax()
            }
        }
    }

    private func deleteFiles(_ entry: HistoryEntry) {
        let stem = entry.fileStem
        let dir = historyDir
        let original = dir.appendingPathComponent("\(stem).\(entry.fileExtension)")
        HistoryPreview.invalidate(original)
        thumbnails.removeObject(forKey: stem as NSString)
        let names = [
            "\(stem).\(entry.fileExtension)", "\(stem)_thumb.png",
            "\(stem)_preview.png", "\(stem)_raw.png", "\(stem)_annotations.json"
        ]
        persistenceQueue.async {
            for name in names { try? FileManager.default.removeItem(at: dir.appendingPathComponent(name)) }
            // 淘汰在等待磁盘删除期间重新读取的预览。
            HistoryPreview.invalidate(original)
        }
    }

    private func reportWriteFailure(_ error: WriteError, completion: WriteCompletion? = nil) {
        if let completion { completion(.failure(error)) }
        else { onAutomaticWriteFailure?(error) }
    }

    nonisolated private static func storageScale(_ image: NSImage, pixelWidth: Int) -> CGFloat {
        image.size.width > 0 ? max(1, CGFloat(pixelWidth) / image.size.width) : 1
    }

    nonisolated private static func writePNG(_ image: CGImage, to url: URL, scale: CGFloat = 1) -> Bool {
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
        else { return false }
        let dpi = scale * 72
        let properties = [kCGImagePropertyDPIWidth: dpi, kCGImagePropertyDPIHeight: dpi] as CFDictionary
        CGImageDestinationAddImage(destination, image, properties)
        return CGImageDestinationFinalize(destination)
    }
}

nonisolated final class HistoryWriteBudget: @unchecked Sendable {
    private let lock = NSLock()
    private let limit: Int
    private var used = 0

    init(limit: Int) { self.limit = limit }

    func reserve(_ bytes: Int) -> Bool {
        lock.withLock {
            // 队列完全空闲时允许单张合法大图（如超长滚动截图）通过，只对并发积压实施背压限制。
            guard used == 0 || bytes <= limit - used else { return false }
            used += bytes
            return true
        }
    }

    func release(_ bytes: Int) {
        lock.withLock { used = max(0, used - bytes) }
    }
}
