import SwiftUI
import Combine

// MARK: - View

struct ShortcutsSettingsView: View {
    @StateObject private var hotkeyModel = HotkeyRecordingModel()
    @StateObject private var toolModel = ToolShortcutRecordingModel()
    @StateObject private var aspectRatioModel = AspectRatioShortcutRecordingModel()

    // Aspect ratio management states
    @State private var aspectRatios: [CustomAspectRatio] = []
    @State private var newWidthText = ""
    @State private var newHeightText = ""
    @State private var focusedRatioField: RatioInputFocusField?
    @State private var errorMessage: String?
    private let ratioInputControlHeight: CGFloat = 24
    private let ratioInputFieldWidth: CGFloat = 96

    var onHotkeyChanged: (() -> Void)?

    var body: some View {
        Form {
            // MARK: - Global Keyboard Shortcuts
            Section {
                ForEach(HotkeyManager.HotkeySlot.allCases, id: \.rawValue) { slot in
                    HStack {
                        Text(slot.label)
                        Spacer()
                        KeyRecorderField(
                            currentDisplay: hotkeyModel.displayStrings[slot] ?? L("None"),
                            isRecording: hotkeyModel.recordingSlot == slot,
                            onStartRecording: {
                                toolModel.stopRecording()
                                aspectRatioModel.stopRecording()
                                hotkeyModel.startRecording(slot: slot)
                            },
                            onClear: {
                                hotkeyModel.clearShortcut(slot: slot)
                            },
                            onReset: {
                                hotkeyModel.resetShortcut(slot: slot)
                            }
                        )
                    }
                }
            } header: {
                VStack(alignment: .leading, spacing: 4) {
                    Text(L("Global Keyboard Shortcuts"))
                    Text(L("Click to record shortcut. Esc to cancel, ⌫ to clear. Right-click to reset."))
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                }
            }

            // MARK: - Overlay / Editor Tool Shortcuts
            Section {
                ForEach(ToolShortcutManager.Action.allCases, id: \.rawValue) { action in
                    HStack {
                        Text(action.label)
                        Spacer()
                        KeyRecorderField(
                            currentDisplay: toolModel.displayStrings[action] ?? L("None"),
                            isRecording: toolModel.recordingAction == action,
                            onStartRecording: {
                                hotkeyModel.stopRecording()
                                aspectRatioModel.stopRecording()
                                toolModel.startRecording(action: action)
                            },
                            onClear: {
                                toolModel.clearShortcut(action: action)
                            },
                            onReset: {
                                toolModel.resetShortcut(action: action)
                            }
                        )
                    }
                }
            } header: {
                VStack(alignment: .leading, spacing: 4) {
                    Text(L("In-App Shortcuts"))
                    Text(L("Press a single key, right-click, or middle-click to assign. These work when the overlay or editor is active."))
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                }
            }

            // MARK: - Aspect Ratio Shortcuts
            Section {
                if aspectRatios.isEmpty {
                    Text(L("No aspect ratios configured."))
                        .foregroundColor(.secondary)
                } else {
                    ForEach(aspectRatios, id: \.id) { ratio in
                        HStack {
                            // 删除按钮
                            Button(action: { removeRatio(ratio) }) {
                                Image(systemName: "minus.circle.fill")
                                    .foregroundColor(.red)
                            }
                            .buttonStyle(.plain)
                            .disabled(aspectRatios.count <= 1)
                            .help(L("Remove this ratio"))

                            // 比例名称
                            Text(ratio.displayName)
                                .frame(width: 96, alignment: .leading)

                            // 比例数值
                            Text(String(format: "%.2f", ratio.ratio))
                                .font(.system(.caption))
                                .foregroundColor(.secondary)
                                .frame(width: 40, alignment: .leading)

                            // 反转提示（非正方形比例）
                            if !ratio.isSquare {
                                let inverted = ratio.inverted
                                Text(String(format: L("R → %@"), inverted.displayName))
                                    .font(.system(.caption2))
                                    .foregroundColor(.secondary)
                            }

                            Spacer()

                            // 快捷键录制器
                            KeyRecorderField(
                                currentDisplay: aspectRatioModel.displayStrings[ratio.id] ?? L("None"),
                                isRecording: aspectRatioModel.recordingRatioID == ratio.id,
                                onStartRecording: {
                                    hotkeyModel.stopRecording()
                                    toolModel.stopRecording()
                                    aspectRatioModel.startRecording(ratioID: ratio.id)
                                },
                                onClear: {
                                    aspectRatioModel.clearShortcut(ratioID: ratio.id)
                                },
                                onReset: {
                                    aspectRatioModel.resetShortcut(ratioID: ratio.id)
                                }
                            )
                            .frame(maxWidth: 120)
                        }
                        .padding(.vertical, 2)
                    }

                    // 小标题分隔
                    Text(L("Add New Ratio"))
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                        .frame(height: 16, alignment: .leading)

                    // 添加新比例
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(alignment: .center, spacing: 8) {
                            RatioInputTextField(
                                placeholder: L("Width"),
                                text: $newWidthText,
                                focusedField: $focusedRatioField,
                                field: .width,
                                onTab: { focusedRatioField = .height },
                                onSubmit: submitNewRatioFromKeyboard
                            )
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .frame(width: ratioInputFieldWidth)
                                .frame(height: ratioInputControlHeight)
                                .background(
                                    RoundedRectangle(cornerRadius: 6)
                                        .fill(Color(nsColor: .textBackgroundColor))
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 6)
                                        .stroke(
                                            focusedRatioField == .width
                                                ? Color.accentColor
                                                : Color(nsColor: .separatorColor).opacity(0.55),
                                            lineWidth: focusedRatioField == .width ? 1.5 : 1
                                        )
                                )
                                .onChange(of: newWidthText) { _ in
                                    errorMessage = nil
                                }
                            Text(":")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundColor(.secondary)
                                .frame(width: 10, height: ratioInputControlHeight, alignment: .center)
                                .offset(y: -0.5)
                            RatioInputTextField(
                                placeholder: L("Height"),
                                text: $newHeightText,
                                focusedField: $focusedRatioField,
                                field: .height,
                                onBacktab: { focusedRatioField = .width },
                                onSubmit: submitNewRatioFromKeyboard
                            )
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .frame(width: ratioInputFieldWidth)
                                .frame(height: ratioInputControlHeight)
                                .background(
                                    RoundedRectangle(cornerRadius: 6)
                                        .fill(Color(nsColor: .textBackgroundColor))
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 6)
                                        .stroke(
                                            focusedRatioField == .height
                                                ? Color.accentColor
                                                : Color(nsColor: .separatorColor).opacity(0.55),
                                            lineWidth: focusedRatioField == .height ? 1.5 : 1
                                        )
                                )
                                .onChange(of: newHeightText) { _ in
                                    errorMessage = nil
                                }

                            Button(action: { _ = addNewRatio() }) {
                                Image(systemName: "plus.circle.fill")
                                    .font(.system(size: 17))
                                    .foregroundStyle(
                                        isNewRatioValid
                                            ? Color.accentColor
                                            : Color.secondary
                                    )
                                    .frame(width: ratioInputControlHeight, height: ratioInputControlHeight)
                            }
                            .buttonStyle(.plain)
                            .frame(width: ratioInputControlHeight, height: ratioInputControlHeight)
                            .disabled(!isNewRatioValid)
                            .help(L("Add new aspect ratio"))

                            Spacer()

                            Button(L("Reset to Defaults")) {
                                AspectRatioPreferences.resetToDefaults()
                                loadAspectRatios()
                                errorMessage = nil
                            }
                            .buttonStyle(.link)
                            .controlSize(.small)
                            .foregroundStyle(Color.settingsSystemAccent)
                        }

                        // 错误提示
                        if let error = errorMessage {
                            HStack {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .foregroundColor(.orange)
                                Text(error)
                                    .font(.caption)
                                    .foregroundColor(.orange)
                                Spacer()
                                Button(action: { errorMessage = nil }) {
                                    Image(systemName: "xmark.circle.fill")
                                        .foregroundColor(.secondary)
                                }
                                .buttonStyle(.plain)
                                .help(L("Dismiss"))
                            }
                        }
                    }
                }
            } header: {
                VStack(alignment: .leading, spacing: 4) {
                    Text(L("Aspect Ratio Shortcuts"))
                    Text(L("Press a single key to assign. These work when selecting a screenshot area."))
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .onAppear {
            hotkeyModel.onHotkeyChanged = onHotkeyChanged
            aspectRatioModel.refreshAll()
            loadAspectRatios()
        }
        .onDisappear {
            hotkeyModel.stopRecording()
            toolModel.stopRecording()
            aspectRatioModel.stopRecording()
        }
        .onReceive(NotificationCenter.default.publisher(for: .aspectRatiosDidChange)) { _ in
            aspectRatioModel.refreshAll()
            loadAspectRatios()
        }
        .onReceive(NotificationCenter.default.publisher(for: .aspectRatioShortcutsDidChange)) { _ in
            aspectRatioModel.refreshAll()
        }
        .onReceive(NotificationCenter.default.publisher(for: .toolShortcutsDidChange)) { _ in
            toolModel.refreshAll()
        }
    }

    // MARK: - Aspect Ratio Management

    private func loadAspectRatios() {
        aspectRatios = AspectRatioPreferences.allRatios
    }

    private var isNewRatioValid: Bool {
        guard let width = parsedRatioComponent(from: newWidthText),
              let height = parsedRatioComponent(from: newHeightText) else { return false }
        return AspectRatioPreferences.validationError(width: width, height: height) == nil
    }

    @discardableResult
    private func addNewRatio() -> Bool {
        guard let width = parsedRatioComponent(from: newWidthText),
              let height = parsedRatioComponent(from: newHeightText) else {
            errorMessage = L("Invalid ratio. Width and height must be between 0.01 and 100, with up to 2 decimal places.")
            return false
        }

        let (success, error) = AspectRatioPreferences.addRatio(width: width, height: height)
        guard success else {
            errorMessage = error ?? L("Failed to add ratio.")
            return false
        }

        errorMessage = nil
        newWidthText = ""
        newHeightText = ""
        focusedRatioField = .width
        loadAspectRatios()
        return true
    }

    private func removeRatio(_ ratio: CustomAspectRatio) {
        let (success, error) = AspectRatioPreferences.removeRatio(id: ratio.id)
        guard success else {
            errorMessage = error
            return
        }

        errorMessage = nil
        loadAspectRatios()
    }

    private func parsedRatioComponent(from text: String) -> Double? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        var normalized = trimmed.replacingOccurrences(of: ",", with: ".")
        let parts = normalized.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count <= 2 else { return nil }
        guard parts.allSatisfy({ $0.allSatisfy(\.isNumber) }) else { return nil }

        if parts.count == 2 {
            guard parts[1].count <= CustomAspectRatio.maxFractionDigits else { return nil }
            if normalized.hasSuffix(".") {
                normalized.removeLast()
            }
        }

        guard normalized != ".", !normalized.isEmpty else { return nil }
        return Double(normalized)
    }

    private func submitNewRatioFromKeyboard() -> Bool {
        guard hasAnyRatioInput else { return false }
        _ = addNewRatio()
        return true
    }

    private var hasAnyRatioInput: Bool {
        !newWidthText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !newHeightText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}
