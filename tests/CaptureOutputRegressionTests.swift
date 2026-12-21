import AppKit
import UniformTypeIdentifiers
import Vision

// 这组测试只替换外部依赖，直接执行生产代码中的落盘、历史和条带拼接实现。
func L(_ key: String) -> String { key }

enum ImageEncoder {
    enum Format { case png; var fileExtension: String { "png" } }
    static let format: Format = .png
    static func encode(_ image: NSImage, as format: Format) -> Data? {
        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        return NSBitmapImageRep(cgImage: cgImage).representation(using: .png, properties: [:])
    }
    static func copyToClipboard(_ image: NSImage, intent: PasteboardWriter.WriteIntent?, shouldWrite: (() -> Bool)? = nil, completion: ((Int?) -> Void)?) {
        completion?(nil)
    }
}

enum SaveDirectoryAccess {
    static func resolveForWriting() -> Result<URL, Error> { .failure(CocoaError(.fileNoSuchFile)) }
    static func stopAccessing(url: URL) {}
}

struct Annotation {
    enum Tool { case blur, pixelate, pencil, filledRectangle, rectangle }
    enum RectFillStyle { case stroke, fill, strokeAndFill }
    let tool: Tool
    var groupID: UUID?
    var rectFillStyle: RectFillStyle = .stroke
}

enum AnnotationSerializer {
    static func encode(_ annotations: [Annotation]) -> Data? { Data("[]".utf8) }
    static func decode(_ data: Data) -> [Annotation]? { [] }
}

private func makeImage(width: Int, height: Int, stripes: [CGColor]) -> CGImage {
    let context = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    for (index, color) in stripes.enumerated() {
        let y = height - (index + 1) * height / stripes.count
        let top = height - index * height / stripes.count
        context.setFillColor(color)
        context.fill(CGRect(x: 0, y: y, width: width, height: top - y))
    }
    return context.makeImage()!
}

@main
struct CaptureOutputRegressionTests {
    static func main() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("macshot-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try await testConcurrentSave(in: root.appendingPathComponent("save"))
        try await testHistoryTransactions(in: root.appendingPathComponent("history"))
        try await testPendingHistoryActions(in: root.appendingPathComponent("history-pending"))
        try await testHistoryVersionAndBudget(in: root.appendingPathComponent("history-version"))
        try await testSharePreparation()
        testOCRRecovery()
        try await testVisionCancellation()
        testManualSettlement()
        testStripRendering()
        ScrollCaptureAlignmentTests.run()
        testScrollFrameSignature()
    }

    private static func testConcurrentSave(in directory: URL) async throws {
        // Shell 脚本用进程参数提供固定模板，让所有请求竞争同名文件。
        precondition(TokenFilenameFormat.sharedFormat.serializedString == "same")

        let urls = try await withThrowingTaskGroup(of: URL.self) { group in
            for index in 0..<12 {
                group.addTask {
                    let cg = makeImage(width: 20 + index, height: 6, stripes: [CGColor(gray: 0.8, alpha: 1)])
                    return try ImageSaveService.save(NSImage(cgImage: cg, size: .zero), in: directory).get()
                }
            }
            var saved: [URL] = []
            for try await url in group { saved.append(url) }
            return saved
        }
        precondition(Set(urls).count == 12)
        precondition(Set(urls.map(\.lastPathComponent)).contains("same 12.png"))
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        precondition(files.count == 12)
        let widths = urls.compactMap { url in
            (try? Data(contentsOf: url)).flatMap { NSBitmapImageRep(data: $0)?.pixelsWide }
        }
        precondition(Set(widths) == Set(20..<32))
        print("并发保存：12 个结果、12 个文件，内容完整")
    }

