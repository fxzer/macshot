import AppKit

/// Typed wrapper around the raw `"uploadProvider"` UserDefaults string.
///
/// Replaces the scattered `"gdrive"` / `"s3"` / `"cfimgbed"` / `"imgbb"` string
/// literals that previously appeared in both `RecordingFlowCoordinator` and
/// `ScreenshotOutputCoordinator`. Routing decisions now read `UploadProvider.current`
/// and branch on the enum, so a typo can no longer silently select the wrong provider.
@MainActor
enum UploadProvider: String {
    case imgbb
    case gdrive
    case s3
    case cfimgbed

    /// Current provider from UserDefaults, falling back to `.imgbb` (matching the
    /// historical default) when unset or unrecognized.
    static var current: UploadProvider {
        let raw = UserDefaults.standard.string(forKey: DefaultsKey.uploadProvider) ?? "imgbb"
        return UploadProvider(rawValue: raw) ?? .imgbb
    }

    static var confirmsManualUpload: Bool {
        UserDefaults.standard.object(forKey: "uploadConfirmEnabled") as? Bool ?? true
    }

    func confirmManualUpload(from window: NSWindow?) -> Bool {
        guard Self.confirmsManualUpload else { return true }

        let alert = NSAlert()
        switch self {
        case .gdrive: alert.messageText = L("Upload to Google Drive?")
        case .s3: alert.messageText = L("Upload to S3?")
        case .cfimgbed: alert.messageText = L("Upload to CloudFlare ImgBed?")
        case .imgbb: alert.messageText = L("Upload to imgbb.com?")
        }
        alert.informativeText = L("Your screenshot will be uploaded.")
        alert.addButton(withTitle: L("Upload"))
        alert.addButton(withTitle: L("Cancel"))
        let originalLevel = window?.level
        window?.level = .normal
        defer { if let originalLevel { window?.level = originalLevel } }
        return alert.runModal() == .alertFirstButtonReturn
    }

    /// Localized error text if this provider is not ready to upload (missing config /
    /// not signed in). `nil` means ready. imgbb has no preflight check here because
    /// `ImageUploader` validates its API key at upload time.
    var readinessErrorText: String? {
        switch self {
        case .gdrive:
            if !GoogleDriveUploader.shared.isSignedIn {
                return L("Sign in to Google Drive in Settings")
            }
            return nil
        case .s3:
            if !S3Uploader.shared.isConfigured {
                return L("Configure S3 in Settings")
            }
            return nil
        case .cfimgbed:
            if !CloudflareImgBedUploader.shared.isConfigured {
                return L("Configure CloudFlare ImgBed in Settings")
            }
            return nil
        case .imgbb:
            return nil
        }
    }
}
