enum CaptureIntent: Equatable {
    case area
    case fullScreen
    case ocr
    case silentOCR
    case quickCapture
    case scrollCapture

    var ocrOutput: CaptureOCROutput? {
        switch self {
        case .ocr: return .userPreferences
        case .silentOCR: return .clipboardOnly
        default:
            return nil
        }
    }

    var startsInQuickSaveMode: Bool {
        switch self {
        case .quickCapture:
            return true
        default:
            return false
        }
    }

    var startsInScrollCaptureMode: Bool {
        switch self {
        case .scrollCapture:
            return true
        default:
            return false
        }
    }

    var appliesFullScreenSelection: Bool {
        switch self {
        case .fullScreen:
            return true
        default:
            return false
        }
    }

    var shouldRestoreLastSelection: Bool {
        // OCR 模式下每次都需要手动框选，不恢复上次选区，
        // 否则截图到来时会因为 state==.selected && autoOCRMode==true 而自动触发。
        return ocrOutput == nil && !appliesFullScreenSelection
    }

    var prefersImmediateOverlayPresentation: Bool {
        switch self {
        case .area, .ocr, .silentOCR:
            return true
        case .fullScreen:
            return false
        default:
            return false
        }
    }

    var debugName: String {
        switch self {
        case .area:
            return "area"
        case .fullScreen:
            return "fullScreen"
        case .ocr:
            return "ocr"
        case .silentOCR:
            return "silentOCR"
        case .quickCapture:
            return "quickCapture"
        case .scrollCapture:
            return "scrollCapture"
        }
    }
}
