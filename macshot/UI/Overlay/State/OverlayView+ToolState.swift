import AppKit

private var overlayLastUsedTool: AnnotationTool = .arrow
private var overlayUserClosedTool = false
private var overlayLastUsedOpacityStorage: CGFloat = {
    let saved = UserDefaults.standard.object(forKey: "lastUsedColorOpacity") as? Double
    return saved.map { CGFloat($0) } ?? 1.0
}()

private func overlayStoredCGFloat(_ key: String, defaultValue: CGFloat) -> CGFloat {
    let saved = UserDefaults.standard.object(forKey: key) as? Double
    return saved.map { CGFloat($0) } ?? defaultValue
}

/// 实色打码和普通标注分别记住前景色，调色盘的自动存色也互不覆盖。
final class OverlayColorState {
    private let key: String
    var customColors: [NSColor?] = Array(repeating: nil, count: 7)
    var selectedSlot = 0
    var color: NSColor {
        didSet {
            if let data = try? NSKeyedArchiver.archivedData(withRootObject: color, requiringSecureCoding: true) {
                UserDefaults.standard.set(data, forKey: key)
            }
        }
    }

    init(key: String, defaultColor: NSColor) {
        self.key = key
        color = UserDefaults.standard.data(forKey: key).flatMap {
            try? NSKeyedUnarchiver.unarchivedObject(ofClass: NSColor.self, from: $0)
        } ?? defaultColor
    }
}

private func overlayInitialTool() -> AnnotationTool {
    let rememberLastTool = UserDefaults.standard.object(forKey: "rememberLastTool") as? Bool ?? true
    if overlayUserClosedTool {
        return .select
    }
    return rememberLastTool ? overlayLastUsedTool : .arrow
}

private func overlayInitialMarkerSize() -> CGFloat {
    guard let saved = UserDefaults.standard.object(forKey: "markerStrokeWidth") as? Double else {
        UserDefaults.standard.set(true, forKey: "markerStrokeWidthV2")
        return 18.0
    }

    if !UserDefaults.standard.bool(forKey: "markerStrokeWidthV2") {
        let migrated = saved * 6
        UserDefaults.standard.set(migrated, forKey: "markerStrokeWidth")
        UserDefaults.standard.set(true, forKey: "markerStrokeWidthV2")
        return CGFloat(migrated)
    }

    return CGFloat(saved)
}

let overlayPerToolStrokeWidthKeys: [AnnotationTool: String] = [
    .rectangle: "rectangleStrokeWidth",
    .filledRectangle: "filledRectangleStrokeWidth",
    .ellipse: "ellipseStrokeWidth",
    .pixelate: "pixelateStrokeWidth",
    .blur: "blurStrokeWidth",
    .measure: "measureStrokeWidth",
    .text: "textStrokeWidth",
]

private func overlayInitialGenericStrokeWidths() -> [AnnotationTool: CGFloat] {
    let legacyDefault = overlayStoredCGFloat("currentStrokeWidth", defaultValue: 3.0)
    let toolDefaults: [AnnotationTool: CGFloat] = [
        .rectangle: 8.0,
        .ellipse: 8.0,
    ]
    return Dictionary(uniqueKeysWithValues: overlayPerToolStrokeWidthKeys.map { tool, key in
        (tool, overlayStoredCGFloat(key, defaultValue: toolDefaults[tool] ?? legacyDefault))
    })
}

final class OverlayToolState {
    var currentTool: AnnotationTool = overlayInitialTool()
    let drawing = OverlayColorState(key: DefaultsKey.lastUsedColor, defaultColor: .systemRed)
    let censor = OverlayColorState(key: DefaultsKey.censorColor, defaultColor: .black)
    var drawPaintMode: DrawPaintMode
    var currentGradient: AnnotationGradient
    var currentStrokeWidth: CGFloat = overlayStoredCGFloat("currentStrokeWidth", defaultValue: 3.0)
    var currentPencilStrokeWidth: CGFloat = overlayStoredCGFloat("pencilStrokeWidth", defaultValue: 8.0)
    var currentLineStrokeWidth: CGFloat = overlayStoredCGFloat("lineStrokeWidth", defaultValue: 8.0)
    var currentArrowStrokeWidth: CGFloat = overlayStoredCGFloat("arrowStrokeWidth", defaultValue: 8.0)
    var currentNumberSize: CGFloat = overlayStoredCGFloat("numberStrokeWidth", defaultValue: 3.0)
    var currentMarkerSize: CGFloat = overlayInitialMarkerSize()
    var genericStrokeWidths: [AnnotationTool: CGFloat] = overlayInitialGenericStrokeWidths()
    var numberCounter = 0
    var numberStartAt = NumberToolConfiguration.clampedStartValue(
        UserDefaults.standard.object(forKey: "numberStartAt") as? Int ?? 1)
    var currentNumberFormat =
        NumberFormat(rawValue: UserDefaults.standard.integer(forKey: "numberFormat")) ?? .decimal

    init() {
        let persistedPaint = DrawPaintMode.loadPersisted()
        self.drawPaintMode = persistedPaint.mode
        self.currentGradient = persistedPaint.lastGradient
    }
}

extension OverlayView {
    static var lastUsedOpacity: CGFloat {
        get { overlayLastUsedOpacityStorage }
        set { overlayLastUsedOpacityStorage = newValue }
    }

