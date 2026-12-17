// An anchored popup (transitions.md, "Anchored popup", since 0.7.27): a sized
// modal card placed beside a component or a tab, with an optional pointer to
// the anchor's middle drawn in the card's own fill and shadow.

import UIKit

/// The geometry of an anchored popup, in the container's coordinates.
struct AnchoredPopupLayout: Equatable {
    /// The card itself.
    var card: CGRect
    /// The presented view: the card and the pointer's zone on the anchor's side.
    var frame: CGRect
    /// The pointer's middle along the card's edge, in the presented view's coordinates.
    var pointerX: CGFloat
    var edge: DSL.Model.ScreenTransition.AnchorEdge
    var pointer: DSL.Model.ScreenTransition.ModalPointer?

    /// The card beside `anchor`: centred on it, kept `margin` from the screen
    /// edges (and in the safe area), `spacing` from it on the `edge` side.
    static func make(
        anchor: CGRect,
        cardSize: CGSize,
        bounds: CGRect,
        safeArea: UIEdgeInsets,
        presentation p: DSL.Model.ScreenTransition.ResolvedModalPresentation,
        cornerRadius: CGFloat
    ) -> AnchoredPopupLayout {
        let ph = CGFloat(p.pointer?.height ?? 0)
        let pw = CGFloat(p.pointer?.width ?? 0)
        let minX = bounds.minX + max(safeArea.left, 0) + p.margin.leading
        let maxX = bounds.maxX - max(safeArea.right, 0) - p.margin.trailing
        let minY = bounds.minY + safeArea.top + p.margin.top
        let maxY = bounds.maxY - safeArea.bottom - p.margin.bottom
        let w = min(cardSize.width, max(0, maxX - minX))
        var x = anchor.midX - w / 2
        x = min(max(x, minX), maxX - w)
        var y: CGFloat
        switch p.edge {
        case .top: y = anchor.minY - p.spacing - ph - cardSize.height
        case .bottom: y = anchor.maxY + p.spacing + ph
        }
        y = min(max(y, minY), max(minY, maxY - cardSize.height))
        let card = CGRect(x: x, y: y, width: w, height: cardSize.height)
        let frame: CGRect
        switch p.edge {
        case .top: frame = CGRect(x: card.minX, y: card.minY, width: card.width, height: card.height + ph)
        case .bottom: frame = CGRect(x: card.minX, y: card.minY - ph, width: card.width, height: card.height + ph)
        }
        // The pointer stays inside the card's straight edge, clear of its corners.
        let inset = min(cornerRadius, card.width / 2) + pw / 2
        let lo = card.minX + inset, hi = card.maxX - inset
        let tipX = lo <= hi ? min(max(anchor.midX, lo), hi) : card.midX
        return AnchoredPopupLayout(card: card, frame: frame, pointerX: tipX - frame.minX, edge: p.edge, pointer: p.pointer)
    }

    /// The card's outline with its pointer, in the presented view's coordinates.
    func path(cornerRadius: CGFloat, curve: CALayerCornerCurve = .continuous) -> UIBezierPath {
        let ph = CGFloat(pointer?.height ?? 0)
        let local = CGRect(x: 0, y: edge == .bottom ? ph : 0, width: card.width, height: card.height)
        let radius = min(cornerRadius, local.width / 2, local.height / 2)
        let path = UIBezierPath(roundedRect: local, cornerRadius: radius)
        guard let pointer, pointer.width > 0, pointer.height > 0 else { return path }
        let pw = CGFloat(pointer.width)
        // The base reaches 1 point into the card, so the shapes join without a seam.
        let baseY = edge == .top ? local.maxY - 1 : local.minY + 1
        let tipY = edge == .top ? local.maxY + ph : local.minY - ph
        let left = CGPoint(x: pointerX - pw / 2, y: baseY)
        let right = CGPoint(x: pointerX + pw / 2, y: baseY)
        let tip = CGPoint(x: pointerX, y: tipY)
        let side = hypot(pw / 2, ph + 1)
        let r = min(CGFloat(pointer.radius), side / 2)
        let t = side > 0 ? r / side : 0
        let nearLeft = CGPoint(x: tip.x + (left.x - tip.x) * t, y: tip.y + (left.y - tip.y) * t)
        let nearRight = CGPoint(x: tip.x + (right.x - tip.x) * t, y: tip.y + (right.y - tip.y) * t)
        let triangle = UIBezierPath()
        // Same winding as the rounded rect (clockwise in UIKit coordinates).
        if edge == .top {
            triangle.move(to: right)
            triangle.addLine(to: nearRight)
            triangle.addQuadCurve(to: nearLeft, controlPoint: tip)
            triangle.addLine(to: left)
        } else {
            triangle.move(to: left)
            triangle.addLine(to: nearLeft)
            triangle.addQuadCurve(to: nearRight, controlPoint: tip)
            triangle.addLine(to: right)
        }
        triangle.close()
        path.append(triangle)
        return path
    }
}