    @MainActor
    private static func testHistoryTransactions(in directory: URL) async throws {
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let index = directory.appendingPathComponent("index.json")
        let missing = [["id": "missing", "fileExtension": "png", "timestamp": 1, "pixelWidth": 8, "pixelHeight": 8] as [String: Any]]
        try JSONSerialization.data(withJSONObject: missing).write(to: index)
        let history = ScreenshotHistory(directory: directory)
        let first = makeImage(width: 31, height: 12, stripes: [CGColor(gray: 0.4, alpha: 1)])
        let firstImage = NSImage(cgImage: first, size: .zero)
        let id = history.add(image: firstImage)!
        try await waitUntil {
            history.fileURL(for: history.entries.first(where: { $0.id == id })!) != nil &&
                history.entries.allSatisfy { $0.id != "missing" }
        }
        precondition(history.entries.map(\.id) == [id])
        let oldEntry = history.entries[0]
        let derivative = directory.appendingPathComponent("\(oldEntry.fileStem)_preview.png")
        try fm.removeItem(at: derivative)
        precondition(HistoryPreview.load(historyDir: directory, fileStem: oldEntry.fileStem, fileExtension: oldEntry.fileExtension) != nil)
        precondition(fm.fileExists(atPath: derivative.path), "首次打开旧条目应补写预览")


        let changed = makeImage(width: 17, height: 9, stripes: [CGColor(gray: 0.6, alpha: 1)])
        let changedImage = NSImage(cgImage: changed, size: .zero)
        let previousURL = history.fileURL(for: history.entries[0])!
        let savedIndex = try Data(contentsOf: index)
        try fm.removeItem(at: index)
        try fm.createDirectory(at: index, withIntermediateDirectories: false)
        history.updateEntry(history.entry(id: id)!, compositedImage: changedImage, rawImage: nil, annotations: nil)
        try await waitUntil { history.entries.first?.pixelWidth == 31 }
        precondition(fm.fileExists(atPath: previousURL.path))
        try fm.removeItem(at: index)
        try savedIndex.write(to: index)

        history.updateEntry(
            history.entry(id: id)!, compositedImage: changedImage, rawImage: firstImage,
            annotations: [Annotation(tool: .pixelate)]
        )
        try await waitUntil { history.fileURL(for: history.entries[0]) != previousURL }
        precondition(history.entries[0].pixelWidth == 17 && history.entries[0].pixelHeight == 9)
        precondition(!history.entries[0].hasAnnotations && history.loadEditorContent(for: history.entries[0])?.isFlattened == true)

        let queued = history.add(image: firstImage)!
        history.clear()
        try await waitUntil {
            ((try? fm.contentsOfDirectory(atPath: directory.path)) ?? []).allSatisfy { !$0.hasPrefix("v-") }
        }
        precondition(history.entries.isEmpty && !history.entries.contains(where: { $0.id == queued }))
        print("历史：保留新记录、提交失败回滚、更新尺寸、打码原图不落盘、清空不复活")
    }

