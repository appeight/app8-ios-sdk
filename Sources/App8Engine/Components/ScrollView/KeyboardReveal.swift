//
//  KeyboardReveal.swift
//  App8Engine
//
//  A focused field inside a vertical scroll view comes into view above the
//  keyboard (scroll-view.md, "The keyboard"): the scroll view gets the part
//  of it the keyboard covers as extra bottom room, and scrolls just far
//  enough to show the field and, where there is room, the space down to the
//  next focusable field below it. In a sheet too: the frames are read after
//  the sheet has taken its place for the keyboard.
//

import UIKit
import Combine

/// `keyboardScroll` on a scroll view or a vertical collection: where a
/// focused field comes to rest. `visible` (default): the least movement that
/// shows it (and the space to the next field, or `offset` below it); `top`:
/// its top `offset` (default 0) under the visible area's top; `center`: its
/// middle at the visible area's middle, moved down by `offset`; `none`: no
/// scrolling (the room under the keyboard is still added). Always within the
/// range the content and the keyboard's room give.
struct KeyboardScroll: Decodable, Sendable, Equatable {
    enum Position: String, Decodable, Sendable { case visible, top, center, none }
    let position: Position
    let offset: CGFloat?

    init(position: Position = .visible, offset: CGFloat? = nil) {
        self.position = position
        self.offset = offset
    }

    private enum CodingKeys: String, CodingKey { case position, offset }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        // An unknown position reads as the default.
        position = (try? c.decode(String.self, forKey: .position)).flatMap(Position.init(rawValue:)) ?? .visible
        offset = (try? c.decode(Double.self, forKey: .offset)).map { CGFloat($0) }
    }
}

enum KeyboardReveal {

    /// How much of a scroll view (its frame in window coordinates) the
    /// keyboard (its frame in window coordinates) covers.
    static func overlap(scrollFrame: CGRect, keyboardFrame: CGRect) -> CGFloat {
        guard keyboardFrame.height > 0, keyboardFrame.minY < scrollFrame.maxY,
              keyboardFrame.maxX > scrollFrame.minX, keyboardFrame.minX < scrollFrame.maxX else { return 0 }
        return max(0, scrollFrame.maxY - max(keyboardFrame.minY, scrollFrame.minY))
    }

    /// The vertical content offset that shows `field` (content coordinates)
    /// with `gapBelow` under it when the field and the gap fit, the field
    /// alone otherwise; nil when no move is needed.
    ///
    /// - Parameters:
    ///   - offset: the current `contentOffset.y`.
    ///   - height: the scroll view's height.
    ///   - topInset / bottomInset: `adjustedContentInset` top and bottom
    ///     (the bottom with the keyboard's room in it).
    ///   - contentHeight: `contentSize.height`.
    static func offset(showing field: CGRect, gapBelow: CGFloat, offset: CGFloat, height: CGFloat,
                       topInset: CGFloat, bottomInset: CGFloat, contentHeight: CGFloat,
                       paddingTop: CGFloat = 0, paddingBottom: CGFloat = 0,
                       placement: KeyboardScroll = KeyboardScroll()) -> CGFloat? {
        // The scroller's own content insets are padding around the content,
        // not covered: a field may sit in front of them.
        let visibleTop = offset + topInset - paddingTop
        let visibleBottom = offset + height - (bottomInset - paddingBottom)
        let visibleHeight = visibleBottom - visibleTop
        guard visibleHeight > 0 else { return nil }
        var target = offset
        switch placement.position {
        case .none:
            return nil
        case .top:
            target = field.minY - (topInset - paddingTop) - (placement.offset ?? 0)
        case .center:
            target = field.midY - (topInset - paddingTop) - visibleHeight / 2 - (placement.offset ?? 0)
        case .visible:
            let below = max(0, placement.offset ?? gapBelow)
            let wanted = field.height + below <= visibleHeight ? field.maxY + below : field.maxY
            if wanted > visibleBottom {
                target += wanted - visibleBottom
            }
        }
        // The field's top stays in view (a field taller than the room shows its top).
        if field.minY < target + topInset - paddingTop {
            target = field.minY - (topInset - paddingTop)
        }
        let minOffset = -topInset
        let maxOffset = max(minOffset, contentHeight + bottomInset - height)
        target = min(max(target, minOffset), maxOffset)
        return abs(target - offset) > 0.5 ? target : nil
    }

    /// The space between `field` and the nearest of `others` that starts
    /// below it (all in the same coordinates); nil when there is none.
    static func gapToNext(below field: CGRect, among others: [CGRect]) -> CGFloat? {
        others
            .filter { $0.minY >= field.maxY - 0.5 }
            .map { $0.minY - field.maxY }
            .min()
            .map { max(0, $0) }
    }
}

/// Brings the focused field above the keyboard in one vertical scroller (a
/// scroll view or a vertical collection, collections.md "The keyboard"): on
/// focus and on every keyboard change it sets the scroller's bottom room to
/// the part the keyboard covers (beyond the bottom inset the system already
/// adds) and scrolls by as little as shows the field and the gap to the next
/// field. The frames are read one turn after the keyboard notification, after
/// `system.keyboard.height` has moved the app's layout: a scroller the layout
/// already lifts above the keyboard is not covered and gets no room, so the
/// content never moves twice. When scrollers nest, the innermost one that
/// follows the keyboard takes the field.
@MainActor
final class KeyboardFollower {
    /// Each scroller's follower.
    private static let followers = NSMapTable<UIScrollView, KeyboardFollower>(keyOptions: .weakMemory, valueOptions: .weakMemory)

