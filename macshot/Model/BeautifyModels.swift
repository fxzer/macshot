import Cocoa

/// Beautify rendering mode
enum BeautifyMode: Int {
    case window = 0   // macOS window chrome with traffic lights
    case rounded = 1  // just rounded corners, no title bar
}

/// Gaussian light lobe anchored in visual top-left UV coordinates (`[0, 1]`).
struct BeautifyGradientLobe {
    let x: Float
    let y: Float
    let rx: Float
    let ry: Float
    let color: SIMD3<Float>  // Display P3 RGB [0, 1]
    let weight: Float

    init(_ x: Float, _ y: Float, rx: Float = 0.60, ry: Float = 0.56, _ r: Float, _ g: Float, _ b: Float, weight: Float = 1.20) {
        self.x = x
        self.y = y
        self.rx = rx
        self.ry = ry
        self.color = SIMD3<Float>(r, g, b)
        self.weight = weight
    }
}

/// Soft radial studio key-light highlight in OKLab L channel.
struct BeautifyKeyLight {
    let x: Float
    let y: Float
    let intensity: Float
    let radius: Float

    static let none = BeautifyKeyLight(x: 0.5, y: 0.1, intensity: 0, radius: 0.5)
}

/// Procedural OKLab 2D multi-lobe shader definition for a beautify gradient style.
struct BeautifyShaderDef {
    let baseColor: SIMD3<Float>  // Display P3 RGB [0, 1]
    let warpAmp: Float
    let lobes: [BeautifyGradientLobe]  // 5 perimeter/corner lobes
    let vignetteAmp: Float
    let keyLight: BeautifyKeyLight
    let isDark: Bool
}

/// A beautify gradient style definition.
struct BeautifyStyle {
    let name: String
    let shader: BeautifyShaderDef
    let stops: [(NSColor, CGFloat)]  // CPU fallback linear gradient stops (Display P3)
    let angle: CGFloat

    var isDark: Bool { shader.isDark }
}

private func p3(_ r: Float, _ g: Float, _ b: Float) -> NSColor {
    NSColor(displayP3Red: CGFloat(r), green: CGFloat(g), blue: CGFloat(b), alpha: 1)
}

private func makeStyle(
    _ name: String,
    base: (Float, Float, Float),
    warp: Float = 0.09,
    vignette: Float = 0.04,
    keyLight: BeautifyKeyLight = .none,
    isDark: Bool = false,
    angle: CGFloat = 135,
    lobes: [BeautifyGradientLobe]
) -> BeautifyStyle {
    let c0 = lobes[0].color
    let cMid = SIMD3<Float>(base.0, base.1, base.2)
    let cLast = lobes.count > 3 ? lobes[3].color : lobes.last!.color
    let shader = BeautifyShaderDef(
        baseColor: SIMD3<Float>(base.0, base.1, base.2),
        warpAmp: warp,
        lobes: lobes,
        vignetteAmp: vignette,
        keyLight: keyLight,
        isDark: isDark
    )
    return BeautifyStyle(
        name: name,
        shader: shader,
        stops: [
            (p3(c0.x, c0.y, c0.z), 0),
            (p3(cMid.x, cMid.y, cMid.z), 0.5),
            (p3(cLast.x, cLast.y, cLast.z), 1),
        ],
        angle: angle
    )
}

