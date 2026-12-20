import CoreGraphics

extension DSL.Model.Style {

    struct VisualEffect: Decodable {
        typealias Entity = ConcreteEntity<Self>

        let blur: BackgroundBlur?
        let glass: Glass?
        /// When `true` on an iOS 26 glass effect, the owning view's content is
        /// hosted *inside* the glass (`UIVisualEffectView.contentView`) so it
        /// refracts/morphs with the glass, and the glass is made interactive.
        /// Defaults to `false` — glass stays a background layer with content
        /// layered above it (unchanged behaviour). No effect on blur effects or
        /// below iOS 26.
        let container: Bool?
        /// A blur of this radius without a tint, instead of a system style.
        let blurRadius: CGFloat?
        /// With `blurRadius`: the edge where the blur has tapered to nothing.
        let taper: Edge?

        /// A colour laid over glass (styles.md, Glass tint): iOS 26
        /// `UIGlassEffect.tintColor`; earlier iOS draws it over the fallback
        /// blur. Hex, themed colour, colour style id or colour expression. Since 0.7.27.
        @Wrapped var tint: Color.Themed?

        /// Glass that merges (styles.md): this view draws no glass of its own,
        /// and the glass of its descendants is drawn together, flowing into
        /// one shape when nearer than `spacing`. Since 0.7.27.
        let glassGroup: Bool?
        /// With `glassGroup`: how near two glass shapes start to merge, in points.
        let spacing: CGFloat?

        enum Edge: String, Codable { case top, bottom, leading, trailing }

        private enum CodingKeys: String, CodingKey { case blur, glass, container, blurRadius, taper, tint, glassGroup, spacing }

        init(blur: BackgroundBlur? = nil, glass: Glass? = nil, container: Bool? = nil, blurRadius: CGFloat? = nil, taper: Edge? = nil) {
            self.blur = blur
            self.glass = glass
            self.container = container
            self.blurRadius = blurRadius
            self.taper = taper
            self.glassGroup = nil
            self.spacing = nil
            _tint = .none
        }

        init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            blur = try c.decodeIfPresent(BackgroundBlur.self, forKey: .blur)
            glass = try c.decodeIfPresent(Glass.self, forKey: .glass)
            container = try c.decodeIfPresent(Bool.self, forKey: .container)
            blurRadius = try c.decodeIfPresent(CGFloat.self, forKey: .blurRadius)
            taper = try c.decodeIfPresent(Edge.self, forKey: .taper)
            glassGroup = try? c.decodeIfPresent(Bool.self, forKey: .glassGroup)
            spacing = try? c.decodeIfPresent(CGFloat.self, forKey: .spacing)
            // A mistyped tint is ignored (index.md, Unknown and mistyped values).
            _tint = ((try? c.decodeIfPresent(Wrapped<Color.Themed>.self, forKey: .tint)) ?? nil) ?? .none
        }
    }
}

extension DSL.Model.Style.VisualEffect: DSL.Model.Style.StylePointerResolvable {
    mutating func resolveStylePointers(resolver: (String) -> (any DSL.Model.Style.Entity)?) {
        _tint.resolvePointer(type: .key(.color), resolver: resolver)
    }

    func isResolved() -> Bool { tint?.isResolved() ?? true }

    func unresolvedPointerIds() -> [String] { _tint.unresolvedPointerIds() }
}
