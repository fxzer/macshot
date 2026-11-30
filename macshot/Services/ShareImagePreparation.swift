import AppKit

@MainActor
final class ShareImagePreparation {
    private nonisolated final class Request: @unchecked Sendable {
        let image: NSImage

        init(image: NSImage) {
            self.image = image
        }
    }

    private static let worker = DispatchQueue(label: "com.fxzer.macshot.share.preparation", qos: .userInitiated)
    private let queue: DispatchQueue
    private var request: Request?

    init(queue: DispatchQueue? = nil) {
        self.queue = queue ?? Self.worker
    }

    var isPreparing: Bool { request != nil }

    func start(_ image: NSImage, format: ImageEncoder.Format, completion: @escaping @MainActor (URL?, NSImage) -> Void) {
        guard request == nil else { return }
        let current = Request(image: image)
        request = current
        queue.async { [weak self, weak current] in
            guard current != nil else { return }
            let url: URL? = autoreleasepool {
                guard let image = current?.image,
                      let data = ImageEncoder.encode(image, as: format), current != nil else { return nil }
                return TemporaryFileManager.writeShareImageData(data, fileExtension: format.fileExtension)
            }
            DispatchQueue.main.async { [weak self, weak current] in
                guard let self, let current, self.request === current else {
                    if let url {
                        DispatchQueue.global(qos: .utility).async {
                            TemporaryFileManager.removeTemporaryFile(at: url)
                        }
                    }
                    return
                }
                self.request = nil
                completion(url, current.image)
            }
        }
    }

    func cancel() {
        request = nil
    }
}
