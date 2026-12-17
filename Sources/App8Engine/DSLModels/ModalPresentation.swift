// Declarative geometry + chrome for a *sized* modal presentation.
//
// A `ScreenTransition` with `mode: modal` may carry a `presentation` block that
// describes the presented container's frame (relatively or absolutely, like
// layout) and its chrome (corner radius, shadow). Without it, a modal covers the
// whole container as before — so the block is purely additive.
//
// Motion stays on the transition (`preset` / `from` / `to` / `animation`); this
// block is only about *where* and *how big* the container sits and how it is
// clipped. The presented screen's own `style.material` remains its background, so
// there is no second styling system here — only `corner` (reusing `Style.Corner`)
// and `shadow` (reusing `Style.Shadow`).

import UIKit

extension DSL.Model.ScreenTransition {

    /// Container geometry + chrome for a sized modal. All fields optional so a
    /// preset (`popup` / `sheet`) can seed defaults and the author overrides only
    /// what differs.
    struct ModalPresentation: Decodable, Sendable {
        /// Container width. Default `.fraction(0.86)` (see `Resolved` defaults).
        var width: ModalDimension?
        /// Container height. `.ratio` is valid here (a multiple of the resolved
        /// width); default `.ratio(0.62)`.
        var height: ModalDimension?
        /// With `height: "content"`: the most the card grows to (points or
        /// `"NN%"`). Default: the available height. Since 0.7.27.
        var maxHeight: ModalDimension?
        /// Where the sized box sits in the available area. Default `.center`.
        var align: ModalAlign?
        /// Margins inset from the available area (safe area, unless
        /// `ignoresSafeArea`). Default `.zero`.
        var margin: ModalInsets?
        /// Corner radius + curve clipped onto the container. Reuses `Style.Corner`.
        var corner: DSL.Model.Style.Corner?
        /// Drop shadow rendered behind the (clipped) container. Reuses
        /// `Style.Shadow`. Colors should be inline (hex), like `dimming`.
        var shadow: DSL.Model.Style.Shadow?
        /// Lay the container out within the full container bounds rather than the
        /// safe area. Default `false`.
        var ignoresSafeArea: Bool?
        /// Re-center the container above the keyboard when it appears. Default `true`.
        var avoidsKeyboard: Bool?
        /// An anchored popup (transitions.md, "Anchored popup", since 0.7.27):
        /// the card sits beside a component or a tab instead of in the
        /// available area; `align` does not apply.
        var anchor: ModalAnchor?
        /// Which side of the anchor the card sits on. Default `top`.
        var edge: AnchorEdge?
        /// Distance from the anchor to the card's pointer (or its edge). Default 8.
        var spacing: Double?
        /// A pointer at the anchor's middle, in the card's own fill and shadow.
        var pointer: ModalPointer?
        /// The anchor stays above the dimming and can be tapped: the tap
        /// closes the popup and goes on to the anchor.
        var lift: Bool?
        /// `keyboardAlignment: "safeArea"`: with the keyboard up, a centred card
        /// centres between the top safe area and the keyboard's top (0.7.27).
        var keyboardAlignmentSafeArea: Bool = false

        private enum CodingKeys: String, CodingKey {
            case width, height, maxHeight, align, margin, corner, shadow, ignoresSafeArea, avoidsKeyboard
            case anchor, edge, spacing, pointer, lift, keyboardAlignment
        }

        init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            self.width = try c.decodeIfPresent(ModalDimension.self, forKey: .width)
            self.height = try c.decodeIfPresent(ModalDimension.self, forKey: .height)
            self.maxHeight = (try? c.decodeIfPresent(ModalDimension.self, forKey: .maxHeight)) ?? nil
            self.align = try c.decodeIfPresent(ModalAlign.self, forKey: .align)
            self.margin = try c.decodeIfPresent(ModalInsets.self, forKey: .margin)
            self.corner = try Self.decodeCorner(c, forKey: .corner)
            self.shadow = try c.decodeIfPresent(DSL.Model.Style.Shadow.self, forKey: .shadow)
            self.ignoresSafeArea = try c.decodeIfPresent(Bool.self, forKey: .ignoresSafeArea)
            self.avoidsKeyboard = try c.decodeIfPresent(Bool.self, forKey: .avoidsKeyboard)
            // Lenient: a mistyped anchor field is left out.
            self.anchor = (try? c.decodeIfPresent(ModalAnchor.self, forKey: .anchor)) ?? nil
            self.edge = (try? c.decodeIfPresent(AnchorEdge.self, forKey: .edge)) ?? nil
            self.spacing = (try? c.decodeIfPresent(Double.self, forKey: .spacing)) ?? nil
            self.pointer = (try? c.decodeIfPresent(ModalPointer.self, forKey: .pointer)) ?? nil
            self.lift = (try? c.decodeIfPresent(Bool.self, forKey: .lift)) ?? nil
            self.keyboardAlignmentSafeArea = ((try? c.decodeIfPresent(String.self, forKey: .keyboardAlignment)) ?? nil) == "safeArea"
        }