    @MainActor
    private static func testPendingHistoryActions(in directory: URL) async throws {
        let queue = DispatchQueue(label: "test.history.disk")
        let history = ScreenshotHistory(directory: directory, persistenceQueue: queue)
        let source = makeImage(width: 37, height: 11, stripes: [CGColor(gray: 0.7, alpha: 1)])
        let image = NSImage(cgImage: source, size: .zero)

        let id: String
        let entry: HistoryEntry
        var previewResults: [URL?] = []
        do {
            queue.suspend()
            defer { queue.resume() }
            id = history.add(
                image: image, rawImage: image,
                annotations: [Annotation(tool: .rectangle, rectFillStyle: .fill)]
            )!
            entry = history.entries[0]
            precondition(entry.id == id && history.fileURL(for: entry) == nil)
            precondition(!entry.hasAnnotations)
            history.withFileURL(for: entry) { previewResults.append($0) }
            precondition(previewResults.isEmpty)

            let file = history.pendingPNG(for: entry)!
            let promisedName = "\(entry.fileStem).png"
            let promise = HistoryDragFilePromise.makeProvider(file: file, filename: promisedName)
            let delegate = promise.delegate!
            precondition(delegate.filePromiseProvider(promise, fileNameForType: UTType.png.identifier) == promisedName)
            let output = directory.appendingPathComponent("promised.png")
            let result = await withCheckedContinuation { continuation in
                delegate.filePromiseProvider(promise, writePromiseTo: output) { error in
                    continuation.resume(returning: error)
                }
            }
            precondition(result == nil)
            let data = try Data(contentsOf: output)
            precondition(NSBitmapImageRep(data: data)?.pixelsWide == 37)
        }
        try await waitUntil { previewResults.count == 1 }
        precondition(previewResults[0] == history.fileURL(for: history.entries[0]))
        let stored = try Data(contentsOf: previewResults[0]!)
        precondition(NSBitmapImageRep(data: stored)?.pixelsWide == 37)
        let thumb = ScreenshotHistory.loadThumbnailInBackground(historyDir: directory, fileStem: entry.fileStem)
        precondition(thumb != nil)
        let preview = HistoryPreview.load(historyDir: directory, fileStem: entry.fileStem, fileExtension: "png")
        precondition(preview != nil)
        precondition(HistoryPreview.load(
            historyDir: directory, fileStem: entry.fileStem, fileExtension: "png"
        ) === preview)
        precondition(!FileManager.default.fileExists(atPath: directory.appendingPathComponent("\(entry.fileStem)_raw.png").path))

        // 删除、替换和落盘失败都要结束已排队的预览，不能打开错误版本。
        do {
            queue.suspend()
            defer { queue.resume() }
            weak var stalePixels: CGImage?
            autoreleasepool {
                let pixels = makeImage(width: 48, height: 18, stripes: [CGColor(gray: 0.2, alpha: 1)])
                history.updateEntry(
                    history.entry(id: id)!, compositedImage: NSImage(cgImage: pixels, size: .zero), rawImage: nil, annotations: nil
                )
                stalePixels = history.pendingPNG(for: history.entries[0])?.image
            }
            precondition(stalePixels != nil)
            let stale = history.entries[0]
            var staleResults: [URL?] = []
            history.withFileURL(for: stale) { staleResults.append($0) }
            history.updateEntry(history.entry(id: id)!, compositedImage: image, rawImage: nil, annotations: nil)
            precondition(staleResults.count == 1 && staleResults[0] == nil)
            precondition(stalePixels == nil, "被覆盖的待写任务不应继续持有旧像素")
            let latest = history.entries[0]
            var removedResults: [URL?] = []
            history.withFileURL(for: latest) { removedResults.append($0) }
            history.removeEntry(id: id)
            precondition(removedResults.count == 1 && removedResults[0] == nil)
            precondition(HistoryPreview.cached(
                historyDir: directory, fileStem: entry.fileStem, fileExtension: "png"
            ) == nil)
        }
        await withCheckedContinuation { continuation in queue.async { continuation.resume() } }
        precondition(HistoryPreview.load(
            historyDir: directory, fileStem: entry.fileStem, fileExtension: "png"
        ) == nil, "删除历史后不应命中预览缓存")

        let index = directory.appendingPathComponent("index.json")
        try FileManager.default.removeItem(at: index)
        try FileManager.default.createDirectory(at: index, withIntermediateDirectories: false)
        _ = history.add(image: image)
        var failedResults: [URL?] = []
        history.withFileURL(for: history.entries[0]) { failedResults.append($0) }
        try await waitUntil { failedResults.count == 1 }
        precondition(failedResults[0] == nil && history.entries.isEmpty)
        print("历史未写盘：Quick Look 延后、拖拽 PNG 可交付、删除与失败不会打开错误版本、旧卡片小图可读、填充矩形不保留原图")
        print("历史性能：队列阻塞时覆盖立即释放旧像素，重复访问命中预览，删除时淘汰预览")
    }