    var currentTool: AnnotationTool {
        get { toolState.currentTool }
        set {
            let oldValue = toolState.currentTool
            toolState.currentTool = newValue

            if newValue == .select && oldValue != .select {
                overlayUserClosedTool = true
            } else if newValue != .select && newValue != .loupe && newValue != .crop {
                overlayUserClosedTool = false
                overlayLastUsedTool = newValue
            }

            if oldValue != newValue && (oldValue == .crop || newValue == .crop) {
                (self as? EditorView)?.cropToolDidChange(from: oldValue)
            }
            refreshToolCursorPreview()
        }
    }

    // 单选时按标注类型编辑，多选时跟随工具栏。纯打码选区也可以用右键色轮。
    var colorEditingTool: AnnotationTool {
        if let selectedAnnotation { return selectedAnnotation.tool }
        if !selectedAnnotations.isEmpty && selectedAnnotations.allSatisfy(\.isCensorMask) {
            return .pixelate
        }
        return currentTool
    }

    /// 是否正在编辑打码颜色（含 legacy blur）。
    var editsCensorColor: Bool {
        colorEditingTool == .pixelate || colorEditingTool == .blur
    }

    var editingColor: NSColor {
        editsCensorColor ? toolState.censor.color : currentColor
    }

    var currentColor: NSColor {
        get { toolState.drawing.color }
        set {
            toolState.drawing.color = newValue
            updateToolbarColorSwatch()
            refreshToolCursorPreview()
        }
    }

    var drawPaintMode: DrawPaintMode {
        get { toolState.drawPaintMode }
        set {
            toolState.drawPaintMode = newValue
            if case .gradient(let grad) = newValue {
                toolState.currentGradient = grad
            }
            newValue.persist(lastGradient: toolState.currentGradient)
            toolOptionsRowView?.updateSwatchColors()
            refreshToolCursorPreview()
        }
    }

    var currentGradient: AnnotationGradient {
        get { toolState.currentGradient }
        set {
            toolState.currentGradient = newValue
            if case .gradient = toolState.drawPaintMode {
                toolState.drawPaintMode = .gradient(newValue)
            }
            toolState.drawPaintMode.persist(lastGradient: newValue)
            toolOptionsRowView?.updateSwatchColors()
            refreshToolCursorPreview()
        }
    }

    func storedStrokeWidth(for tool: AnnotationTool) -> CGFloat {
        switch tool {
        case .select:
            currentPencilStrokeWidth
        case .pencil:
            currentPencilStrokeWidth
        case .line:
            currentLineStrokeWidth
        case .arrow:
            currentArrowStrokeWidth
        case .number:
            currentNumberSize
        case .marker:
            currentMarkerSize
        case .loupe:
            currentLoupeSize
        default:
            toolState.genericStrokeWidths[tool] ?? toolState.currentStrokeWidth
        }
    }

    func updateStoredStrokeWidth(_ value: CGFloat, for tool: AnnotationTool) {
        switch tool {
        case .select:
            currentPencilStrokeWidth = value
        case .pencil:
            currentPencilStrokeWidth = value
        case .line:
            currentLineStrokeWidth = value
        case .arrow:
            currentArrowStrokeWidth = value
        case .number:
            currentNumberSize = value
        case .marker:
            currentMarkerSize = value
        case .loupe:
            currentLoupeSize = value
        default:
            toolState.genericStrokeWidths[tool] = value
            toolState.currentStrokeWidth = value
        }
    }

    var currentStrokeWidth: CGFloat {
        get { storedStrokeWidth(for: currentTool) }
        set { updateStoredStrokeWidth(newValue, for: currentTool) }
    }

    var currentPencilStrokeWidth: CGFloat {
        get { toolState.currentPencilStrokeWidth }
        set { toolState.currentPencilStrokeWidth = newValue }
    }

    var currentLineStrokeWidth: CGFloat {
        get { toolState.currentLineStrokeWidth }
        set { toolState.currentLineStrokeWidth = newValue }
    }

    var currentArrowStrokeWidth: CGFloat {
        get { toolState.currentArrowStrokeWidth }
        set { toolState.currentArrowStrokeWidth = newValue }
    }

    var currentNumberSize: CGFloat {
        get { toolState.currentNumberSize }
        set { toolState.currentNumberSize = newValue }
    }

    var currentMarkerSize: CGFloat {
        get { toolState.currentMarkerSize }
        set { toolState.currentMarkerSize = newValue }
    }

    /// Current censor mode (pixelate/blur/solid) for the censor tool. Read live so
    /// changes in the tool-options bar take effect on the next stroke without
    /// requiring a toolbar rebuild.
    var currentCensorMode: CensorMode {
        CensorMode(rawValue: UserDefaults.standard.integer(forKey: DefaultsKey.censorMode)) ?? .pixelate
    }

    /// When true, the censor tool redacts text inside the drawn rect (via AutoRedactor)
    /// instead of filling the whole region. Read live for the same reason as above.
    var censorTextOnly: Bool {
        UserDefaults.standard.bool(forKey: DefaultsKey.censorTextOnly)
    }

    var numberCounter: Int {
        get { toolState.numberCounter }
        set { toolState.numberCounter = newValue }
    }

    var numberStartAt: Int {
        get { toolState.numberStartAt }
        set { toolState.numberStartAt = NumberToolConfiguration.clampedStartValue(newValue) }
    }

    var currentNumberFormat: NumberFormat {
        get { toolState.currentNumberFormat }
        set { toolState.currentNumberFormat = newValue }
    }
}
