import Cocoa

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

extension HistoryEntry {
    struct IndexEntry: Codable {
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

        var entry: HistoryEntry? {
            let stem = fileStem ?? id
            guard [stem, fileExtension].allSatisfy({
                !$0.isEmpty && $0 != "." && $0 != ".." && !$0.contains("/") && !$0.contains("\0")
            }) else { return nil }
            return HistoryEntry(
                id: id, fileExtension: fileExtension, fileStem: stem,
                timestamp: timestamp, pixelWidth: pixelWidth, pixelHeight: pixelHeight,
                hasAnnotations: hasAnnotations ?? false
            )
        }
    }
}