    @MainActor
    private static func testHistoryVersionAndBudget(in directory: URL) async throws {
        let queue = DispatchQueue(label: "test.history.budget")
        let firstPixels = makeImage(width: 80, height: 40, stripes: [CGColor(gray: 0.2, alpha: 1)])
        let nextPixels = makeImage(width: 100, height: 40, stripes: [CGColor(gray: 0.8, alpha: 1)])
        let first = NSImage(cgImage: firstPixels, size: .zero)
        let next = NSImage(cgImage: nextPixels, size: .zero)
        let budget = firstPixels.bytesPerRow * firstPixels.height + nextPixels.bytesPerRow * nextPixels.height
        let history = ScreenshotHistory(directory: directory, persistenceQueue: queue, maxPendingBytes: budget)
        var confirmed: HistoryEntry?
        var old: HistoryEntry?
        var latest: HistoryEntry?
        do {
            queue.suspend()
            defer { queue.resume() }
            let id = history.add(image: first)!
            let initial = history.entry(id: id)!
            old = initial
            var refused = false
            history.updateEntry(initial, compositedImage: next, rawImage: nil, annotations: nil) {
                confirmed = try? $0.get()
            }
            let updated = history.entry(id: id)!
            latest = updated
            precondition(updated.pixelWidth == 100 && confirmed == nil)
            precondition(history.loadImage(for: initial) == nil && history.loadEditorContent(for: initial) == nil)
            history.updateEntry(initial, compositedImage: first, rawImage: nil, annotations: nil) {
                if case .failure(.conflict) = $0 { refused = true }
            }
            precondition(refused && history.entry(id: id)?.fileStem == updated.fileStem)
            precondition(history.add(image: first) != nil)
            var full = false
            precondition(history.add(image: first) {
                if case .failure(.busy) = $0 { full = true }
            } == nil)
            precondition(full)
        }
        try await waitUntil { confirmed != nil }
        let committed = confirmed!
        precondition(committed.fileStem == latest?.fileStem && history.fileURL(for: old!) == nil)
        let derivative = directory.appendingPathComponent("\(committed.fileStem)_preview.png")
        precondition(FileManager.default.fileExists(atPath: derivative.path))
        let preview = HistoryPreview.load(historyDir: directory, fileStem: committed.fileStem, fileExtension: "png")
        precondition(preview?.size.width == 100)

        // 空闲队列必须放行单张超出总预算的大图（如超长滚动截图），不能永久报 .busy。
        let oversizedPixels = makeImage(width: 240, height: 120, stripes: [CGColor(gray: 0.5, alpha: 1)])
        precondition(oversizedPixels.bytesPerRow * oversizedPixels.height > budget)
        let oversized = NSImage(cgImage: oversizedPixels, size: .zero)
        var oversizedResult: Result<HistoryEntry, ScreenshotHistory.WriteError>?
        precondition(history.add(image: oversized) { oversizedResult = $0 } != nil,
                     "空闲队列应允许单张超大截图进入待写队列")
        try await waitUntil { oversizedResult != nil }
        if case .success(let savedOversized) = oversizedResult {
            precondition(savedOversized.pixelWidth == 240 && savedOversized.pixelHeight == 120)
        } else {
            preconditionFailure("空闲队列超大截图写盘应成功")
        }

        // 无标注但传入 rawImage（不可编辑路径）不得重复计费导致误拒。
        let tightBudget = firstPixels.bytesPerRow * firstPixels.height + nextPixels.bytesPerRow * nextPixels.height
        let nonEditableHistory = ScreenshotHistory(
            directory: directory.appendingPathComponent("non-editable-budget"),
            persistenceQueue: queue,
            maxPendingBytes: tightBudget
        )
        do {
            queue.suspend()
            defer { queue.resume() }
            precondition(nonEditableHistory.add(image: first, rawImage: first, annotations: []) != nil)
            precondition(nonEditableHistory.add(image: next, rawImage: next, annotations: []) != nil,
                         "空标注不会落盘 rawImage，不应把 raw 计入写入预算")
        }
        await withCheckedContinuation { continuation in queue.async { continuation.resume() } }
        print("历史版本与预算：过期读写被拒绝、异步提交确认、空闲超大放行、无标注不重复计费、暂停队列限流、写盘生成预览")
    }

