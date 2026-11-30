import Cocoa
import Vision

/// Handles PII auto-redaction: regex pattern matching + Vision OCR to find sensitive text,
/// creates redaction annotations (filled rect, blur, or pixelate).
enum AutoRedactor {

    // MARK: - Sensitive patterns

    static let redactTypeNames: [(key: String, label: String)] = [
        ("email", "Emails"),
        ("phone", "Phone Numbers"),
        ("ssn", "SSN"),
        ("credit_card", "Credit Cards"),
        ("cvv", "CVV Codes"),
        ("expiry", "Expiry Dates"),
        ("ipv4", "IP Addresses"),
        ("aws_key", "AWS Keys"),
        ("secret_assignment", "Secrets/Tokens"),
        ("hex_key", "Hex Keys"),
        ("bearer", "Bearer Tokens"),
    ]

    private static let sensitivePatterns: [(name: String, pattern: NSRegularExpression)] = {
        let patterns: [(String, String)] = [
            ("email", #"[a-zA-Z0-9._%+\-]+@[a-zA-Z0-9.\-]+\.[a-zA-Z]{2,}"#),
            ("phone", #"(?:\+?1[-.\s]?)?(?:\(?\d{3}\)?[-.\s]?)\d{3}[-.\s]?\d{4}"#),
            ("ssn", #"\b\d{3}[-\s]\d{2}[-\s]\d{4}\b"#),
            ("credit_card", #"\d{4}[-\s]*\d{4}[-\s]*\d{4}[-\s]*\d{1,7}"#),
            ("credit_card", #"\d{4}[-\s]*\d{6}[-\s]*\d{5}"#),
            ("credit_card", #"\d{3,6}\s+\d{3,6}(?:\s+\d{3,6}){0,3}"#),
            ("cvv", #"(?:CVV|CVC|CSC|CCV)\s*:?\s*\d{3,4}"#),
            ("expiry", #"\b(?:\d{2}[/\-]\d{2,4}|\d{4}[/\-]\d{2})\b"#),
            ("ipv4", #"\b(?:\d{1,3}\.){3}\d{1,3}\b"#),
            ("aws_key", #"\b(?:AKIA|ABIA|ACCA|ASIA)[0-9A-Z]{16}\b"#),
            ("secret_assignment", #"(?:password|passwd|secret|token|api[_-]?key|access[_-]?key|private[_-]?key)\s*[:=]\s*\S+"#),
            ("hex_key", #"\b[0-9a-fA-F]{32,}\b"#),
            ("bearer", #"Bearer\s+[A-Za-z0-9\-._~+/]+=*"#),
        ]
        return patterns.compactMap { (name, pat) in
            guard let regex = try? NSRegularExpression(pattern: pat, options: [.caseInsensitive]) else { return nil }
            return (name, regex)
        }
    }()

    private static let pass3CVVPattern = try? NSRegularExpression(pattern: #"^\d{3,4}$"#)
    private static let pass3ExpiryPattern = try? NSRegularExpression(
        pattern: #"^\d{4}[-/]\d{2}$|^\d{2}[-/]\d{2,4}$"#
    )

    // MARK: - 识别

    enum Target {
        case sensitiveText, allText, faces, people
    }

    static func redact(
        _ target: Target,
        screenshot: NSImage,
        selectionRect: NSRect,
        captureDrawRect: NSRect,
        tool: AnnotationTool,
        color: NSColor,
        sourceImage: NSImage?,
        completion: @escaping (Result<[Annotation], Error>) -> Void
    ) -> (() -> Void)? {
        let detectedRect = selectionRect.intersection(captureDrawRect)
        guard let image = VisionOCR.cropSelectionToCGImage(
            screenshot: screenshot, selectionRect: detectedRect, captureDrawRect: captureDrawRect
        ) else {
            completion(.failure(CocoaError(.coderInvalidValue)))
            return nil
        }

        let request: VNRequest
        switch target {
        case .sensitiveText, .allText:
            request = VisionOCR.makeTextRecognitionRequest { _, _ in }
        case .faces:
            request = VNDetectFaceRectanglesRequest()
        case .people:
            request = VNDetectHumanRectanglesRequest()
        }
        let mode = CensorMode(rawValue: UserDefaults.standard.integer(forKey: "censorMode")) ?? .pixelate
        return VisionOCR.perform(request, on: image) { result in
            completion(result.map { observations in
                let annotations: [Annotation]
                if target == .sensitiveText {
                    annotations = buildPIIRedactions(
                        observations: observations.compactMap { $0 as? VNRecognizedTextObservation },
                        selectionRect: detectedRect, redactTool: tool, color: color,
                        sourceImage: sourceImage, sourceImageBounds: captureDrawRect
                    )
                } else {
                    let groupID = UUID()
                    let padding: CGFloat = target == .allText ? 2 : 4
                    annotations = observations.compactMap { observation in
                        guard let observation = observation as? VNDetectedObjectObservation else { return nil }
                        let box = observation.boundingBox
                        let rect = NSRect(
                            x: detectedRect.minX + box.minX * detectedRect.width,
                            y: detectedRect.minY + box.minY * detectedRect.height,
                            width: box.width * detectedRect.width, height: box.height * detectedRect.height
                        ).insetBy(dx: -padding, dy: -padding)
                        return makeRedactionAnnotation(
                            rect: rect, tool: tool, color: color, groupID: groupID,
                            sourceImage: sourceImage, sourceImageBounds: captureDrawRect
                        )
                    }
                }
                for annotation in annotations {
                    annotation.censorMode = mode
                    annotation.censorDrawScope = target == .faces || target == .people ? .all : .textOnly
                    annotation.bakePixelate()
                }
                return annotations
            })
        }
    }

    private static func makeRedactionAnnotation(
        rect: NSRect, tool: AnnotationTool, color: NSColor, groupID: UUID,
        sourceImage: NSImage?, sourceImageBounds: NSRect
    ) -> Annotation {
        let annotation = Annotation(
            tool: tool, startPoint: rect.origin, endPoint: NSPoint(x: rect.maxX, y: rect.maxY),
            color: color.withAlphaComponent(1), strokeWidth: 0
        )
        annotation.groupID = groupID
        if tool == .rectangle { annotation.rectFillStyle = .fill }
        if tool == .pixelate || tool == .blur {
            annotation.sourceImage = sourceImage
            annotation.sourceImageBounds = sourceImageBounds
        }
        return annotation
    }

    // MARK: - Helpers

    private static func buildPIIRedactions(
        observations: [VNRecognizedTextObservation],
        selectionRect: NSRect,
        redactTool: AnnotationTool,
        color: NSColor,
        sourceImage: NSImage?,
        sourceImageBounds: NSRect
    ) -> [Annotation] {
        var annotations: [Annotation] = []
        let groupID = UUID()
        let padding: CGFloat = 2
        var redactedObservations = Set<Int>()

        func addRedaction(box: CGRect) {
            let viewX = selectionRect.origin.x + box.origin.x * selectionRect.width - padding
            let viewY = selectionRect.origin.y + box.origin.y * selectionRect.height - padding
            let viewW = box.width * selectionRect.width + padding * 2
            let viewH = box.height * selectionRect.height + padding * 2
            let ann = makeRedactionAnnotation(
                rect: NSRect(x: viewX, y: viewY, width: viewW, height: viewH),
                tool: redactTool, color: color, groupID: groupID,
                sourceImage: sourceImage, sourceImageBounds: sourceImageBounds
            )
            annotations.append(ann)
        }

        // Pass 1: regex matching
        let enabledTypes = UserDefaults.standard.array(forKey: "enabledRedactTypes") as? [String]
        let activePatterns = sensitivePatterns.filter { enabledTypes == nil || enabledTypes!.contains($0.name) }

        for (i, obs) in observations.enumerated() {
            guard let candidate = obs.topCandidates(1).first else { continue }
            let text = candidate.string
            let fullRange = NSRange(location: 0, length: (text as NSString).length)
            for (_, regex) in activePatterns {
                for match in regex.matches(in: text, options: [], range: fullRange) {
                    guard let swiftRange = Range(match.range, in: text),
                          let box = try? candidate.boundingBox(for: swiftRange) else { continue }
                    addRedaction(box: box.boundingBox)
                    redactedObservations.insert(i)
                }
            }
        }

        // Pass 2: split card numbers
        struct DigitObs { let index: Int; let midY: CGFloat; let midX: CGFloat; let box: CGRect; let digitCount: Int }
        var digitObs: [DigitObs] = []
        for (i, obs) in observations.enumerated() {
            guard !redactedObservations.contains(i), let c = obs.topCandidates(1).first else { continue }
            let digits = c.string.filter(\.isNumber)
            if digits.count >= 3 && digits.count <= 6 {
                digitObs.append(DigitObs(index: i, midY: obs.boundingBox.midY, midX: obs.boundingBox.midX, box: obs.boundingBox, digitCount: digits.count))
            }
        }
        var used = Set<Int>()
        var grouped: [[DigitObs]] = []
        for (idx, obs) in digitObs.enumerated() {
            guard !used.contains(idx) else { continue }
            var row = [obs]; used.insert(idx)
            for (jdx, other) in digitObs.enumerated() where !used.contains(jdx) && abs(other.midY - obs.midY) < 0.03 {
                row.append(other); used.insert(jdx)
            }
            row.sort { $0.midX < $1.midX }
            grouped.append(row)
        }
        for row in grouped where row.count >= 2 {
            let total = row.reduce(0) { $0 + $1.digitCount }
            guard total >= 8 || (row.count >= 2 && row.allSatisfy { $0.digitCount >= 4 }) else { continue }
            for obs in row { addRedaction(box: obs.box); redactedObservations.insert(obs.index) }
        }

        // Pass 3: CVV/expiry near card data
        if !redactedObservations.isEmpty {
            for (i, obs) in observations.enumerated() {
                guard !redactedObservations.contains(i), let c = obs.topCandidates(1).first else { continue }
                let text = c.string.trimmingCharacters(in: .whitespaces)
                let range = NSRange(location: 0, length: (text as NSString).length)
                if pass3CVVPattern?.firstMatch(in: text, range: range) != nil
                    || pass3ExpiryPattern?.firstMatch(in: text, range: range) != nil
                {
                    addRedaction(box: obs.boundingBox); redactedObservations.insert(i)
                }
            }
        }

        return annotations
    }
}