/// 30 curated wide-gamut Display P3 / OKLab beautify styles (5×6 grid).
/// Lobes are anchored around outer corners and edges so foreground screenshots never
/// cover the focal light field.
let beautifyStyles: [BeautifyStyle] = [
    // MARK: Row 1 — Airy Light Boundaries (subtle pastel frames for white/light docs & feeds)
    makeStyle("Cloud Ice & Periwinkle", base: (0.87, 0.90, 0.97), warp: 0.08, vignette: 0.025,
              keyLight: BeautifyKeyLight(x: 0.18, y: 0.08, intensity: 0.025, radius: 0.55), lobes: [
        BeautifyGradientLobe(0.10, 0.10, rx: 0.66, ry: 0.60, 0.93, 0.94, 0.97, weight: 1.30),
        BeautifyGradientLobe(0.90, 0.14, rx: 0.64, ry: 0.58, 0.80, 0.89, 0.98, weight: 1.25),
        BeautifyGradientLobe(0.12, 0.88, rx: 0.64, ry: 0.58, 0.81, 0.84, 0.98, weight: 1.25),
        BeautifyGradientLobe(0.88, 0.90, rx: 0.64, ry: 0.58, 0.79, 0.89, 0.95, weight: 1.20),
        BeautifyGradientLobe(0.50, 0.96, rx: 0.54, ry: 0.36, 0.86, 0.90, 0.98, weight: 0.75),
    ]),
    makeStyle("Soft Rose & Cloud", base: (0.94, 0.89, 0.93), warp: 0.08, vignette: 0.025,
              keyLight: BeautifyKeyLight(x: 0.22, y: 0.08, intensity: 0.025, radius: 0.55), lobes: [
        BeautifyGradientLobe(0.10, 0.10, rx: 0.66, ry: 0.60, 0.98, 0.95, 0.94, weight: 1.30),
        BeautifyGradientLobe(0.90, 0.14, rx: 0.64, ry: 0.58, 0.97, 0.87, 0.90, weight: 1.25),
        BeautifyGradientLobe(0.12, 0.88, rx: 0.64, ry: 0.58, 0.98, 0.90, 0.86, weight: 1.20),
        BeautifyGradientLobe(0.88, 0.90, rx: 0.64, ry: 0.58, 0.90, 0.85, 0.97, weight: 1.25),
        BeautifyGradientLobe(0.50, 0.04, rx: 0.54, ry: 0.36, 0.98, 0.92, 0.94, weight: 0.72),
    ]),
    makeStyle("Morning Dew Mint", base: (0.87, 0.94, 0.94), warp: 0.08, vignette: 0.025, lobes: [
        BeautifyGradientLobe(0.10, 0.10, rx: 0.66, ry: 0.60, 0.94, 0.97, 0.96, weight: 1.30),
        BeautifyGradientLobe(0.90, 0.14, rx: 0.64, ry: 0.58, 0.84, 0.92, 0.98, weight: 1.25),
        BeautifyGradientLobe(0.12, 0.88, rx: 0.64, ry: 0.58, 0.82, 0.95, 0.91, weight: 1.25),
        BeautifyGradientLobe(0.88, 0.90, rx: 0.64, ry: 0.58, 0.79, 0.91, 0.89, weight: 1.20),
        BeautifyGradientLobe(0.50, 0.04, rx: 0.54, ry: 0.36, 0.90, 0.97, 0.95, weight: 0.72),
    ]),
    makeStyle("Warm Linen & Peach", base: (0.95, 0.91, 0.88), warp: 0.07, vignette: 0.025, lobes: [
        BeautifyGradientLobe(0.10, 0.10, rx: 0.66, ry: 0.60, 0.98, 0.95, 0.90, weight: 1.30),
        BeautifyGradientLobe(0.90, 0.14, rx: 0.64, ry: 0.58, 0.98, 0.89, 0.82, weight: 1.25),
        BeautifyGradientLobe(0.12, 0.88, rx: 0.64, ry: 0.58, 0.96, 0.87, 0.86, weight: 1.20),
        BeautifyGradientLobe(0.88, 0.90, rx: 0.64, ry: 0.58, 0.93, 0.90, 0.87, weight: 1.22),
        BeautifyGradientLobe(0.50, 0.04, rx: 0.54, ry: 0.36, 0.99, 0.94, 0.89, weight: 0.75),
    ]),
    makeStyle("Iris Breeze", base: (0.89, 0.88, 0.96), warp: 0.08, vignette: 0.025, lobes: [
        BeautifyGradientLobe(0.10, 0.10, rx: 0.66, ry: 0.60, 0.94, 0.92, 0.98, weight: 1.30),
        BeautifyGradientLobe(0.90, 0.14, rx: 0.64, ry: 0.58, 0.83, 0.90, 0.98, weight: 1.25),
        BeautifyGradientLobe(0.12, 0.88, rx: 0.64, ry: 0.58, 0.87, 0.84, 0.98, weight: 1.25),
        BeautifyGradientLobe(0.88, 0.90, rx: 0.64, ry: 0.58, 0.91, 0.84, 0.95, weight: 1.20),
        BeautifyGradientLobe(0.50, 0.04, rx: 0.54, ry: 0.36, 0.92, 0.94, 0.99, weight: 0.72),
    ]),
    makeStyle("Paper Pearl", base: (0.91, 0.92, 0.94), warp: 0.06, vignette: 0.028, lobes: [
        BeautifyGradientLobe(0.10, 0.10, rx: 0.66, ry: 0.60, 0.96, 0.95, 0.93, weight: 1.30),
        BeautifyGradientLobe(0.90, 0.14, rx: 0.64, ry: 0.58, 0.89, 0.91, 0.94, weight: 1.25),
        BeautifyGradientLobe(0.12, 0.88, rx: 0.64, ry: 0.58, 0.91, 0.91, 0.93, weight: 1.20),
        BeautifyGradientLobe(0.88, 0.90, rx: 0.64, ry: 0.58, 0.85, 0.87, 0.91, weight: 1.22),
        BeautifyGradientLobe(0.50, 0.04, rx: 0.54, ry: 0.36, 0.96, 0.96, 0.97, weight: 0.75),
    ]),

    // MARK: Row 2 — Luminous Silk & Pastels (bright UI cards, docs, charts)
    makeStyle("Silk Coral & Iris", base: (0.78, 0.68, 0.88), warp: 0.09, vignette: 0.04,
              keyLight: BeautifyKeyLight(x: 0.45, y: 0.04, intensity: 0.04, radius: 0.45), lobes: [
        BeautifyGradientLobe(0.10, 0.12, rx: 0.64, ry: 0.58, 0.99, 0.56, 0.44, weight: 1.35),
        BeautifyGradientLobe(0.14, 0.88, rx: 0.60, ry: 0.55, 0.95, 0.42, 0.68, weight: 1.20),
        BeautifyGradientLobe(0.90, 0.15, rx: 0.64, ry: 0.58, 0.46, 0.82, 0.98, weight: 1.30),
        BeautifyGradientLobe(0.86, 0.90, rx: 0.60, ry: 0.56, 0.55, 0.48, 0.96, weight: 1.25),
        BeautifyGradientLobe(0.50, 0.04, rx: 0.50, ry: 0.34, 0.98, 0.74, 0.82, weight: 0.72),
    ]),
    makeStyle("Peach Blossom", base: (0.96, 0.78, 0.76), warp: 0.08, vignette: 0.035,
              keyLight: BeautifyKeyLight(x: 0.25, y: 0.08, intensity: 0.04, radius: 0.5), lobes: [
        BeautifyGradientLobe(0.12, 0.10, rx: 0.65, ry: 0.58, 1.00, 0.88, 0.72, weight: 1.30),
        BeautifyGradientLobe(0.88, 0.14, rx: 0.62, ry: 0.56, 0.98, 0.62, 0.60, weight: 1.25),
        BeautifyGradientLobe(0.14, 0.90, rx: 0.60, ry: 0.55, 0.96, 0.52, 0.68, weight: 1.20),
        BeautifyGradientLobe(0.88, 0.88, rx: 0.62, ry: 0.55, 0.86, 0.64, 0.92, weight: 1.15),
        BeautifyGradientLobe(0.50, 0.95, rx: 0.52, ry: 0.36, 0.99, 0.78, 0.72, weight: 0.70),
    ]),
    makeStyle("Lavender Mist", base: (0.80, 0.76, 0.94), warp: 0.09, vignette: 0.035, lobes: [
        BeautifyGradientLobe(0.10, 0.12, rx: 0.64, ry: 0.58, 0.88, 0.78, 0.99, weight: 1.30),
        BeautifyGradientLobe(0.90, 0.12, rx: 0.62, ry: 0.56, 0.62, 0.84, 0.98, weight: 1.25),
        BeautifyGradientLobe(0.14, 0.88, rx: 0.60, ry: 0.55, 0.94, 0.70, 0.90, weight: 1.20),
        BeautifyGradientLobe(0.86, 0.88, rx: 0.60, ry: 0.55, 0.58, 0.60, 0.96, weight: 1.20),
        BeautifyGradientLobe(0.50, 0.04, rx: 0.52, ry: 0.34, 0.92, 0.90, 0.99, weight: 0.70),
    ]),
    makeStyle("Nordic Studio Mist", base: (0.87, 0.89, 0.93), warp: 0.07, vignette: 0.03,
              keyLight: BeautifyKeyLight(x: 0.5, y: 0.05, intensity: 0.03, radius: 0.55), lobes: [
        BeautifyGradientLobe(0.10, 0.10, rx: 0.68, ry: 0.60, 0.97, 0.94, 0.90, weight: 1.25),
        BeautifyGradientLobe(0.92, 0.14, rx: 0.65, ry: 0.60, 0.80, 0.88, 0.96, weight: 1.20),
        BeautifyGradientLobe(0.14, 0.90, rx: 0.60, ry: 0.55, 0.84, 0.85, 0.92, weight: 1.15),
        BeautifyGradientLobe(0.88, 0.88, rx: 0.62, ry: 0.55, 0.74, 0.81, 0.90, weight: 1.15),
        BeautifyGradientLobe(0.50, 0.05, rx: 0.55, ry: 0.38, 0.98, 0.97, 0.95, weight: 0.80),
    ]),
    makeStyle("Sunlit Sand & Apricot", base: (0.93, 0.86, 0.80), warp: 0.08, vignette: 0.035, lobes: [
        BeautifyGradientLobe(0.10, 0.10, rx: 0.65, ry: 0.58, 0.99, 0.88, 0.70, weight: 1.30),
        BeautifyGradientLobe(0.90, 0.14, rx: 0.62, ry: 0.58, 0.96, 0.66, 0.58, weight: 1.20),
        BeautifyGradientLobe(0.14, 0.90, rx: 0.60, ry: 0.55, 0.96, 0.92, 0.88, weight: 1.20),
        BeautifyGradientLobe(0.88, 0.90, rx: 0.60, ry: 0.55, 0.84, 0.58, 0.54, weight: 1.15),
        BeautifyGradientLobe(0.50, 0.96, rx: 0.52, ry: 0.35, 0.94, 0.76, 0.72, weight: 0.75),
    ]),
    makeStyle("Mint Glacier", base: (0.76, 0.92, 0.90), warp: 0.08, vignette: 0.035, lobes: [
        BeautifyGradientLobe(0.10, 0.12, rx: 0.64, ry: 0.58, 0.64, 0.95, 0.84, weight: 1.30),
        BeautifyGradientLobe(0.90, 0.14, rx: 0.64, ry: 0.58, 0.62, 0.86, 0.98, weight: 1.25),
        BeautifyGradientLobe(0.12, 0.90, rx: 0.60, ry: 0.55, 0.90, 0.97, 0.93, weight: 1.15),
        BeautifyGradientLobe(0.88, 0.88, rx: 0.60, ry: 0.55, 0.44, 0.78, 0.92, weight: 1.20),
        BeautifyGradientLobe(0.50, 0.04, rx: 0.52, ry: 0.34, 0.88, 0.98, 0.96, weight: 0.70),
    ]),

    // MARK: Row 3 — Vibrant Studio & Editorial (CleanShot / Linear / Apple)
    makeStyle("Ultraviolet Velvet", base: (0.36, 0.18, 0.72), warp: 0.11, vignette: 0.045,
              keyLight: BeautifyKeyLight(x: 0.82, y: 0.10, intensity: 0.05, radius: 0.45), isDark: true, lobes: [
        BeautifyGradientLobe(0.10, 0.10, rx: 0.60, ry: 0.54, 0.62, 0.16, 0.96, weight: 1.30),
        BeautifyGradientLobe(0.90, 0.12, rx: 0.62, ry: 0.56, 0.98, 0.32, 0.62, weight: 1.30),
        BeautifyGradientLobe(0.12, 0.90, rx: 0.60, ry: 0.55, 0.18, 0.24, 0.94, weight: 1.25),
        BeautifyGradientLobe(0.88, 0.90, rx: 0.58, ry: 0.54, 0.54, 0.20, 0.86, weight: 1.20),
        BeautifyGradientLobe(0.50, 0.04, rx: 0.48, ry: 0.32, 0.92, 0.48, 0.88, weight: 0.75),
    ]),
    makeStyle("Sunset Ember", base: (0.86, 0.36, 0.42), warp: 0.10, vignette: 0.045,
              keyLight: BeautifyKeyLight(x: 0.16, y: 0.10, intensity: 0.05, radius: 0.48), lobes: [
        BeautifyGradientLobe(0.10, 0.10, rx: 0.62, ry: 0.56, 1.00, 0.78, 0.28, weight: 1.35),
        BeautifyGradientLobe(0.90, 0.12, rx: 0.62, ry: 0.56, 0.98, 0.42, 0.34, weight: 1.25),
        BeautifyGradientLobe(0.12, 0.90, rx: 0.60, ry: 0.54, 0.92, 0.24, 0.54, weight: 1.25),
        BeautifyGradientLobe(0.88, 0.88, rx: 0.58, ry: 0.54, 0.44, 0.16, 0.64, weight: 1.20),
        BeautifyGradientLobe(0.50, 0.04, rx: 0.50, ry: 0.32, 1.00, 0.64, 0.40, weight: 0.75),
    ]),
    makeStyle("Oceanic Cyan", base: (0.10, 0.44, 0.82), warp: 0.10, vignette: 0.045,
              keyLight: BeautifyKeyLight(x: 0.82, y: 0.12, intensity: 0.06, radius: 0.45), isDark: true, lobes: [
        BeautifyGradientLobe(0.10, 0.12, rx: 0.60, ry: 0.56, 0.08, 0.26, 0.74, weight: 1.25),
        BeautifyGradientLobe(0.90, 0.10, rx: 0.62, ry: 0.56, 0.22, 0.86, 0.96, weight: 1.35),
        BeautifyGradientLobe(0.14, 0.88, rx: 0.60, ry: 0.54, 0.06, 0.16, 0.56, weight: 1.25),
        BeautifyGradientLobe(0.88, 0.90, rx: 0.60, ry: 0.54, 0.16, 0.62, 0.92, weight: 1.20),
        BeautifyGradientLobe(0.52, 0.04, rx: 0.48, ry: 0.32, 0.42, 0.94, 0.98, weight: 0.75),
    ]),
    makeStyle("Emerald Mirage", base: (0.14, 0.58, 0.46), warp: 0.10, vignette: 0.04, isDark: true, lobes: [
        BeautifyGradientLobe(0.10, 0.12, rx: 0.62, ry: 0.56, 0.18, 0.88, 0.58, weight: 1.30),
        BeautifyGradientLobe(0.90, 0.12, rx: 0.62, ry: 0.56, 0.16, 0.78, 0.86, weight: 1.25),
        BeautifyGradientLobe(0.12, 0.90, rx: 0.60, ry: 0.54, 0.06, 0.36, 0.34, weight: 1.25),
        BeautifyGradientLobe(0.88, 0.90, rx: 0.60, ry: 0.54, 0.08, 0.28, 0.58, weight: 1.25),
        BeautifyGradientLobe(0.50, 0.04, rx: 0.50, ry: 0.32, 0.52, 0.94, 0.66, weight: 0.70),
    ]),
    makeStyle("Opal Prism", base: (0.64, 0.74, 0.92), warp: 0.11, vignette: 0.035, lobes: [
        BeautifyGradientLobe(0.10, 0.10, rx: 0.62, ry: 0.56, 0.99, 0.66, 0.42, weight: 1.30),
        BeautifyGradientLobe(0.90, 0.12, rx: 0.62, ry: 0.56, 0.28, 0.88, 0.92, weight: 1.30),
        BeautifyGradientLobe(0.12, 0.90, rx: 0.60, ry: 0.55, 0.88, 0.46, 0.78, weight: 1.20),
        BeautifyGradientLobe(0.88, 0.90, rx: 0.60, ry: 0.55, 0.42, 0.52, 0.98, weight: 1.25),
        BeautifyGradientLobe(0.50, 0.04, rx: 0.50, ry: 0.34, 0.98, 0.86, 0.62, weight: 0.75),
    ]),
    makeStyle("Rosewood Dusk", base: (0.58, 0.28, 0.48), warp: 0.09, vignette: 0.045, isDark: true, lobes: [
        BeautifyGradientLobe(0.10, 0.12, rx: 0.62, ry: 0.56, 0.94, 0.54, 0.48, weight: 1.25),
        BeautifyGradientLobe(0.90, 0.14, rx: 0.62, ry: 0.56, 0.82, 0.36, 0.58, weight: 1.20),
        BeautifyGradientLobe(0.12, 0.90, rx: 0.58, ry: 0.54, 0.36, 0.14, 0.38, weight: 1.25),
        BeautifyGradientLobe(0.88, 0.88, rx: 0.58, ry: 0.54, 0.24, 0.16, 0.48, weight: 1.25),
        BeautifyGradientLobe(0.48, 0.04, rx: 0.48, ry: 0.32, 0.98, 0.72, 0.62, weight: 0.70),
    ]),

    // MARK: Row 4 — Deep Glass & Dark Mode (Sequoia / Aurora / Code / Terminal)
    makeStyle("Sequoia Dusk", base: (0.09, 0.11, 0.24), warp: 0.11, vignette: 0.05,
              keyLight: BeautifyKeyLight(x: 0.14, y: 0.10, intensity: 0.05, radius: 0.45), isDark: true, lobes: [
        BeautifyGradientLobe(0.08, 0.08, rx: 0.58, ry: 0.52, 0.94, 0.42, 0.32, weight: 1.18),
        BeautifyGradientLobe(0.88, 0.12, rx: 0.62, ry: 0.55, 0.24, 0.46, 0.92, weight: 1.22),
        BeautifyGradientLobe(0.16, 0.90, rx: 0.56, ry: 0.50, 0.46, 0.18, 0.52, weight: 1.12),
        BeautifyGradientLobe(0.86, 0.88, rx: 0.56, ry: 0.50, 0.07, 0.20, 0.42, weight: 1.18),
        BeautifyGradientLobe(0.50, 0.96, rx: 0.55, ry: 0.32, 0.78, 0.34, 0.52, weight: 0.68),
    ]),
    makeStyle("Aurora Obsidian", base: (0.04, 0.06, 0.10), warp: 0.12, vignette: 0.04,
              keyLight: BeautifyKeyLight(x: 0.50, y: 0.04, intensity: 0.04, radius: 0.42), isDark: true, lobes: [
        BeautifyGradientLobe(0.10, 0.08, rx: 0.56, ry: 0.46, 0.08, 0.78, 0.68, weight: 1.18),
        BeautifyGradientLobe(0.90, 0.12, rx: 0.56, ry: 0.48, 0.22, 0.44, 0.96, weight: 1.18),
        BeautifyGradientLobe(0.14, 0.92, rx: 0.52, ry: 0.46, 0.05, 0.10, 0.20, weight: 1.22),
        BeautifyGradientLobe(0.88, 0.90, rx: 0.52, ry: 0.46, 0.44, 0.20, 0.72, weight: 0.96),
        BeautifyGradientLobe(0.50, 0.04, rx: 0.46, ry: 0.28, 0.18, 0.86, 0.76, weight: 0.72),
    ]),
    makeStyle("Midnight Indigo", base: (0.06, 0.08, 0.22), warp: 0.10, vignette: 0.045, isDark: true, lobes: [
        BeautifyGradientLobe(0.10, 0.10, rx: 0.60, ry: 0.54, 0.26, 0.28, 0.78, weight: 1.25),
        BeautifyGradientLobe(0.90, 0.12, rx: 0.60, ry: 0.54, 0.14, 0.48, 0.86, weight: 1.20),
        BeautifyGradientLobe(0.12, 0.90, rx: 0.56, ry: 0.50, 0.05, 0.06, 0.16, weight: 1.25),
        BeautifyGradientLobe(0.88, 0.90, rx: 0.56, ry: 0.50, 0.34, 0.16, 0.62, weight: 1.15),
        BeautifyGradientLobe(0.50, 0.04, rx: 0.48, ry: 0.30, 0.42, 0.46, 0.94, weight: 0.70),
    ]),
    makeStyle("Velvet Burgundy", base: (0.18, 0.05, 0.12), warp: 0.10, vignette: 0.045, isDark: true, lobes: [
        BeautifyGradientLobe(0.10, 0.10, rx: 0.58, ry: 0.52, 0.76, 0.26, 0.38, weight: 1.20),
        BeautifyGradientLobe(0.90, 0.14, rx: 0.58, ry: 0.52, 0.92, 0.56, 0.48, weight: 1.10),
        BeautifyGradientLobe(0.14, 0.90, rx: 0.54, ry: 0.50, 0.16, 0.04, 0.12, weight: 1.25),
        BeautifyGradientLobe(0.88, 0.88, rx: 0.54, ry: 0.50, 0.42, 0.10, 0.28, weight: 1.18),
        BeautifyGradientLobe(0.50, 0.04, rx: 0.46, ry: 0.30, 0.94, 0.64, 0.52, weight: 0.68),
    ]),
    makeStyle("Volcanic Amber", base: (0.08, 0.05, 0.05), warp: 0.11, vignette: 0.045, isDark: true, lobes: [
        BeautifyGradientLobe(0.10, 0.10, rx: 0.56, ry: 0.48, 0.96, 0.52, 0.14, weight: 1.22),
        BeautifyGradientLobe(0.90, 0.14, rx: 0.56, ry: 0.48, 0.64, 0.18, 0.10, weight: 1.15),
        BeautifyGradientLobe(0.14, 0.90, rx: 0.54, ry: 0.50, 0.07, 0.04, 0.05, weight: 1.28),
        BeautifyGradientLobe(0.88, 0.88, rx: 0.54, ry: 0.50, 0.88, 0.32, 0.12, weight: 1.15),
        BeautifyGradientLobe(0.48, 0.04, rx: 0.46, ry: 0.28, 1.00, 0.72, 0.28, weight: 0.72),
    ]),
    makeStyle("Deep Forest", base: (0.04, 0.10, 0.08), warp: 0.10, vignette: 0.045, isDark: true, lobes: [
        BeautifyGradientLobe(0.10, 0.10, rx: 0.58, ry: 0.52, 0.12, 0.58, 0.44, weight: 1.22),
        BeautifyGradientLobe(0.90, 0.14, rx: 0.58, ry: 0.52, 0.10, 0.44, 0.56, weight: 1.18),
        BeautifyGradientLobe(0.14, 0.90, rx: 0.54, ry: 0.50, 0.03, 0.08, 0.07, weight: 1.25),
        BeautifyGradientLobe(0.88, 0.88, rx: 0.54, ry: 0.50, 0.06, 0.26, 0.24, weight: 1.20),
        BeautifyGradientLobe(0.50, 0.04, rx: 0.46, ry: 0.28, 0.26, 0.74, 0.54, weight: 0.68),
    ]),

    // MARK: Row 5 — Minimal Neutrals & Metallic Studio (Apple hardware feel)
    makeStyle("Titanium Silver", base: (0.82, 0.83, 0.86), warp: 0.06, vignette: 0.04,
              keyLight: BeautifyKeyLight(x: 0.35, y: 0.06, intensity: 0.04, radius: 0.5), lobes: [
        BeautifyGradientLobe(0.10, 0.10, rx: 0.66, ry: 0.60, 0.94, 0.94, 0.96, weight: 1.30),
        BeautifyGradientLobe(0.90, 0.14, rx: 0.66, ry: 0.60, 0.84, 0.86, 0.90, weight: 1.20),
        BeautifyGradientLobe(0.14, 0.90, rx: 0.62, ry: 0.58, 0.76, 0.78, 0.82, weight: 1.20),
        BeautifyGradientLobe(0.88, 0.88, rx: 0.62, ry: 0.58, 0.64, 0.66, 0.71, weight: 1.25),
        BeautifyGradientLobe(0.50, 0.04, rx: 0.55, ry: 0.36, 0.97, 0.97, 0.98, weight: 0.75),
    ]),
    makeStyle("Warm Alabaster", base: (0.94, 0.92, 0.88), warp: 0.06, vignette: 0.03, lobes: [
        BeautifyGradientLobe(0.10, 0.10, rx: 0.66, ry: 0.60, 0.99, 0.98, 0.95, weight: 1.30),
        BeautifyGradientLobe(0.90, 0.14, rx: 0.66, ry: 0.60, 0.95, 0.91, 0.85, weight: 1.20),
        BeautifyGradientLobe(0.14, 0.90, rx: 0.62, ry: 0.58, 0.92, 0.89, 0.84, weight: 1.20),
        BeautifyGradientLobe(0.88, 0.88, rx: 0.62, ry: 0.58, 0.85, 0.81, 0.75, weight: 1.22),
        BeautifyGradientLobe(0.50, 0.05, rx: 0.55, ry: 0.36, 1.00, 0.99, 0.97, weight: 0.75),
    ]),
    makeStyle("Space Black", base: (0.07, 0.07, 0.09), warp: 0.07, vignette: 0.04,
              keyLight: BeautifyKeyLight(x: 0.45, y: 0.04, intensity: 0.04, radius: 0.48), isDark: true, lobes: [
        BeautifyGradientLobe(0.12, 0.08, rx: 0.62, ry: 0.54, 0.18, 0.19, 0.22, weight: 1.25),
        BeautifyGradientLobe(0.88, 0.12, rx: 0.62, ry: 0.54, 0.13, 0.14, 0.17, weight: 1.20),
        BeautifyGradientLobe(0.14, 0.90, rx: 0.58, ry: 0.54, 0.06, 0.06, 0.08, weight: 1.25),
        BeautifyGradientLobe(0.88, 0.88, rx: 0.58, ry: 0.54, 0.04, 0.04, 0.05, weight: 1.25),
        BeautifyGradientLobe(0.50, 0.04, rx: 0.52, ry: 0.32, 0.24, 0.25, 0.28, weight: 0.72),
    ]),
    makeStyle("Slate Graphite", base: (0.24, 0.28, 0.34), warp: 0.07, vignette: 0.04, isDark: true, lobes: [
        BeautifyGradientLobe(0.10, 0.10, rx: 0.64, ry: 0.58, 0.42, 0.48, 0.56, weight: 1.25),
        BeautifyGradientLobe(0.90, 0.14, rx: 0.64, ry: 0.58, 0.32, 0.38, 0.46, weight: 1.20),
        BeautifyGradientLobe(0.14, 0.90, rx: 0.60, ry: 0.56, 0.20, 0.23, 0.29, weight: 1.22),
        BeautifyGradientLobe(0.88, 0.88, rx: 0.60, ry: 0.56, 0.14, 0.17, 0.22, weight: 1.25),
        BeautifyGradientLobe(0.50, 0.04, rx: 0.52, ry: 0.34, 0.52, 0.57, 0.65, weight: 0.72),
    ]),
    makeStyle("Champagne Gold", base: (0.90, 0.84, 0.72), warp: 0.07, vignette: 0.035, lobes: [
        BeautifyGradientLobe(0.10, 0.10, rx: 0.64, ry: 0.58, 0.98, 0.94, 0.84, weight: 1.30),
        BeautifyGradientLobe(0.90, 0.14, rx: 0.64, ry: 0.58, 0.93, 0.82, 0.62, weight: 1.22),
        BeautifyGradientLobe(0.14, 0.90, rx: 0.60, ry: 0.56, 0.86, 0.76, 0.60, weight: 1.20),
        BeautifyGradientLobe(0.88, 0.88, rx: 0.60, ry: 0.56, 0.74, 0.62, 0.46, weight: 1.22),
        BeautifyGradientLobe(0.50, 0.04, rx: 0.52, ry: 0.34, 0.99, 0.96, 0.88, weight: 0.75),
    ]),
    makeStyle("Porcelain Blue", base: (0.86, 0.92, 0.97), warp: 0.07, vignette: 0.03, lobes: [
        BeautifyGradientLobe(0.10, 0.10, rx: 0.66, ry: 0.60, 0.96, 0.98, 1.00, weight: 1.30),
        BeautifyGradientLobe(0.90, 0.14, rx: 0.66, ry: 0.60, 0.78, 0.90, 0.99, weight: 1.25),
        BeautifyGradientLobe(0.14, 0.90, rx: 0.62, ry: 0.58, 0.82, 0.88, 0.98, weight: 1.20),
        BeautifyGradientLobe(0.88, 0.88, rx: 0.62, ry: 0.58, 0.66, 0.80, 0.95, weight: 1.22),
        BeautifyGradientLobe(0.50, 0.04, rx: 0.54, ry: 0.36, 0.95, 0.98, 1.00, weight: 0.75),
    ]),
]