    @MainActor
    private static func testSharePreparation() async throws {
        let queue = DispatchQueue(label: "test.share.prepare")
        let share = ShareImagePreparation(queue: queue)
        let source = makeImage(width: 51, height: 27, stripes: [CGColor(gray: 0.5, alpha: 1)])
        let image = NSImage(cgImage: source, size: .zero)
        let folder = FileManager.default.temporaryDirectory
        let before = try FileManager.default.contentsOfDirectory(atPath: folder.path)

        queue.suspend()
        share.start(image, format: .png) { _, _ in preconditionFailure("取消排队不应回调") }
        precondition(share.isPreparing)
        share.cancel()
        queue.resume()
        queue.sync {}
        let afterQueuedCancel = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        precondition(Set(afterQueuedCancel) == Set(before))

        share.start(image, format: .png) { _, _ in preconditionFailure("取消已写盘的请求不应回调") }
        share.start(image, format: .png) { _, _ in preconditionFailure("正在准备时不应加入重复请求") }
        queue.sync {}
        let files = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        let written = Set(files).subtracting(before)
        precondition(written.count == 1)
        let canceledURL = folder.appendingPathComponent(written.first!)
        share.cancel()
        try await waitUntil { !FileManager.default.fileExists(atPath: canceledURL.path) }

        let url = await withCheckedContinuation { continuation in
            share.start(image, format: .png) { url, returnedImage in
                precondition(Thread.isMainThread && image === returnedImage && !share.isPreparing)
                continuation.resume(returning: url)
            }
            precondition(share.isPreparing)
        }!
        defer { TemporaryFileManager.removeTemporaryFile(at: url) }
        precondition(url.pathExtension == "png")
        let encoded = NSBitmapImageRep(data: try Data(contentsOf: url))
        precondition(encoded?.pixelsWide == 51 && encoded?.pixelsHigh == 27)
        print("分享：主线程接收完整 PNG，重复请求忽略，取消排队不写盘，取消已写盘请求会清理临时文件")
    }

    private static func testOCRRecovery() {
        let readerError = NSError(domain: "TextRecognition.CRImageReaderError", code: 1)
        let timeout = VisionOCR.RecognitionTimeoutError(seconds: 5)
        for failure in [readerError as Error, timeout] {
            var attempts: [VNRecognizeTextRequest] = []
            var outputs: [String] = []
            VisionOCR.recognizeWithFallback(level: .accurate, timeout: 20, recognize: { request, limit, finish in
                precondition(request.recognitionLevel == .accurate)
                precondition(!request.automaticallyDetectsLanguage)
                attempts.append(request)
                if attempts.count == 1 {
                    precondition(limit == 5 && request.usesLanguageCorrection)
                    finish(.failure(failure))
                } else {
                    precondition(limit > 0 && limit <= 20 && !request.usesLanguageCorrection)
                    precondition(request !== attempts[0])
                    if VNRecognizeTextRequest.supportedRevisions.contains(2) {
                        precondition(request.revision == 2)
                    }
                    finish(.success("截图 MacShot"))
                }
            }) { result in
                outputs.append(try! result.get())
            }
            precondition(attempts.count == 2 && outputs == ["截图 MacShot"])
        }

        var attempts = 0
        VisionOCR.recognizeWithFallback(level: .accurate, timeout: 20, recognize: { _, _, finish in
            attempts += 1
            finish(.success(""))
        }) { result in
            precondition((try? result.get()) == "")
        }
        precondition(attempts == 1, "空白选区不应重试")

        var completions = 0
        attempts = 0
        VisionOCR.recognizeWithFallback(level: .accurate, timeout: 20, recognize: { _, limit, finish in
            attempts += 1
            finish(.failure(VisionOCR.RecognitionTimeoutError(seconds: limit)))
        }) { result in
            guard case .failure(let error as VisionOCR.RecognitionTimeoutError) = result else {
                preconditionFailure("连续超时应返回超时错误")
            }
            precondition(error.seconds == 20)
            completions += 1
        }
        precondition(attempts == 2 && completions == 1)
        print("OCR：系统读图错误和超时仅重试一次，空结果不重试，连续超时只报告一次总时限")
    }

    @MainActor
    private static func testVisionCancellation() async throws {
        let worker = DispatchQueue(label: "test.vision.cancel")
        worker.suspend()
        let source = makeImage(width: 24, height: 24, stripes: [CGColor(gray: 0.5, alpha: 1)])
        var cancelledResults = 0
        let cancel = VisionOCR.perform(VNDetectFaceRectanglesRequest(), on: source, timeout: 0.03, queue: worker) { _ in
            cancelledResults += 1
        }
        cancel()
        cancel()

        var timeoutResults = 0
        VisionOCR.perform(VNDetectFaceRectanglesRequest(), on: source, timeout: 0.03, queue: worker) { result in
            guard case .failure(let error) = result, error is VisionOCR.RecognitionTimeoutError else {
                preconditionFailure("识别超时应当返回明确错误")
            }
            timeoutResults += 1
        }
        do {
            try await waitUntil { timeoutResults == 1 }
        } catch {
            worker.resume()
            throw error
        }
        worker.resume()
        await withCheckedContinuation { continuation in
            worker.async { continuation.resume() }
        }
        try await Task.sleep(nanoseconds: 50_000_000)
        precondition(cancelledResults == 0 && timeoutResults == 1)
        print("Vision：已取消的排队请求不回调，超时只回调一次")
    }

