import UIKit

/// The mask of `style.edgeFade`: a vertical and a horizontal gradient, the second masking the first.
final class EdgeFadeView: UIView {
    var fade: DSL.Model.Style.View.EdgeFade? { didSet { setNeedsLayout() } }
    private let vertical = CAGradientLayer()
    private let horizontal = CAGradientLayer()

    init() {
        super.init(frame: .zero)
        horizontal.startPoint = CGPoint(x: 0, y: 0.5)
        horizontal.endPoint = CGPoint(x: 1, y: 0.5)
        layer.addSublayer(vertical)
        vertical.mask = horizontal
    }

    required init?(coder: NSCoder) { nil }

    func update(in view: UIView) {
        guard let fade, view.bounds.width > 0, view.bounds.height > 0 else { return }
        let rtl = view.effectiveUserInterfaceLayoutDirection == .rightToLeft
        let safe = view.safeAreaInsets
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        frame = view.bounds
        vertical.frame = bounds
        horizontal.frame = bounds
        Self.set(vertical, length: bounds.height, start: (fade.top, safe.top), end: (fade.bottom, safe.bottom))
        Self.set(
            horizontal, length: bounds.width,
            start: (rtl ? fade.trailing : fade.leading, safe.left),
            end: (rtl ? fade.leading : fade.trailing, safe.right)
        )
        CATransaction.commit()
    }

    private static func set(
        _ layer: CAGradientLayer, length: CGFloat,
        start: (DSL.Model.Style.View.EdgeFade.Side?, CGFloat), end: (DSL.Model.Style.View.EdgeFade.Side?, CGFloat)
    ) {
        var colors = [UIColor.black.cgColor, UIColor.black.cgColor]
        var stops: [CGFloat] = [0, 1]
        let clear = UIColor.black.withAlphaComponent(0).cgColor
        if let (clearEnd, opaque) = points(start) {
            colors.insert(contentsOf: [clear, clear], at: 0)
            stops = [0, clearEnd / length, opaque / length, 1]
        }
        if let (clearEnd, opaque) = points(end) {
            colors.append(contentsOf: [clear, clear])
            stops.removeLast()
            stops.append(contentsOf: [1 - opaque / length, 1 - clearEnd / length, 1])
        }
        layer.colors = colors
        layer.locations = stops.map { NSNumber(value: Double(min(max($0, 0), 1))) }
    }

    /// Distances from the edge where the clear part ends and where the content is opaque.
    private static func points(_ side: (DSL.Model.Style.View.EdgeFade.Side?, CGFloat)) -> (CGFloat, CGFloat)? {
        guard let fade = side.0 else { return nil }
        let clear = (fade.inset ?? 0) + (fade.safeArea == false ? 0 : side.1)
        return (clear, clear + fade.length)
    }
}
