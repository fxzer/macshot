import AppKit
import CoreML
import Vision

enum VisionOCR {

    /// Recognition languages in priority order: Chinese + English only — the
    /// only languages this app's users OCR. Vision's
    /// `automaticallyDetectsLanguage` scans every supported language model
    /// (33 on current macOS) — measured 66s on a 4800×2800 screenshot vs 0.5s
    /// with explicit languages, and per-line auto-detection also mispicks
    /// models ("更新日志" came back as "TEa"). Explicit is faster AND more
    /// accurate, so auto-detection stays off.
    private static let preferredRecognitionLanguages = ["zh-Hans", "en-US"]

    /// Vision timeout. Healthy recognition finishes in well under a second;
    /// this only exists so a pathological Vision stall can't leave the OCR
    /// window spinning forever.
    static let recognitionTimeout: TimeInterval = 20

    struct RecognitionTimeoutError: LocalizedError {
        let seconds: TimeInterval
        var errorDescription: String? {
            String(format: L("OCR timed out after %d s"), Int(seconds))
        }
    }

    static func makeTextRecognitionRequest(
        level: VNRequestTextRecognitionLevel = .accurate,
        revision: Int? = nil,
        completionHandler: @escaping (VNRequest, Error?) -> Void
    ) -> VNRecognizeTextRequest {
        let request = VNRecognizeTextRequest(completionHandler: completionHandler)
        request.recognitionLevel = level
        if let revision { request.revision = revision }
        request.usesLanguageCorrection = level == .accurate
        let supported = (try? request.supportedRecognitionLanguages()) ?? []
        request.recognitionLanguages = preferredRecognitionLanguages.filter(supported.contains)
        request.automaticallyDetectsLanguage = false
        return request
    }

