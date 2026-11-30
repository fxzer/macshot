# Privacy Policy

**Last updated:** November 30, 2026

## Overview

macshot is a free, open-source screenshot tool for macOS. It is designed to run entirely on your device. We do not operate any servers, and we do not collect, store, or have access to any of your data.

## What macshot does NOT do

- **No telemetry or analytics** — macshot does not phone home, track usage, or send any data to us.
- **No data collection** — we do not collect personal information, usage statistics, crash reports, or any other data.
- **No server-side storage** — we do not operate any servers. All screenshots and settings are stored locally on your Mac.
- **No access to your uploads** — when you upload to Google Drive, files go directly to your own Google Drive account. We cannot see, access, or download your files. When you upload to imgbb, files go directly to imgbb's servers under their privacy policy.

## Data stored on your device

macshot stores the following data locally on your Mac:

- **Screenshots** — saved to your chosen folder (default: Pictures).
- **Screenshot history** — recent captures stored in `~/Library/Application Support/com.fxzer.macshot/history/`. Choose a history limit or stop recording new screenshots in Preferences. Captures with redaction tools or filled rectangular annotations are stored as flattened images by default. Enable editable originals only if you want the unredacted source stored locally.
- **Preferences** — settings stored in macOS UserDefaults.
- **Google Drive OAuth tokens** — if you sign in to Google Drive, authentication tokens are stored in macOS Keychain. Tokens are used to upload files to your own Google Drive. Signing out in Preferences clears the stored tokens.

## Third-party services

macshot integrates with the following optional third-party services. Manual uploads ask for confirmation by default. If you enable automatic uploads in Preferences, captures completed with configured actions are sent to the selected provider without a prompt.

### Google Drive
- **Purpose:** Upload screenshots to your own Google Drive.
- **Scope:** `drive.file` — macshot can only access files it created in your Drive. It cannot read, list, or modify any other files in your Drive.
- **Data sent:** The image you choose to upload, plus a filename.
- **Authentication:** OAuth 2.0. You sign in via Google's login page in your browser. macshot stores a refresh token locally (see above) to avoid repeated sign-ins.
- **Revoking access:** You can sign out in macshot Preferences, or revoke access at any time from [Google Account Permissions](https://myaccount.google.com/permissions).

### imgbb
- **Purpose:** Upload screenshots to imgbb for shareable image links.
- **Data sent:** The image file you choose to upload.
- **imgbb's privacy policy:** [https://imgbb.com/privacy](https://imgbb.com/privacy)

### S3-compatible storage and CloudFlare ImgBed
- **Purpose:** Upload screenshots to your configured bucket or image host.
- **Data sent:** The screenshot, its filename, and the request credentials needed by the service.

## Permissions

macshot requests **Screen Recording** permission from macOS. This permission is required to capture screenshots. macOS controls this permission — you can revoke it at any time in System Settings > Privacy & Security > Screen Recording.

## Open source

macshot is fully open source. You can inspect the complete source code at [https://github.com/fxzer/macshot](https://github.com/fxzer/macshot) to verify these claims.

## Contact

If you have questions about this privacy policy, open an issue at [https://github.com/fxzer/macshot/issues](https://github.com/fxzer/macshot/issues).