        init(
            width: ModalDimension? = nil,
            height: ModalDimension? = nil,
            maxHeight: ModalDimension? = nil,
            align: ModalAlign? = nil,
            margin: ModalInsets? = nil,
            corner: DSL.Model.Style.Corner? = nil,
            shadow: DSL.Model.Style.Shadow? = nil,
            ignoresSafeArea: Bool? = nil,
            avoidsKeyboard: Bool? = nil,
            anchor: ModalAnchor? = nil,
            edge: AnchorEdge? = nil,
            spacing: Double? = nil,
            pointer: ModalPointer? = nil,
            lift: Bool? = nil
        ) {
            self.width = width
            self.height = height
            self.maxHeight = maxHeight
            self.align = align
            self.margin = margin
            self.corner = corner
            self.shadow = shadow
            self.ignoresSafeArea = ignoresSafeArea
            self.avoidsKeyboard = avoidsKeyboard
            self.anchor = anchor
            self.edge = edge
            self.spacing = spacing
            self.pointer = pointer
            self.lift = lift
        }

        /// Lenient corner decode — a *superset* of `Style.Corner` so a transition
        /// can write the common shorthands without a mandatory `curve`:
        /// `28` · `"50%"` · `{ "radius": 28 }` · `{ "radius": 28, "curve": "circular" }`.
        /// `curve` defaults to `continuous`.
        private static func decodeCorner(
            _ c: KeyedDecodingContainer<CodingKeys>, forKey key: CodingKeys
        ) throws -> DSL.Model.Style.Corner? {
            guard c.contains(key), (try? c.decodeNil(forKey: key)) == false else { return nil }
            // Full `{ radius, curve }` form.
            if let full = try? c.decode(DSL.Model.Style.Corner.self, forKey: key) { return full }
            // Bare radius (`28` / `"50%"` / `{ type, value }`).
            if let radius = try? c.decode(DSL.Model.Style.Corner.Radius.self, forKey: key) {
                return DSL.Model.Style.Corner(radius: radius, curve: .continuous)
            }
            // Object with optional curve (`{ radius, curve? }`).
            let nested = try c.nestedContainer(keyedBy: CornerKeys.self, forKey: key)
            let radius = try nested.decode(DSL.Model.Style.Corner.Radius.self, forKey: .radius)
            let curve = (try nested.decodeIfPresent(DSL.Model.Style.Corner.Curve.self, forKey: .curve)) ?? .continuous
            return DSL.Model.Style.Corner(radius: radius, curve: curve)
        }

        private enum CornerKeys: String, CodingKey { case radius, curve }