    private static func makeRetryRequest(revision: Int?) -> VNRecognizeTextRequest {
        let request = makeTextRecognitionRequest(revision: revision) { _, _ in }
        request.usesLanguageCorrection = false
        if #available(macOS 14.0, *) {
            let devices = try? request.supportedComputeStageDevices[.main]
            for case let .cpu(cpu) in devices ?? [] {
                request.setComputeDevice(.cpu(cpu), for: .main)
                break
            }
        } else {
            request.usesCPUOnly = true
        }
        return request
    }

    /// Runs text recognition on a background queue with a watchdog timeout.
    /// Unlike calling `perform` directly, the completion is guaranteed to fire
    /// exactly once on the main thread for every outcome — success, Vision
    /// error, `perform` throwing without invoking the request callback, or
    /// timeout — so callers can never be left in a loading state forever.
    static func recognizeText(
        in cgImage: CGImage,
        level: VNRequestTextRecognitionLevel = .accurate,
        timeout: TimeInterval = recognitionTimeout,
        completion: @escaping (Result<String, Error>) -> Void
    ) {
        recognizeWithFallback(level: level, timeout: timeout, recognize: { request, limit, finish in
            perform(request, on: cgImage, timeout: limit) { result in
                finish(result.map { observations in
                    observations.compactMap {
                        ($0 as? VNRecognizedTextObservation)?.topCandidates(1).first?.string
                    }.joined(separator: "\n")
                })
            }
        }, completion: completion)
    }

    /// 两次识别共用原有超时预算。每次 perform 只回调一次，超时后的迟到结果会被丢弃。
    static func recognizeWithFallback(
        level: VNRequestTextRecognitionLevel,
        timeout: TimeInterval,
        recognize: @escaping (VNRecognizeTextRequest, TimeInterval, @escaping (Result<String, Error>) -> Void) -> Void,
        completion: @escaping (Result<String, Error>) -> Void
    ) {
        guard level == .accurate else {
            recognize(makeTextRecognitionRequest(level: level) { _, _ in }, timeout, completion)
            return
        }
        // macOS 27.2 上第三版冷启动曾阻塞同进程后续请求。第二版仍支持精确中英文识别。
        let os = ProcessInfo.processInfo.operatingSystemVersion
        let compatibilityRevision = VNRecognizeTextRequest.supportedRevisions.contains(2) ? 2 : nil
        let useCompatibilityModel = os.majorVersion == 27 && os.minorVersion == 2
        let request = makeTextRecognitionRequest(revision: useCompatibilityModel ? compatibilityRevision : nil) { _, _ in }
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        recognize(request, min(5, timeout / 2)) { result in
            guard case .failure = result else {
                completion(result)
                return
            }
            let fallback = makeRetryRequest(revision: compatibilityRevision)
            let remaining = deadline - ProcessInfo.processInfo.systemUptime
            guard remaining > 0 else {
                completion(.failure(RecognitionTimeoutError(seconds: timeout)))
                return
            }
            recognize(fallback, remaining) { retry in
                if case .failure(let error) = retry, error is RecognitionTimeoutError {
                    completion(.failure(RecognitionTimeoutError(seconds: timeout)))
                } else {
                    completion(retry)
                }
            }
        }
    }

    @discardableResult
    static func perform(
        _ request: VNRequest,
        on cgImage: CGImage,
        timeout: TimeInterval = recognitionTimeout,
        queue: DispatchQueue = .global(qos: .userInitiated),
        completion: @escaping (Result<[VNObservation], Error>) -> Void
    ) -> () -> Void {
        let lock = NSLock()
        var delivered = false
        var cancelled = false
        func canStart() -> Bool {
            lock.withLock { !delivered && !cancelled }
        }
        @discardableResult
        func deliverOnce(_ result: Result<[VNObservation], Error>) -> Bool {
            let accepted = lock.withLock {
                guard !delivered, !cancelled else { return false }
                delivered = true
                return true
            }
            guard accepted else { return false }
            DispatchQueue.main.async {
                if !lock.withLock({ cancelled }) { completion(result) }
            }
            return true
        }

        let watchdog = DispatchWorkItem {
            if deliverOnce(.failure(RecognitionTimeoutError(seconds: timeout))) {
                request.cancel()
            }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: watchdog)
        queue.async {
            defer { watchdog.cancel() }
            guard canStart() else { return }
            do {
                try VNImageRequestHandler(cgImage: cgImage, options: [:]).perform([request])
                guard let observations = request.results else {
                    deliverOnce(.failure(CocoaError(.coderInvalidValue)))
                    return
                }
                deliverOnce(.success(observations))
            } catch {
                deliverOnce(.failure(error))
            }
        }

        return {
            let shouldCancel = lock.withLock {
                guard !cancelled else { return false }
                cancelled = true
                return !delivered
            }
            watchdog.cancel()
            if shouldCancel { DispatchQueue.global(qos: .userInitiated).async { request.cancel() } }
        }
    }

    static func cropSelectionToCGImage(
        screenshot: NSImage,
        selectionRect: NSRect,
        captureDrawRect: NSRect
    ) -> CGImage? {
        guard
            !selectionRect.isEmpty,
            !captureDrawRect.isEmpty,
            let cgImage = screenshot.cgImage(forProposedRect: nil, context: nil, hints: nil)
        else { return nil }

        let croppedSelection = selectionRect.intersection(captureDrawRect)
        guard !croppedSelection.isEmpty else { return nil }

        let normalizedX = (croppedSelection.minX - captureDrawRect.minX) / captureDrawRect.width
        let normalizedY = (croppedSelection.minY - captureDrawRect.minY) / captureDrawRect.height
        let normalizedWidth = croppedSelection.width / captureDrawRect.width
        let normalizedHeight = croppedSelection.height / captureDrawRect.height

        let cgWidth = CGFloat(cgImage.width)
        let cgHeight = CGFloat(cgImage.height)
        let rawMinX = max(0, normalizedX * cgWidth)
        let rawMinY = max(0, (1.0 - normalizedY - normalizedHeight) * cgHeight)
        let rawMaxX = min(cgWidth, rawMinX + normalizedWidth * cgWidth)
        let rawMaxY = min(cgHeight, rawMinY + normalizedHeight * cgHeight)
        let pixelRect = CGRect(
            x: floor(rawMinX),
            y: floor(rawMinY),
            width: max(0, ceil(rawMaxX) - floor(rawMinX)),
            height: max(0, ceil(rawMaxY) - floor(rawMinY))
        )

        guard pixelRect.width > 0, pixelRect.height > 0 else { return nil }
        return cgImage.cropping(to: pixelRect)
    }
}
