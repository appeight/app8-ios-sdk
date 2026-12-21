import UIKit

/// The safe area of a full-screen page in a vertical list (`itemHeight: "fill"`,
/// collections.md, "Vertical Paging").
///
/// UIKit measures a cell's safe area against the screen while it moves: as a
/// page scrolls away its bottom rises off the tab bar, the inset shrinks to
/// zero and everything pinned to it slides down inside the page. A page's
/// content belongs to the page, so its safe area is the one it has at rest,
/// the same for every page and all the way through a swipe.
@MainActor
final class PageSafeArea {

    let guide = UILayoutGuide()
    private let top, left, bottom, right: NSLayoutConstraint

    init(in page: UIView) {
        guide.identifier = "app8.pageSafeArea"
        page.addLayoutGuide(guide)
        top = guide.topAnchor.constraint(equalTo: page.topAnchor)
        left = guide.leftAnchor.constraint(equalTo: page.leftAnchor)
        bottom = page.bottomAnchor.constraint(equalTo: guide.bottomAnchor)
        right = page.rightAnchor.constraint(equalTo: guide.rightAnchor)
        // A page not laid out yet is smaller than its insets.
        for c in [top, left, bottom, right] { c.priority = .init(999) }
        NSLayoutConstraint.activate([top, left, bottom, right])
    }

    var insets: UIEdgeInsets = .zero {
        didSet {
            top.constant = insets.top
            left.constant = insets.left
            bottom.constant = insets.bottom
            right.constant = insets.right
        }
    }

    /// The safe area of `view` when it is in such a page, else nil. The page's
    /// root has the page's own; a view inside it, the part of itself within that.
    static func guide(for view: UIView) -> UILayoutGuide? {
        guard let cell = page(around: view) else { return nil }
        let page = cell.pageSafeArea.guide
        if view === cell.contentView || view.superview === cell.contentView { return page }
        let id = "app8.pageSafeArea.part"
        if let made = view.layoutGuides.first(where: { $0.identifier == id }) { return made }
        let part = UILayoutGuide()
        part.identifier = id
        view.addLayoutGuide(part)
        let edges = [part.topAnchor.constraint(equalTo: view.topAnchor), part.leftAnchor.constraint(equalTo: view.leftAnchor),
                     part.bottomAnchor.constraint(equalTo: view.bottomAnchor), part.rightAnchor.constraint(equalTo: view.rightAnchor)]
        // Below the page's own: the part gives way to the page's insets, never the reverse.
        for c in edges { c.priority = .init(998) }
        NSLayoutConstraint.activate(edges + [
            part.topAnchor.constraint(greaterThanOrEqualTo: page.topAnchor), part.leftAnchor.constraint(greaterThanOrEqualTo: page.leftAnchor),
            part.bottomAnchor.constraint(lessThanOrEqualTo: page.bottomAnchor), part.rightAnchor.constraint(lessThanOrEqualTo: page.rightAnchor)])
        return part
    }

    /// The full-screen page around `view`; a scroll view in between has its own content.
    private static func page(around view: UIView) -> CCollectionCell? {
        var next: UIView? = view
        while let current = next {
            if let cell = current as? CCollectionCell { return cell.pageInsets == nil ? nil : cell }
            if current is UIScrollView { return nil }
            next = current.superview
        }
        return nil
    }
}
