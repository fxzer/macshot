import Foundation
import AppKit
import Combine

enum UploadHistoryStore {

    private static let unifiedKey = "uploadHistory"
    private static let legacyImgbbKey = "imgbbUploads"
    private static let thumbnailQueue = DispatchQueue(label: "com.fxzer.macshot.upload-thumbnails", qos: .utility)

    // 保存上传历史，包含缩略图
    static func append(link: String, deleteURL: String = "", provider: String, thumbnail: NSImage? = nil) {
        var history = load()

        // 生成唯一 ID
        let id = UUID().uuidString

        // 保存缩略图到文件
        if let thumbnail = thumbnail {
            thumbnailQueue.async {
                saveThumbnail(id: id, image: thumbnail)
                DispatchQueue.main.async { shared.refresh() }
            }
        }

        history.append([
            "id": id,
            "provider": provider,
            "link": link,
            "deleteURL": deleteURL,
        ])

        // Cap retained entries. The entire array is loaded into memory at launch
        // (UserDefaults plist), so unbounded growth slows startup over months of use.
        let maxUploadHistory = 200
        if history.count > maxUploadHistory {
            // Drop oldest (history is appended at the tail).
            // Best-effort thumbnail cleanup for the dropped entries.
            let dropped = history.prefix(history.count - maxUploadHistory)
            for entry in dropped {
                if let oldID = entry["id"] {
                    thumbnailQueue.async { removeThumbnail(id: oldID) }
                }
            }
            history.removeFirst(history.count - maxUploadHistory)
        }

        UserDefaults.standard.set(history, forKey: unifiedKey)

        // 通知共享实例更新
        shared.refresh()
    }

    static func load() -> [[String: String]] {
        let defaults = UserDefaults.standard

        if let unifiedHistory = defaults.array(forKey: unifiedKey) as? [[String: String]] {
            return unifiedHistory
        }

        guard let legacyHistory = defaults.array(forKey: legacyImgbbKey) as? [[String: String]] else {
            return []
        }

        let migratedHistory = legacyHistory.map { item in
            var migratedItem = item
            if migratedItem["provider"]?.isEmpty ?? true {
                migratedItem["provider"] = "imgbb"
            }
            return migratedItem
        }

        defaults.set(migratedHistory, forKey: unifiedKey)
        return migratedHistory
    }

    // 保存缩略图到文件
    private static func saveThumbnail(id: String, image: NSImage) {
        let fileManager = FileManager.default
        guard let appSupportURL = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            return
        }

        let historyDir = appSupportURL.appendingPathComponent("com.fxzer.macshot/history")
        let thumbnailDir = historyDir.appendingPathComponent("thumbnails")

        // 确保目录存在
        try? fileManager.createDirectory(at: thumbnailDir, withIntermediateDirectories: true)

        // 保存缩略图（调整为合适的大小）
        let thumbnail = resizeImage(image: image, maxSize: NSSize(width: 100, height: 100))
        let thumbnailURL = thumbnailDir.appendingPathComponent("\(id).jpg")

        // JPEG-encode the thumbnail via cgImage(forProposedRect:) — avoids the
        // NSImage→TIFF→NSBitmapImageRep round-trip.
        guard let cgThumb = thumbnail.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let jpeg = ImageEncoder.encodeJPEG(cgThumb, quality: 0.8) else {
            return
        }

        try? jpeg.write(to: thumbnailURL)
    }

    // 调整图片大小
    private static func resizeImage(image: NSImage, maxSize: NSSize) -> NSImage {
        let originalSize = image.size
        let ratio = min(maxSize.width / originalSize.width, maxSize.height / originalSize.height)
        let newSize = NSSize(width: originalSize.width * ratio, height: originalSize.height * ratio)

        let resizedImage = NSImage(size: newSize)
        resizedImage.lockFocus()
        image.draw(in: NSRect(origin: .zero, size: newSize),
                   from: NSRect(origin: .zero, size: originalSize),
                   operation: .copy,
                   fraction: 1.0)
        resizedImage.unlockFocus()

        return resizedImage
    }

    // 根据 ID 获取缩略图 URL
    static func getThumbnailURL(id: String) -> URL? {
        let fileManager = FileManager.default
        guard let appSupportURL = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            return nil
        }

        let historyDir = appSupportURL.appendingPathComponent("com.fxzer.macshot/history")
        let thumbnailDir = historyDir.appendingPathComponent("thumbnails")
        let thumbnailURL = thumbnailDir.appendingPathComponent("\(id).jpg")

        guard fileManager.fileExists(atPath: thumbnailURL.path) else {
            return nil
        }

        return thumbnailURL
    }

    /// 删除指定 ID 的缩略图（如有）。用于裁剪历史时清理磁盘。
    private static func removeThumbnail(id: String) {
        guard let url = getThumbnailURL(id: id) else { return }
        try? FileManager.default.removeItem(at: url)
    }

    /// 共享实例，用于 SwiftUI 视图订阅更新
    static let shared = UploadHistoryModel()

    /// 清除指定服务商的上传历史
    static func clear(provider: String) {
        var history = load()
        let idsToRemove = history.filter { $0["provider"] == provider }.compactMap { $0["id"] }

        // 从历史记录中移除该服务商的条目
        history.removeAll { $0["provider"] == provider }
        UserDefaults.standard.set(history, forKey: unifiedKey)

        // 删除缩略图文件
        let fileManager = FileManager.default
        guard let appSupportURL = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            return
        }
        let thumbnailDir = appSupportURL.appendingPathComponent("com.fxzer.macshot/history/thumbnails")
        for id in idsToRemove {
            let thumbnailURL = thumbnailDir.appendingPathComponent("\(id).jpg")
            try? fileManager.removeItem(at: thumbnailURL)
        }

        // 通知共享实例更新
        shared.refresh()
    }
}

/// ObservableObject 包装器，提供响应式访问
class UploadHistoryModel: ObservableObject {
    @Published private(set) var history: [[String: String]] = []

    init() {
        refresh()
    }

    func refresh() {
        history = UploadHistoryStore.load()
    }

    func count(for provider: String) -> Int {
        history.filter { $0["provider"] == provider }.count
    }
}