    private weak var scrollView: UIScrollView?
    private weak var content: UIView?
    private weak var focusManager: FocusManager?
    /// Weak: a scroller can outlive its screen's service and context (popped
    /// while the keyboard goes down); nothing here reaches them through `service`.
    private weak var context: App8Context?
    private let isActive: () -> Bool
    private let room: () -> CGFloat
    private let setRoom: (CGFloat) -> Void
    private let placement: () -> KeyboardScroll
    private var keyboardEndFrame: CGRect
    private var cancellables: [AnyCancellable] = []

    /// - Parameters:
    ///   - content: the view the fields lie in (the scroller itself for a collection).
    ///   - isActive: whether the scroller scrolls vertically now.
    ///   - room / setRoom: the scroller's extra bottom room.
    init(scrollView: UIScrollView, content: UIView, context: App8Context,
         isActive: @escaping () -> Bool, room: @escaping () -> CGFloat, setRoom: @escaping (CGFloat) -> Void,
         placement: @escaping () -> KeyboardScroll = { KeyboardScroll() }) {
        self.scrollView = scrollView
        self.content = content
        self.focusManager = context.focusManager
        self.context = context
        self.isActive = isActive
        self.room = room
        self.setRoom = setRoom
        self.placement = placement
        keyboardEndFrame = context.keyboardService.plainAnimationItem.frame
        Self.followers.setObject(self, forKey: scrollView)
        subscribe()
    }

    /// The scroller left its window (its subscriptions end) or came back (they
    /// start again from the weak references).
    func scrollerMoves(toWindow window: UIWindow?) {
        if window == nil { cancellables.removeAll() } else if cancellables.isEmpty { subscribe() }
    }

    private func subscribe() {
        cancellables.removeAll()
        guard let context, let focusManager else { return }
        keyboardEndFrame = context.keyboardService.plainAnimationItem.frame
        cancellables.append(focusManager.focusChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] focusedId in
                guard focusedId != nil else { return }
                self?.follow(duration: 0.25, curve: .curveEaseInOut)
            })
        // After the app's layout has followed the keyboard (App8Service writes
        // `system.keyboard.height`, its live constants apply a turn later): a
        // scroller the layout lifted is measured where it ends. A sheet has
        // taken its place for the keyboard by then too.
        cancellables.append(context.keyboardSettled
            .sink { [weak self] item in
                self?.keyboardEndFrame = item.frame
                self?.follow(duration: item.duration ?? 0.25, curve: item.curve ?? .curveEaseInOut)
            })
    }

    /// The focused field when this scroller is the innermost following one around it.
    private func focusedField() -> UIView? {
        guard let scrollView, let content, let view = focusManager?.focusedView, view.isDescendant(of: content) else { return nil }
        var current = view.superview
        while let v = current, v !== scrollView {
            if let inner = v as? UIScrollView, Self.followers.object(forKey: inner)?.isActive() == true { return nil }
            current = v.superview
        }
        return view
    }

    func follow(duration: TimeInterval, curve: UIView.AnimationOptions) {
        guard let scrollView, let content, let window = scrollView.window else { return }
        guard isActive() else {
            if room() > 0 { setRoom(0) }
            return
        }
        let keyboardInWindow = keyboardEndFrame.height > 0
            ? window.convert(keyboardEndFrame, from: window.screen.coordinateSpace) : .zero
        let field = focusedField()
        let current = room()
        // The room is kept while the keyboard is up and a field of this
        // scroller has the focus; it goes with the keyboard.
        let covered = field == nil && current == 0 ? 0
            : KeyboardReveal.overlap(scrollFrame: scrollView.convert(scrollView.bounds, to: window), keyboardFrame: keyboardInWindow)
        // The safe area UIKit already adds at the bottom lies under the keyboard too.
        // (The room itself is part of contentInset, so it cancels out here.)
        let systemBottom = max(0, scrollView.adjustedContentInset.bottom - scrollView.contentInset.bottom)
        let newRoom = max(0, covered - systemBottom)
        let target: CGFloat? = field.flatMap { field in
            let frame = field.convert(field.bounds, to: scrollView)
            let others = (focusManager?.otherFocusableViews ?? [])
                .filter { $0.window != nil && !$0.isHidden && $0.isDescendant(of: content) }
                .map { $0.convert($0.bounds, to: scrollView) }
            let gap = KeyboardReveal.gapToNext(below: frame, among: others) ?? 0
            return KeyboardReveal.offset(
                showing: frame, gapBelow: gap, offset: scrollView.contentOffset.y, height: scrollView.bounds.height,
                topInset: scrollView.adjustedContentInset.top,
                bottomInset: scrollView.adjustedContentInset.bottom - current + newRoom,
                contentHeight: scrollView.contentSize.height,
                paddingTop: max(0, scrollView.contentInset.top),
                paddingBottom: max(0, scrollView.contentInset.bottom - current),
                placement: placement())
        }
        guard abs(newRoom - current) > 0.5 || target != nil else { return }
        UIView.animate(withDuration: duration, delay: 0, options: [curve, .beginFromCurrentState, .allowUserInteraction]) {
            self.setRoom(newRoom)
            if let target { scrollView.contentOffset.y = target }
        }
    }
}