    private static func testManualSettlement() {
        var state = ScrollCaptureSettlement()
        let first = state.schedule()
        state.timerFired(for: first)
        precondition(!state.takeReadyFrame(isCapturing: true), "快速抓帧仍占用时禁止重复抓帧")
        precondition(state.takeReadyFrame(isCapturing: false), "快速抓帧完成后应补跑停稳帧")
        precondition(!state.takeReadyFrame(isCapturing: false), "停稳帧只消费一次")

        let old = state.schedule()
        let last = state.schedule()
        state.timerFired(for: old)
        precondition(!state.takeReadyFrame(isCapturing: false), "旧定时器不能触发新手势的末帧")
        state.finishScrolling()
        precondition(!state.takeReadyFrame(isCapturing: true))
        precondition(state.takeReadyFrame(isCapturing: false), "提前完成时必须等待已接收帧，再补最后一帧")
        state.timerFired(for: last)
        precondition(!state.takeReadyFrame(isCapturing: false), "完成后的旧定时器不能重复抓帧")

        let cancelled = state.schedule()
        state.cancel()
        state.timerFired(for: cancelled)
        state.finishScrolling()
        precondition(!state.takeReadyFrame(isCapturing: false), "切换自动滚动或取消须丢弃停稳任务")
        print("停滚状态：在途竞争、提前完成、重复计时器、取消均通过")
    }

    @MainActor
    private static func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<300 {
            if condition() { return }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        throw CocoaError(.fileReadUnknown)
    }

