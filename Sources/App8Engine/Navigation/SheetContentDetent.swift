import UIKit

/// A native sheet's `"content"` detent (transitions.md, Sheet as tall as its
/// content): the sheet is as tall as the presented screen's content, measured
/// as a self-sizing list row (its constraints to the bottom decide; a scroll
/// view counts with its content's height), up to the largest detent. It
/// follows the content while open: each layout of the screen measures again
/// and the sheet moves as it does between detents. The measure is the one a
/// popup with `height: "content"` uses.
@MainActor
final class SheetContentDetent {

    static let identifier = UISheetPresentationController.Detent.Identifier("app8.content")

    /// The content's height, nil until measured.
    private(set) var height: CGFloat?
    private weak var modal: ModalViewController?
    private var scheduled = false
    private var scrollHeights: [(UIScrollView, NSLayoutConstraint, NSKeyValueObservation)] = []

    /// The keyboard is up: UIKit puts it under the sheet's bottom safe area,
    /// so the sheet would grow by the keyboard and the home indicator's inset.
    private var keyboardUp = false
    nonisolated(unsafe) private var keyboardObserver: NSObjectProtocol?

    init(modal: ModalViewController) {
        self.modal = modal
        keyboardObserver = NotificationCenter.default.addObserver(
            forName: UIResponder.keyboardWillChangeFrameNotification, object: nil, queue: .main
        ) { [weak self] note in
            let frame = (note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue)?.cgRectValue
            MainActor.assumeIsolated { self?.keyboardChanged(frame: frame) }
        }
    }

    deinit {
        if let keyboardObserver { NotificationCenter.default.removeObserver(keyboardObserver) }
    }

    private func keyboardChanged(frame: CGRect?) {
        guard let modal, let window = modal.view.window, let frame else { return }
        let up = frame.minY < window.bounds.maxY - 1 && frame.height > 0
        guard up != keyboardUp else { return }
        keyboardUp = up
        // Within the keyboard's animation: the sheet moves with it.
        modal.sheetPresentationController?.invalidateDetents()
    }

    /// The UIKit detent: the measured height, else the largest one.
    func detent() -> UISheetPresentationController.Detent {
        .custom(identifier: Self.identifier) { [weak self] context in
            MainActor.assumeIsolated {
                guard let self, let height = self.height else { return context.maximumDetentValue }
                // With the keyboard up the home indicator's inset is under the
                // keyboard: without this the content got that much taller.
                let under = self.keyboardUp ? (self.modal?.view.window?.safeAreaInsets.bottom ?? 0) : 0
                return min(max(height - under, 1), context.maximumDetentValue)
            }
        }
    }

    /// Measures before the sheet is shown, so it opens at the content's height.
    func measureNow(width: CGFloat) {
        _ = measure(width: width)
    }

