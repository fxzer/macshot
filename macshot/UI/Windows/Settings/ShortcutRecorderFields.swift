import SwiftUI

// MARK: - Inline Key Recorder Field

struct KeyRecorderField: View {
    let currentDisplay: String
    let isRecording: Bool
    let onStartRecording: () -> Void
    let onClear: () -> Void
    let onReset: () -> Void

    @State private var isHovered = false
    @State private var suppressNextStartRecording = false
    private let accessoryWidth: CGFloat = 14
    private let fieldWidth: CGFloat = 112

    var body: some View {
        ZStack {
            Text(isRecording ? L("Type shortcut…") : currentDisplay)
                .font(.system(size: 12, weight: .medium, design: .rounded))
                .foregroundColor(isRecording ? .white : .secondary)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .center)

            HStack(spacing: 4) {
                Color.clear
                    .frame(width: accessoryWidth, height: 1)

                Spacer(minLength: 0)

                Group {
                    if !isRecording && currentDisplay != L("None") && isHovered {
                        Button {
                            suppressNextStartRecording = true
                            onClear()
                            DispatchQueue.main.async {
                                suppressNextStartRecording = false
                            }
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 10))
                                .foregroundColor(.secondary)
                        }
                        .buttonStyle(.plain)
                    } else {
                        Color.clear
                    }
                }
                .frame(width: accessoryWidth, alignment: .trailing)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .frame(width: fieldWidth, alignment: .center)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(isRecording ? Color.accentColor.opacity(0.8) : Color.secondary.opacity(0.12))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 6)
                .strokeBorder(isRecording ? Color.accentColor : Color.clear, lineWidth: 1.5)
        )
        .contentShape(RoundedRectangle(cornerRadius: 6))
        .onTapGesture {
            guard !suppressNextStartRecording else { return }
            onStartRecording()
        }
        .onHover { hovering in
            isHovered = hovering
        }
        .contextMenu {
            Button(L("Reset to default")) {
                onReset()
            }
            Button(L("Clear")) {
                onClear()
            }
        }
    }
}

enum RatioInputFocusField: Hashable {
    case width
    case height
}

struct RatioInputTextField: NSViewRepresentable {
    let placeholder: String
    @Binding var text: String
    @Binding var focusedField: RatioInputFocusField?
    let field: RatioInputFocusField
    var onTab: (() -> Void)?
    var onBacktab: (() -> Void)?
    var onSubmit: (() -> Bool)?

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeNSView(context: Context) -> NSTextField {
        let textField = NSTextField(string: text)
        textField.placeholderString = placeholder
        textField.isBezeled = false
        textField.isBordered = false
        textField.drawsBackground = false
        textField.backgroundColor = .clear
        textField.controlSize = .small
        textField.delegate = context.coordinator
        return textField
    }

    func updateNSView(_ nsView: NSTextField, context: Context) {
        context.coordinator.parent = self

        if nsView.stringValue != text {
            nsView.stringValue = text
        }

        if nsView.placeholderString != placeholder {
            nsView.placeholderString = placeholder
        }

        guard focusedField == field,
              let window = nsView.window else { return }

        let isFirstResponder = window.firstResponder === nsView || window.firstResponder === nsView.currentEditor()
        guard !isFirstResponder else { return }

        DispatchQueue.main.async {
            guard focusedField == field else { return }
            window.makeFirstResponder(nsView)
        }
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: RatioInputTextField

        init(parent: RatioInputTextField) {
            self.parent = parent
        }

        func controlTextDidBeginEditing(_ notification: Notification) {
            parent.focusedField = parent.field
        }

        func controlTextDidChange(_ notification: Notification) {
            guard let textField = notification.object as? NSTextField else { return }
            if parent.text != textField.stringValue {
                parent.text = textField.stringValue
            }
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            switch commandSelector {
            case #selector(NSResponder.insertTab(_:)):
                guard let onTab = parent.onTab else { return false }
                onTab()
                return true
            case #selector(NSResponder.insertBacktab(_:)):
                guard let onBacktab = parent.onBacktab else { return false }
                onBacktab()
                return true
            case #selector(NSResponder.insertNewline(_:)),
                 #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)),
                 #selector(NSResponder.insertLineBreak(_:)):
                return parent.onSubmit?() ?? false
            default:
                return false
            }
        }
    }
}