    private static func testStripRendering() {
        let red = CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)
        let green = CGColor(srgbRed: 0, green: 1, blue: 0, alpha: 1)
        let blue = CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1)
        let firstFrame = makeImage(width: 40, height: 20, stripes: [red, green])
        let shifted = makeImage(width: 40, height: 20, stripes: [green, blue])
        let first = ScrollCaptureStrip.make(from: firstFrame, rows: 0..<20)!
        let tail = shifted.cropping(to: CGRect(x: 0, y: 10, width: 40, height: 6))!
        let size = CGSize(width: 40, height: 26)
        let result = ScrollCaptureStrip.render([first], tail: tail, size: size, isPreview: false)!
        let bitmap = NSBitmapImageRep(cgImage: result)
        func stripFiles() -> Set<String> {
            let names = try! FileManager.default.contentsOfDirectory(atPath: NSTemporaryDirectory())
            return Set(names.filter { $0.hasPrefix("macshot_scroll_") })
        }
        let filesBefore = stripFiles()
        autoreleasepool {
            let disk = ScrollCaptureStrip.make(from: firstFrame, rows: 0..<20, useDisk: true)!
            let diskResult = ScrollCaptureStrip.render([disk], tail: tail, size: size, isPreview: false)!
            let diskBitmap = NSBitmapImageRep(cgImage: diskResult)
            for y in 0..<diskResult.height {
                for x in 0..<diskResult.width {
                    precondition(bitmap.colorAt(x: x, y: y) == diskBitmap.colorAt(x: x, y: y))
                }
            }
        }
        precondition(stripFiles() == filesBefore)
        precondition(result.height == 26)
        for (y, channel) in [(3, 0), (13, 1), (24, 2)] {
            var pixel = [0, 0, 0, 0]
            bitmap.getPixel(&pixel, atX: 20, y: y)
            precondition(pixel[channel] > 245 && pixel[3] == 255, "拼接条带顺序错误，像素 \(pixel)")
        }

        let edgeRendered = ScrollCaptureStrip.render(
            [first], tail: shifted, size: CGSize(width: 40, height: 40), isPreview: false
        )!
        let edgeBitmap = NSBitmapImageRep(cgImage: edgeRendered)
        var topGreen = [0, 0, 0, 0]
        edgeBitmap.getPixel(&topGreen, atX: 20, y: 20)
        precondition(topGreen[1] > 245 && topGreen[0] < 10 && topGreen[2] < 10,
                     "条带接缝处不应触发重采样，像素 \(topGreen)")

        // 条带高度刚好触达上限且无剩余尾部时，render(tail: nil) 必须正常输出完整图像。
        let cappedResult = ScrollCaptureStrip.render(
            [first], tail: nil, size: CGSize(width: 40, height: 20), isPreview: false
        )
        precondition(cappedResult != nil && cappedResult?.height == 20, "触顶无尾部时应正常输出已提交条带")
        let cappedPreview = ScrollCaptureStrip.render(
            [first], tail: nil, size: CGSize(width: 40, height: 20), isPreview: true
        )
        precondition(cappedPreview != nil, "触顶无尾部时预览渲染应正常完成")
        print("滚动拼接：条带顺序、原始像素、高度截断与无损临时文件检查通过")
    }

    private static func testScrollFrameSignature() {
        let base = makeImage(width: 288, height: 192, stripes: [.black, .white, .black])
        let context = CGContext(
            data: nil, width: 288, height: 192, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        context.draw(base, in: CGRect(x: 0, y: 0, width: 288, height: 192))
        context.setFillColor(CGColor.white)
        context.fill(CGRect(x: 24, y: 12, width: 3, height: 16))
        let caret = context.makeImage()!
        let scrolled = makeImage(width: 288, height: 192, stripes: [.white, .black, .white])
        let reference = ScrollCaptureFrameSignature(base)!
        precondition(ScrollCaptureFrameSignature(caret)!.isStable(comparedTo: reference))
        precondition(!ScrollCaptureFrameSignature(scrolled)!.isStable(comparedTo: reference))

        // 2560×1600 稀疏文本页面仅滚动 1/2/4 px 必须识别为未停稳，避免下采样模糊导致的假停稳漏帧。
        func renderTextPage(width: Int, height: Int, shiftY: Int, animatedPhase: Bool = false) -> CGImage {
            let ctx = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )!
            ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
            ctx.setFillColor(CGColor(srgbRed: 0.1, green: 0.1, blue: 0.1, alpha: 1))
            for row in 0..<24 {
                let y = 40 + row * 64 + shiftY
                guard y >= 0 && y < height - 6 else { continue }
                for col in 0..<8 {
                    let x = 80 + col * 280 + ((row * 37 + col * 19) % 40)
                    ctx.fill(CGRect(x: x, y: y, width: 140, height: 4))
                }
            }
            if animatedPhase {
                ctx.setFillColor(CGColor(srgbRed: 0.9, green: 0.2, blue: 0.2, alpha: 1))
                ctx.fill(CGRect(x: width - 190, y: 20, width: 150, height: 110))
            }
            return ctx.makeImage()!
        }

        let sparseBase = ScrollCaptureFrameSignature(renderTextPage(width: 2560, height: 1600, shiftY: 0))!
        for dy in [1, 2, 4] {
            let moved = ScrollCaptureFrameSignature(renderTextPage(width: 2560, height: 1600, shiftY: dy))!
            precondition(!moved.isStable(comparedTo: sparseBase), "稀疏 Retina 文本滚动 \(dy) px 不得误判为停稳")
        }

        // 局部角落小动图（<= 1/8 活跃分块）不应打断停稳判定。
        let widgetPage = ScrollCaptureFrameSignature(renderTextPage(width: 1280, height: 800, shiftY: 0, animatedPhase: false))!
        let widgetAnimated = ScrollCaptureFrameSignature(renderTextPage(width: 1280, height: 800, shiftY: 0, animatedPhase: true))!
        precondition(widgetAnimated.isStable(comparedTo: widgetPage), "局部小动图应豁免停稳判定")
        print("滚动停稳：容忍光标与局部小动图，精准拒绝 1/2/4 px 稀疏文本滚动与整页变化")
    }

}