/// A view that forwards a tap from an anchored popup's lifted anchor.
@MainActor
protocol AnchorTapForwarding: UIView {
    /// Runs what a tap on this view runs.
    func forwardTap()
}

/// Finding an anchored popup's anchor and passing a tap on it through.
@MainActor
enum PopupAnchor {
    /// The topmost visible view of component `id` under `root`, and its frame in
    /// window coordinates. Nil when it is hidden or off screen.
    static func componentFrame(_ id: String, in root: UIView) -> CGRect? {
        componentView(id, in: root).map { $0.convert($0.bounds, to: nil) }
    }

    /// The topmost visible view of component `id` under `root`, when on screen.
    static func componentView(_ id: String, in root: UIView) -> UIView? {
        guard let window = root.window ?? (root as? UIWindow) else { return nil }
        var found: UIView?
        func visit(_ view: UIView) {
            guard !view.isHidden, view.alpha > 0.01 else { return }
            if view.accessibilityIdentifier == id { found = view }
            view.subviews.forEach(visit)
        }
        visit(root)
        guard let view = found, view.bounds.width > 0, view.bounds.height > 0 else { return nil }
        guard view.convert(view.bounds, to: nil).intersects(window.bounds) else { return nil }
        return view
    }

    /// A lifted anchor as drawn now: `view` alone, its own shape and content
    /// (what lies behind it is not in it), with its window frame.
    static func liftSnapshot(of view: UIView) -> (view: UIView, frame: CGRect)? {
        guard let snapshot = view.snapshotView(afterScreenUpdates: false) else { return nil }
        return (snapshot, view.convert(view.bounds, to: nil))
    }

    /// Of the views under `root` whose middle lies in `slot` (window
    /// coordinates) and that fit in it, the largest: a bar item's own view.
    static func itemView(in root: UIView, slot: CGRect) -> UIView? {
        var best: (view: UIView, area: CGFloat)?
        func visit(_ view: UIView) {
            guard !view.isHidden, view.alpha > 0.01 else { return }
            let f = view.convert(view.bounds, to: nil)
            if view !== root, slot.contains(CGPoint(x: f.midX, y: f.midY)), f.width <= slot.width + 1, f.width > 0, f.height > 0 {
                let area = f.width * f.height
                if area > (best?.area ?? 0) { best = (view, area) }
                return
            }
            view.subviews.forEach(visit)
        }
        visit(root)
        return best?.view
    }

    /// Runs what a tap at `point` (window coordinates) runs: the first control
    /// or tappable component up from the view there.
    static func forwardTap(at point: CGPoint, in window: UIWindow) {
        var view = window.hitTest(point, with: nil)
        while let current = view {
            if let control = current as? UIControl, control.isEnabled {
                control.sendActions(for: .touchUpInside)
                return
            }
            if let tappable = current as? AnchorTapForwarding,
               current.gestureRecognizers?.contains(where: { $0 is UITapGestureRecognizer && $0.isEnabled }) == true {
                tappable.forwardTap()
                return
            }
            view = current.superview
        }
    }
}