    /// The screen laid out again: measure on the next main-queue turn, once per turn.
    func contentMayHaveChanged() {
        guard !scheduled else { return }
        scheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.scheduled = false
            guard let modal = self.modal, let sheet = modal.sheetPresentationController,
                  modal.view.window != nil else { return }
            guard self.measure(width: modal.view.bounds.width) else { return }
            if modal.transitionCoordinator == nil, !modal.isBeingPresented {
                sheet.animateChanges { sheet.invalidateDetents() }
            } else {
                sheet.invalidateDetents()
            }
        }
    }

    /// True when the height changed.
    @discardableResult
    private func measure(width: CGFloat) -> Bool {
        guard width > 0, let root = modal?.topScreenViewController?.view else { return false }
        // The keyboard is up (the view's bottom safe area is more than the
        // window's): the sheet keeps its height; UIKit raises it above the keyboard.
        if height != nil, let window = root.window, root.safeAreaInsets.bottom > window.safeAreaInsets.bottom + 1 {
            return false
        }
        if abs(root.bounds.width - width) > 0.5 || root.bounds.height == 0 {
            root.bounds.size = CGSize(width: width, height: max(root.bounds.height, 1))
        }
        root.layoutIfNeeded()
        followScrollContentHeights(in: root)
        // Views pinned only to the bottom count: below the others, inside the top.
        let stacking = Self.bottomPinnedStacking(in: root)
        NSLayoutConstraint.activate(stacking)
        let fitted = root.systemLayoutSizeFitting(
            CGSize(width: width, height: UIView.layoutFittingCompressedSize.height),
            withHorizontalFittingPriority: .required,
            verticalFittingPriority: .fittingSizeLevel
        ).height
        NSLayoutConstraint.deactivate(stacking)
        // The sheet adds the bottom safe area below its detent height.
        let bottomInset = root.window == nil ? 0 : root.safeAreaInsets.bottom
        let scale = max(root.traitCollection.displayScale, 1)
        let value = ((fitted - bottomInset) * scale - 0.01).rounded(.up) / scale
        guard value > 0 else { return false }
        if let old = height, abs(old - value) < 0.5 { return false }
        height = value
        return true
    }

    /// For measuring only: a view pinned to its container's bottom and to
    /// nothing above it would hang above the top in the compressed fit and
    /// add nothing. It keeps inside the container's top and below the
    /// container's other children, so the sheet makes room for it.
    static func bottomPinnedStacking(in root: UIView) -> [NSLayoutConstraint] {
        var out: [NSLayoutConstraint] = []
        func pins(_ v: UIView, to container: UIView, _ attribute: NSLayoutConstraint.Attribute) -> Bool {
            let guide = container.safeAreaLayoutGuide
            return (container.constraints + v.constraints).contains { c in
                guard c.isActive else { return false }
                let other: AnyObject? = c.firstItem === v ? c.secondItem : c.secondItem === v ? c.firstItem : nil
                let own = c.firstItem === v ? c.firstAttribute : c.secondAttribute
                return own == attribute && (other === container || other === guide)
            }
        }
        func hasTop(_ v: UIView, in container: UIView) -> Bool {
            (container.constraints + v.constraints).contains { c in
                c.isActive && ((c.firstItem === v && [.top, .centerY, .firstBaseline].contains(c.firstAttribute))
                    || (c.secondItem === v && [.top, .centerY, .firstBaseline].contains(c.secondAttribute) && c.firstItem !== v))
            }
        }
        func visit(_ container: UIView, depth: Int) {
            guard depth < 6, !(container is UIScrollView) else { return }
            let children = container.subviews.filter { !$0.isHidden && !$0.translatesAutoresizingMaskIntoConstraints }
            let bottomOnly = children.filter { pins($0, to: container, .bottom) && !hasTop($0, in: container) }
            for b in bottomOnly {
                let top = b.topAnchor.constraint(greaterThanOrEqualTo: container.topAnchor)
                top.priority = UILayoutPriority(999)
                out.append(top)
                for t in children where !bottomOnly.contains(where: { $0 === t }) && hasTop(t, in: container) && !pins(t, to: container, .bottom) {
                    let below = b.topAnchor.constraint(greaterThanOrEqualTo: t.bottomAnchor)
                    below.priority = UILayoutPriority(999)
                    out.append(below)
                }
            }
            for child in children { visit(child, depth: depth + 1) }
        }
        visit(root, depth: 0)
        return out
    }

    /// The outermost scroll views get a soft height that follows their content.
    private func followScrollContentHeights(in root: UIView) {
        var found: [UIScrollView] = []
        func visit(_ view: UIView) {
            for sub in view.subviews {
                if let scroll = sub as? UIScrollView, !(sub is UITextView) { found.append(scroll) } else { visit(sub) }
            }
        }
        visit(root)
        for scroll in found where !scrollHeights.contains(where: { $0.0 === scroll }) {
            let constraint = scroll.heightAnchor.constraint(equalToConstant: Self.contentLength(of: scroll))
            constraint.priority = UILayoutPriority(500)
            constraint.identifier = "app8.sheetContentHeight"
            constraint.isActive = true
            let observation = scroll.observe(\.contentSize, options: [.new]) { [weak self] scroll, _ in
                MainActor.assumeIsolated {
                    guard let self, let entry = self.scrollHeights.first(where: { $0.0 === scroll }) else { return }
                    let length = Self.contentLength(of: scroll)
                    guard abs(entry.1.constant - length) > 0.5 else { return }
                    entry.1.constant = length
                    self.contentMayHaveChanged()
                }
            }
            scrollHeights.append((scroll, constraint, observation))
        }
    }

    private static func contentLength(of scroll: UIScrollView) -> CGFloat {
        scroll.contentSize.height + scroll.contentInset.top + scroll.contentInset.bottom
    }
}
