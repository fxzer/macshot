import Foundation

enum CaptureOCROutput {
    case userPreferences
    case clipboardOnly

    var showsResultWindow: Bool {
        self == .userPreferences && OCRPreferences.shouldShowWindow
    }

    var copiesToClipboard: Bool {
        self == .clipboardOnly || OCRPreferences.shouldCopyToClipboard
    }
}

enum OCRPreferences {
    private static let defaults = UserDefaults.standard

    static var shouldShowWindow: Bool {
        defaults.object(forKey: "ocrShowWindow") as? Bool ?? true
    }

    static var shouldCopyToClipboard: Bool {
        defaults.object(forKey: "ocrCopyToClipboard") as? Bool ?? true
    }
}