/// Configuration for beautify effect rendering
struct BeautifyConfig {
    /// Sentinel style index for a user-picked custom image background.
    static let customImageStyleIndex = -1
    /// Sentinel style index for the current Mac desktop wallpaper background.
    static let wallpaperStyleIndex = -2
    /// UserDefaults key remembering the last selected gradient preset when switching away to wallpaper/custom.
    static let lastGradientStyleIndexKey = "beautifyLastGradientStyleIndex"

    var mode: BeautifyMode = .window
    var styleIndex: Int = 0
    var padding: CGFloat = 48        // 16..96
    var cornerRadius: CGFloat = 10   // 0..100 (UI slider range)
    var shadowRadius: CGFloat = 20   // 0..100
    var grainIntensity: CGFloat = 0.013 // 0..0.035 (UI slider 0..35)
    var bgRadius: CGFloat = 8        // 0..30 (outer background corner radius)
    var isWindowSnap: Bool = false   // true = selection came from window snap, skip synthetic title bar
    var customBackgroundImage: NSImage?  // custom or wallpaper image background (nil = use gradient)
    var backgroundBlur: CGFloat = 0      // 0..50 blur radius for image background
    /// Pre-rendered CGImage of custom/wallpaper background (with blur applied). Set via `prepareBackgroundCache()`.
    var cachedBackgroundCGImage: CGImage?

