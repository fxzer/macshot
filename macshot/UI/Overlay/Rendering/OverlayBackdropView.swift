import AppKit
import QuartzCore

/// 截图像素与暗化遮罩由 Core Animation 合成，画布只绘制交互内容。
final class OverlayBackdropView: NSView {
    private let imageLayer = CALayer()
    private let shadeLayer = CAShapeLayer()
    private var displayedImage: CGImage?
    private var cutouts: [CGRect] = []

    override init(frame: CGRect) {
        super.init(frame: frame)
        wantsLayer = true
        shadeLayer.fillColor = CGColor(gray: 0, alpha: 0.45)
        shadeLayer.fillRule = .evenOdd
        layer?.addSublayer(imageLayer)
        layer?.addSublayer(shadeLayer)
        updateLayers()
    }

    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        if imageLayer.frame != bounds { updateLayers() }
    }

    func update(image: CGImage?, cutouts: [CGRect]) {
        let imageChanged = displayedImage !== image
        let maskChanged = self.cutouts != cutouts || imageLayer.frame != bounds
        guard imageChanged || maskChanged else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if imageChanged {
            displayedImage = image
            imageLayer.contents = image
            shadeLayer.isHidden = image == nil
        }
        if maskChanged {
            self.cutouts = cutouts
            updateLayers()
        }
        CATransaction.commit()
    }

    private func updateLayers() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        imageLayer.frame = bounds
        shadeLayer.frame = bounds
        let path = CGMutablePath()
        path.addRect(shadeLayer.bounds)
        path.addRects(cutouts)
        shadeLayer.path = path
        shadeLayer.isHidden = displayedImage == nil
        CATransaction.commit()
    }
}
