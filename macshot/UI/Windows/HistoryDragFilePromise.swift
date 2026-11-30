import AppKit
import UniformTypeIdentifiers

/// 允许仍在写入历史的截图立即开始拖动。接收端确认落点后才写入成品 PNG。
final class HistoryDragFilePromise: NSObject, NSFilePromiseProviderDelegate {
    private nonisolated let file: ScreenshotHistory.PendingPNG
    private let queue = OperationQueue()
    private let filename: String

    private init(file: ScreenshotHistory.PendingPNG, filename: String) {
        self.file = file
        self.filename = filename
        super.init()
        queue.qualityOfService = .userInitiated
    }

    static func makeProvider(file: ScreenshotHistory.PendingPNG, filename: String) -> NSFilePromiseProvider {
        let delegate = HistoryDragFilePromise(file: file, filename: filename)
        let provider = NSFilePromiseProvider(fileType: UTType.png.identifier, delegate: delegate)
        provider.userInfo = delegate // AppKit 仅弱持有 delegate。
        return provider
    }

    func filePromiseProvider(_ filePromiseProvider: NSFilePromiseProvider, fileNameForType fileType: String) -> String {
        filename
    }

    func operationQueue(for filePromiseProvider: NSFilePromiseProvider) -> OperationQueue { queue }

    nonisolated func filePromiseProvider(
        _ filePromiseProvider: NSFilePromiseProvider,
        writePromiseTo url: URL,
        completionHandler: @escaping (Error?) -> Void
    ) {
        do {
            try file.write(to: url)
            completionHandler(nil)
        } catch {
            completionHandler(error)
        }
    }
}