    /// Whether an image background (custom or wallpaper) is active.
    var isCustomBackground: Bool { customBackgroundImage != nil }

    /// Whether the selected background mode is a custom user-picked image.
    var isCustomImageBackground: Bool { styleIndex == Self.customImageStyleIndex }

    /// Whether the selected background mode is the local Mac wallpaper.
    var isWallpaperBackground: Bool { styleIndex == Self.wallpaperStyleIndex }

    /// Whether the selected background mode uses a raster image rather than a procedural gradient.
    var usesImageBackground: Bool { isCustomImageBackground || isWallpaperBackground }

    /// Clamps any raw index into a valid gradient preset index.
    static func normalizedGradientIndex(_ index: Int) -> Int {
        let count = beautifyStyles.count
        guard count > 0 else { return 0 }
        return ((index % count) + count) % count
    }

    /// Pre-render the custom background image (with blur) into a CGImage for fast drawing.
    /// Call once when the image or blur changes, not on every draw.
    /// - Parameter blurFunction: A function that applies Gaussian blur to a CGImage
    mutating func prepareBackgroundCache(blurFunction: (CGImage, CGFloat) -> CGImage?) {
        guard let bgImage = customBackgroundImage else {
            cachedBackgroundCGImage = nil
            return
        }
        var source = bgImage
        if backgroundBlur > 0,
           let cgImg = bgImage.cgImage(forProposedRect: nil, context: nil, hints: nil),
           let blurredCG = blurFunction(cgImg, backgroundBlur) {
            source = NSImage(cgImage: blurredCG, size: bgImage.size)
        }
        cachedBackgroundCGImage = source.cgImage(forProposedRect: nil, context: nil, hints: nil)
    }

    /// Convenience: the resolved style from styles array
    var style: BeautifyStyle {
        return beautifyStyles[Self.normalizedGradientIndex(styleIndex)]
    }
}