        /// Field-by-field overlay of `override` onto `self` (override wins where
        /// present). Lets a `sheet` preset's defaults be tweaked one field at a
        /// time (`{ "preset": "sheet", "presentation": { "height": "50%" } }`).
        func merging(_ override: ModalPresentation?) -> ModalPresentation {
            guard let override else { return self }
            var merged = ModalPresentation(
                width: override.width ?? width,
                height: override.height ?? height,
                maxHeight: override.maxHeight ?? maxHeight,
                align: override.align ?? align,
                margin: override.margin ?? margin,
                corner: override.corner ?? corner,
                shadow: override.shadow ?? shadow,
                ignoresSafeArea: override.ignoresSafeArea ?? ignoresSafeArea,
                avoidsKeyboard: override.avoidsKeyboard ?? avoidsKeyboard,
                anchor: override.anchor ?? anchor,
                edge: override.edge ?? edge,
                spacing: override.spacing ?? spacing,
                pointer: override.pointer ?? pointer,
                lift: override.lift ?? lift
            )
            merged.keyboardAlignmentSafeArea = override.keyboardAlignmentSafeArea || keyboardAlignmentSafeArea
            return merged
        }
    }

    /// One axis of a modal container's size.
    ///
    /// DSL forms:
    /// - number — `320` → absolute points
    /// - percent string — `"86%"` → fraction of the available axis
    /// - `"fill"` — fill the available axis
    /// - `{ "ratio": 0.62 }` — (height only) a multiple of the *resolved width*
    /// - `{ "points": n }` / `{ "fraction": f }` — explicit keyed forms
    enum ModalDimension: Decodable, Sendable, Equatable {
        /// Absolute points.
        case points(Double)
        /// Fraction `0…1` of the available axis (container/safe area minus margin).
        case fraction(Double)
        /// (Height only) a multiple of the resolved width — an aspect lock.
        case ratio(Double)
        /// Fill the available axis.
        case fill
        /// (Height only) as tall as the presented screen's content (0.7.27).
        case content

        private enum CodingKeys: String, CodingKey { case points, fraction, ratio, fill }

        init(from decoder: any Decoder) throws {
            // Scalar form: number → points; "NN%" → fraction; "fill" → fill.
            if let single = try? decoder.singleValueContainer() {
                if let number = try? single.decode(Double.self) {
                    self = .points(number)
                    return
                }
                if let string = try? single.decode(String.self) {
                    let trimmed = string.trimmingCharacters(in: .whitespaces).lowercased()
                    if trimmed == "fill" {
                        self = .fill
                        return
                    }
                    if trimmed == "content" {
                        self = .content
                        return
                    }
                    if trimmed.hasSuffix("%"), let pct = Double(trimmed.dropLast()) {
                        self = .fraction(pct / 100)
                        return
                    }
                    if let number = Double(trimmed) {
                        self = .points(number)
                        return
                    }
                }
            }
            // Keyed form: { ratio | points | fraction }.
            let c = try decoder.container(keyedBy: CodingKeys.self)
            if let r = try c.decodeIfPresent(Double.self, forKey: .ratio) {
                self = .ratio(r)
            } else if let p = try c.decodeIfPresent(Double.self, forKey: .points) {
                self = .points(p)
            } else if let f = try c.decodeIfPresent(Double.self, forKey: .fraction) {
                self = .fraction(f)
            } else {
                throw DecodingError.dataCorrupted(.init(
                    codingPath: decoder.codingPath,
                    debugDescription: "Invalid modal dimension"
                ))
            }
        }
    }

    /// `presentation.anchor`: what an anchored popup points at, a component on
    /// the screen (by id) or a tab of the tab bar.
    struct ModalAnchor: Decodable, Sendable, Equatable {
        var component: String?
        var tab: String?
    }

    /// Which side of its anchor an anchored popup sits on.
    enum AnchorEdge: String, SafeEnumCodable, Sendable {
        case top
        case bottom
        static var unknownCase: Self { .top }
    }

    /// `presentation.pointer`: a triangle from the card to the anchor, `radius`
    /// rounding its tip. Defaults 16 × 8, radius 2.
    struct ModalPointer: Decodable, Sendable, Equatable {
        var width: Double = 16
        var height: Double = 8
        var radius: Double = 2

        private enum CodingKeys: String, CodingKey { case width, height, radius }

        init(width: Double = 16, height: Double = 8, radius: Double = 2) {
            self.width = width
            self.height = height
            self.radius = radius
        }

        init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            width = max(0, (try? c.decodeIfPresent(Double.self, forKey: .width)) ?? nil ?? 16)
            height = max(0, (try? c.decodeIfPresent(Double.self, forKey: .height)) ?? nil ?? 8)
            radius = max(0, (try? c.decodeIfPresent(Double.self, forKey: .radius)) ?? nil ?? 2)
        }
    }

    /// Where the sized container anchors in the available area. The named edge is
    /// the primary axis; the cross axis is centered. `center` centers both.
    enum ModalAlign: String, SafeEnumCodable, Sendable {
        case center
        case top
        case bottom
        case leading
        case trailing
        static var unknownCase: Self { .center }
    }

    /// Margins inset from the available area. Decodes from a single number
    /// (uniform) or a per-edge object.
    struct ModalInsets: Decodable, Sendable, Equatable {
        var top: CGFloat
        var bottom: CGFloat
        var leading: CGFloat
        var trailing: CGFloat

        static let zero = ModalInsets(top: 0, bottom: 0, leading: 0, trailing: 0)

        init(top: CGFloat, bottom: CGFloat, leading: CGFloat, trailing: CGFloat) {
            self.top = top
            self.bottom = bottom
            self.leading = leading
            self.trailing = trailing
        }

        init(uniform value: CGFloat) {
            self.init(top: value, bottom: value, leading: value, trailing: value)
        }

        private enum CodingKeys: String, CodingKey { case top, bottom, leading, trailing }

        init(from decoder: any Decoder) throws {
            if let single = try? decoder.singleValueContainer(), let v = try? single.decode(CGFloat.self) {
                self.top = v; self.bottom = v; self.leading = v; self.trailing = v
                return
            }
            let c = try decoder.container(keyedBy: CodingKeys.self)
            self.top = (try c.decodeIfPresent(CGFloat.self, forKey: .top)) ?? 0
            self.bottom = (try c.decodeIfPresent(CGFloat.self, forKey: .bottom)) ?? 0
            self.leading = (try c.decodeIfPresent(CGFloat.self, forKey: .leading)) ?? 0
            self.trailing = (try c.decodeIfPresent(CGFloat.self, forKey: .trailing)) ?? 0
        }
    }
}
