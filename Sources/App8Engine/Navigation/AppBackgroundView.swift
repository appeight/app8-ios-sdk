import UIKit

/// The app's `background` (app.json): drawn once behind every screen, under
/// the navigation containers, so it stays still while screens move.
final class AppBackgroundView: UIView {

    private let materialView = MaterialView()

    init(style: DSL.Model.Style.View) {
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        accessibilityIdentifier = "app8.appBackground"
        addSubview(materialView)
        materialView.cMakeEqualToSuperview()
        if let material = style.material { materialView.update(material: material) }
        alpha = style.alpha ?? 1
    }

    required init?(coder: NSCoder) { nil }

    /// The app's background style with its pointers resolved, or nil when it draws nothing.
    static func resolve(_ background: DSL.Model.App.Background?, resolver: ((String) -> (any DSL.Model.Style.Entity)?)?) -> DSL.Model.Style.View? {
        guard var style = background?.style else { return nil }
        if let resolver { style.resolveStylePointers(resolver: resolver) }
        return style.material == nil ? nil : style
    }

    /// Puts the background behind everything else in `view`.
    static func install(in view: UIView, context: App8Context) {
        guard let style = context.appBackground else { return }
        let background = AppBackgroundView(style: style)
        background.frame = view.bounds
        background.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.insertSubview(background, at: 0)
    }
}
