import UIKit
import UIKit.UIGestureRecognizerSubclass

/// Lets a sideways scroller (a horizontal section's embedded scroller, a
/// horizontal pager) take a drag only when the drag starts sideways.
///
/// UIKit hands a drag to the innermost scroll view that can move at all. A
/// horizontal list whose content is a fraction of a point taller than its
/// frame, one that bounces vertically or one that pages took vertical drags
/// that started on it, and the list around it did not scroll. The gate sits
/// on the scroller and decides on the first movement: vertical, it succeeds
/// and the scroller's pan (which waits for it to fail) fails, so the drag
/// goes to the enclosing scroll view; sideways, it fails at once and the
/// scroller pans as before. It never cancels touches and recognizes beside
/// every other gesture.
@MainActor
final class SidewaysPanGate: UIGestureRecognizer, UIGestureRecognizerDelegate {

    /// Movement before the direction is read (UIKit's pan starts at about 10).
    static let decisionDistance: CGFloat = 3

    /// Whether a movement is a vertical one: more up or down than sideways.
    nonisolated static func isVertical(dx: CGFloat, dy: CGFloat) -> Bool { abs(dy) > abs(dx) }

    private var start: CGPoint?

    init() {
        super.init(target: nil, action: nil)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
        delegate = self
    }

    /// Installs the gate on `scroller` once; its pan waits for the gate.
    static func install(on scroller: UIScrollView) {
        guard !(scroller.gestureRecognizers ?? []).contains(where: { $0 is SidewaysPanGate }) else { return }
        let gate = SidewaysPanGate()
        scroller.addGestureRecognizer(gate)
        scroller.panGestureRecognizer.require(toFail: gate)
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        guard touches.count == 1, (event.allTouches?.count ?? 1) == 1, let touch = touches.first else {
            state = .failed
            return
        }
        start = touch.location(in: view?.window)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        guard state == .possible, let start, let point = touches.first?.location(in: view?.window) else { return }
        let dx = point.x - start.x, dy = point.y - start.y
        guard hypot(dx, dy) >= Self.decisionDistance else { return }
        state = Self.isVertical(dx: dx, dy: dy) ? .began : .failed
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        state = state == .possible ? .failed : (state == .began || state == .changed ? .ended : state)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        state = state == .began || state == .changed ? .cancelled : .failed
    }

    override func reset() {
        super.reset()
        start = nil
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        true
    }
}
