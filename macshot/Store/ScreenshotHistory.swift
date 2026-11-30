import Cocoa
import UniformTypeIdentifiers

struct HistoryEntry {
    let id: String           // UUID filename (without extension)
    let fileExtension: String // "png" or "jpg"
    let fileStem: String
    let timestamp: Date
    let pixelWidth: Int
    let pixelHeight: Int
    var hasAnnotations: Bool = false  // true if editable annotations are saved alongside
    var thumbnail: NSImage?  // lazily cached, tiny

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "MMM d, HH:mm"
        return f
    }()

    var timeAgoString: String {
        let seconds = Int(-timestamp.timeIntervalSinceNow)
        if seconds < 5 { return L("just now") }
        if seconds < 60 { return String(format: L("%ds ago"), seconds) }
        let minutes = seconds / 60
        if minutes < 60 { return String(format: L("%dm ago"), minutes) }
        let hours = minutes / 60
        if hours < 24 { return String(format: L("%dh ago"), hours) }
        return Self.dateFormatter.string(from: timestamp)
    }
}

@MainActor
final class ScreenshotHistory {
    static let shared = ScreenshotHistory()

    nonisolated let historyDir: URL
    private let indexFile: URL
    private let persistenceQueue: DispatchQueue
    private var fileWaiters: [String: [(URL?) -> Void]] = [:]

    private(set) var entries: [HistoryEntry] = []
    private var committed: [String: HistoryEntry] = [:]
    private var pending: [String: PendingCapture] = [:]
    private let thumbnails = NSCache<NSString, NSImage>()

    private struct IndexEntry: Codable {
        let id: String
        let fileExtension: String
        let fileStem: String?
        let timestamp: Date
        let pixelWidth: Int
        let pixelHeight: Int
        let hasAnnotations: Bool?

        init(_ entry: HistoryEntry) {
            id = entry.id
            fileExtension = entry.fileExtension
            fileStem = entry.fileStem
            timestamp = entry.timestamp
            pixelWidth = entry.pixelWidth
            pixelHeight = entry.pixelHeight
            hasAnnotations = entry.hasAnnotations ? true : nil
        }

        var entry: HistoryEntry {
            HistoryEntry(
                id: id, fileExtension: fileExtension, fileStem: fileStem ?? id,
                timestamp: timestamp, pixelWidth: pixelWidth, pixelHeight: pixelHeight,
                hasAnnotations: hasAnnotations ?? false
            )
        }
    }

    private struct PendingCapture {
        let entry: HistoryEntry
        let image: NSImage
        let rawImage: NSImage?
        let write: PendingWrite
    }

    private nonisolated final class PendingWrite: Sendable {
        let file: PendingPNG
        let thumbnail: CGImage?
        let raw: PendingPNG?
        let annotationData: Data?

        init(file: PendingPNG, thumbnail: CGImage?, raw: PendingPNG?, annotationData: Data?) {
            self.file = file
            self.thumbnail = thumbnail
            self.raw = raw
            self.annotationData = annotationData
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
         persistenceQueue: DispatchQueue = DispatchQueue(label: "com.fxzer.macshot.history.persistence", qos: .utility)
    ) {
        historyDir = directory
        self.persistenceQueue = persistenceQueue
        indexFile = directory.appendingPathComponent("index.json")
        thumbnails.countLimit = 32
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [
            .posixPermissions: 0o700
        ])
        loadIndex()
    }

    @discardableResult
    func add(image: NSImage, rawImage: NSImage? = nil, annotations: [Annotation]? = nil) -> String? {
        guard maxEntries > 0 else { return nil }
        let id = UUID().uuidString
        return persist(id: id, timestamp: Date(), image: image, rawImage: rawImage, annotations: annotations) ? id : nil
    }

    func updateEntry(id: String, compositedImage: NSImage, rawImage: NSImage?, annotations: [Annotation]?) {
        guard let entry = entries.first(where: { $0.id == id }) else { return }
        _ = persist(
            id: id, timestamp: entry.timestamp, image: compositedImage,
            rawImage: rawImage, annotations: annotations
        )
    }

