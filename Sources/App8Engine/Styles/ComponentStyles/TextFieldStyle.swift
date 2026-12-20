import UIKit

extension DSL.Model.Style {

    struct TextField: Decodable, BaseStyleProtocol, StylePointerResolvable, MergeableStyle {

        let contentMode: View.ContentMode?
        @Wrapped var material: Material?
        @Alpha var alpha: CGFloat?
        let transform: View.Transform?

        @Wrapped var text: TextModel?
        @Wrapped var placeholder: TextModel?
        @Wrapped var tintColor: Color.Themed?

        /// Content padding. Defaults: top=0, left=12, bottom=0, right=12.
        let padding: DSL.Model.EdgeInsets?

        mutating func resolveStylePointers(resolver: (String) -> (any Entity)?) {
            _material.resolvePointer(type: .key(.material), resolver: resolver)
            _text.resolvePointer(type: .key(.text), resolver: resolver)
            _placeholder.resolvePointer(type: .key(.text), resolver: resolver)
            _tintColor.resolvePointer(type: .key(.color), resolver: resolver)
        }

        func isResolved() -> Bool {
            (material?.isResolved() ?? true) &&
            (text?.isResolved() ?? true) &&
            (placeholder?.isResolved() ?? true) &&
            (tintColor?.isResolved() ?? true)
        }

        /// Uses self's properties where present, falling back to `base`.
        /// Present: a pointer or an inline value (inline values were dropped,
        /// so a state's inline material, an outline in the focused state for
        /// one, never drew).
        func merging(withBase base: Any) -> TextField? {
            guard var base = base as? TextField else { return nil }
            if _material.isSet { base._material = _material }
            if _text.isSet { base._text = _text }
            if _placeholder.isSet { base._placeholder = _placeholder }
            if _tintColor.isSet { base._tintColor = _tintColor }
            return base
        }
    }
}

extension DSL.Model.Style.TextField: DSL.Model.Style.AlphaExpressionHolder {
    var alphaSlot: DSL.Model.Style.Alpha {
        get { _alpha }
        set { _alpha = newValue }
    }
}