    private func persist(
        id: String, timestamp: Date, image: NSImage, rawImage: NSImage?, annotations: [Annotation]?
    ) -> Bool {
        guard let main = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            reportPersistenceError()
            return false
        }

        let containsRedaction = annotations?.contains {
            $0.tool == .pixelate || $0.tool == .blur || $0.groupID != nil ||
                $0.tool == .filledRectangle || ($0.tool == .rectangle && $0.rectFillStyle != .stroke)
        } ?? false
        let keepsEditable = !containsRedaction || UserDefaults.standard.bool(forKey: "keepEditableRedactionHistory")
        let raw = keepsEditable ? rawImage?.cgImage(forProposedRect: nil, context: nil, hints: nil) : nil
        let annotationData = raw != nil ? annotations.flatMap(AnnotationSerializer.encode) : nil
        let editable = annotationData != nil && !(annotations?.isEmpty ?? true)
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
            raw: rawFile, annotationData: editable ? annotationData : nil
        )
        let previousPendingStem = pending[id]?.entry.fileStem
        let contents = PendingCapture(entry: entry, image: image, rawImage: editable ? rawImage : nil, write: write)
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
                    return true
                } catch {
                    return false
                }
            }
            DispatchQueue.main.async { [weak self] in
                self?.completeWrite(entry, written: written)
            }
        }
        if let previousPendingStem { notifyFileWaiters(for: previousPendingStem, url: nil) }
        return true
    }

    private func completeWrite(_ entry: HistoryEntry, written: Bool) {
        let id = entry.id
        defer {
            let url = committed[id]?.fileStem == entry.fileStem ? fileURL(for: entry) : nil
            notifyFileWaiters(for: entry.fileStem, url: url)
        }
        guard pending[id]?.entry.fileStem == entry.fileStem else {
            deleteFiles(entry)
            return
        }

        let old = committed[id]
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
            reportPersistenceError()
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
            reportPersistenceError()
            return
        }
        var removedPendingStems: [String] = []
        for id in ids {
            if let entry = committed.removeValue(forKey: id) { deleteFiles(entry) }
            if let snapshot = pending.removeValue(forKey: id) { removedPendingStems.append(snapshot.entry.fileStem) }
        }
        entries.removeAll { ids.contains($0.id) }
        for stem in removedPendingStems { notifyFileWaiters(for: stem, url: nil) }
    }

    func copyEntry(id: String, completion: ((Int?) -> Void)? = nil) {
        guard let entry = entries.first(where: { $0.id == id }) else { completion?(nil); return }
        let intent = PasteboardWriter.beginWrite()
        if let image = pending[id]?.image {
            ImageEncoder.copyToClipboard(image, intent: intent, completion: completion)
            return
        }

        let url = fileURL(for: entry)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let image = url.flatMap { NSImage(contentsOf: $0) }
            DispatchQueue.main.async { [weak self] in
                guard let image, self?.entries.contains(where: { $0.id == id }) == true else {
                    completion?(nil)
                    return
                }
                ImageEncoder.copyToClipboard(image, intent: intent, completion: completion)
            }
        }
    }

    func loadImage(for entry: HistoryEntry) -> NSImage? {
        pending[entry.id]?.image ?? fileURL(for: entry).flatMap { NSImage(contentsOf: $0) }
    }

    func fileURL(for entry: HistoryEntry) -> URL? {
        guard let stored = committed[entry.id] else { return nil }
        return historyDir.appendingPathComponent("\(stored.fileStem).\(stored.fileExtension)")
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

    func loadRawImage(for entry: HistoryEntry) -> NSImage? {
        if let snapshot = pending[entry.id] { return snapshot.rawImage }
        guard entry.hasAnnotations else { return nil }
        return NSImage(contentsOf: historyDir.appendingPathComponent("\(entry.fileStem)_raw.png"))
    }

    func loadAnnotations(for entry: HistoryEntry) -> [Annotation]? {
        if let snapshot = pending[entry.id] { return snapshot.write.annotationData.flatMap(AnnotationSerializer.decode) }
        guard entry.hasAnnotations,
              let data = try? Data(contentsOf: historyDir.appendingPathComponent("\(entry.fileStem)_annotations.json"))
        else { return nil }
        return AnnotationSerializer.decode(data)
    }

    func loadThumbnail(for entry: HistoryEntry) -> NSImage? {
        entry.thumbnail ?? thumbnails.object(forKey: entry.fileStem as NSString)
    }

    nonisolated static func loadThumbnailInBackground(historyDir: URL, fileStem: String) -> NSImage? {
        NSImage(contentsOf: historyDir.appendingPathComponent("\(fileStem)_thumb.png"))
    }

    nonisolated static func cachedPreview(historyDir: URL, fileStem: String, fileExtension: String) -> NSImage? {
        previewCache.lookup(historyDir.appendingPathComponent("\(fileStem).\(fileExtension)")).0
    }

    nonisolated static func loadPreviewInBackground(
        historyDir: URL, fileStem: String, fileExtension: String
    ) -> NSImage? {
        let url = historyDir.appendingPathComponent("\(fileStem).\(fileExtension)")
        let (cached, generation) = previewCache.lookup(url)
        if let cached { return cached }
        let previewURL = historyDir.appendingPathComponent("\(fileStem)_preview.png")
        if FileManager.default.fileExists(atPath: previewURL.path),
           let preview = NSImage(contentsOf: previewURL) { return preview }
        let options = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 360
        ] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let preview = CGImageSourceCreateThumbnailAtIndex(source, 0, options) else { return nil }
        let image = NSImage(cgImage: preview, size: NSSize(width: preview.width, height: preview.height))
        previewCache.insert(image, for: url, cost: preview.bytesPerRow * preview.height, generation: generation)
        return image
    }

    private nonisolated static let previewCache = PreviewCache()

    private nonisolated final class PreviewCache: @unchecked Sendable {
        private let images = NSCache<NSURL, NSImage>()
        private let lock = NSLock()
        private var generation: UInt64 = 0

        init() {
            images.countLimit = 48
            images.totalCostLimit = 12 * 1024 * 1024
        }

        func lookup(_ url: URL) -> (NSImage?, UInt64) {
            lock.withLock { (images.object(forKey: url as NSURL), generation) }
        }

        func insert(_ image: NSImage, for url: URL, cost: Int, generation: UInt64) {
            lock.withLock {
                guard generation == self.generation else { return }
                images.setObject(image, forKey: url as NSURL, cost: cost)
            }
        }

        func remove(_ url: URL) {
            lock.withLock {
                generation &+= 1
                images.removeObject(forKey: url as NSURL)
            }
        }
    }

    private func ordered(_ records: [String: HistoryEntry]) -> [HistoryEntry] {
        records.values.sorted { $0.timestamp > $1.timestamp }
    }

    private func saveIndex(_ records: [String: HistoryEntry]) -> Bool {
        do {
            let data = try JSONEncoder().encode(ordered(records).map(IndexEntry.init))
            try data.write(to: indexFile, options: .atomic)
            return true
        } catch {
            return false
        }
    }

    private func loadIndex() {
        guard let data = try? Data(contentsOf: indexFile),
              let index = try? JSONDecoder().decode([IndexEntry].self, from: data) else { return }
        for item in index { committed[item.id] = item.entry }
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
        Self.previewCache.remove(original)
        thumbnails.removeObject(forKey: stem as NSString)
        let names = [
            "\(stem).\(entry.fileExtension)", "\(stem)_thumb.png",
            "\(stem)_preview.png", "\(stem)_raw.png", "\(stem)_annotations.json"
        ]
        persistenceQueue.async {
            for name in names { try? FileManager.default.removeItem(at: dir.appendingPathComponent(name)) }
            // 淘汰在等待磁盘删除期间重新读取的预览。
            Self.previewCache.remove(original)
        }
    }

    private func reportPersistenceError() {
        NSLog("[MacShot] Could not persist screenshot history")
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
