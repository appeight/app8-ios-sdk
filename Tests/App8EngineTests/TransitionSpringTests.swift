import XCTest
import UIKit
@testable import App8Engine

/// animations.md: a transition's `spring` is UIKit's `usingSpringWithDamping:` spring.
/// Pushes a screen with the engine's animator and with `UIView.animate(…usingSpringWithDamping:…)`
/// and compares the spring UIKit runs and when the incoming screen stops moving.
@MainActor
final class TransitionSpringTests: XCTestCase {
    final class ViewAnimateSpring: NSObject, UIViewControllerAnimatedTransitioning {
        let d: Double, z: Double, v: Double
        init(_ d: Double, _ z: Double, _ v: Double) { self.d = d; self.z = z; self.v = v }
        func transitionDuration(using c: UIViewControllerContextTransitioning?) -> TimeInterval { d }
        func animateTransition(using c: UIViewControllerContextTransitioning) {
            let to = c.view(forKey: .to)!, from = c.view(forKey: .from)!
            c.containerView.addSubview(to); to.frame = c.finalFrame(for: c.viewController(forKey: .to)!)
            let w = c.containerView.bounds.width
            to.transform = CGAffineTransform(translationX: w, y: 0)
            UIView.animate(withDuration: d, delay: 0, usingSpringWithDamping: z, initialSpringVelocity: v, options: .curveEaseOut, animations: {
                from.transform = CGAffineTransform(translationX: -w, y: 0); to.transform = .identity
            }, completion: { _ in from.transform = .identity; c.completeTransition(true) })
        }
    }
    final class Delegate: NSObject, UINavigationControllerDelegate {
        let make: () -> UIViewControllerAnimatedTransitioning
        init(_ make: @escaping () -> UIViewControllerAnimatedTransitioning) { self.make = make }
        func navigationController(_ n: UINavigationController, animationControllerFor o: UINavigationController.Operation, from: UIViewController, to: UIViewController) -> UIViewControllerAnimatedTransitioning? { make() }
    }

    private struct Run { var stiffness = 0.0, damping = 0.0, velocity = 0.0, settledMs = 0.0 }

    /// Pushes a red screen and samples its presentation layer until it rests.
    private func film(_ make: @escaping () -> UIViewControllerAnimatedTransitioning) -> Run {
        let w = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        let root = UIViewController(); root.view.backgroundColor = .white
        let nav = UINavigationController(rootViewController: root)
        let del = Delegate(make); nav.delegate = del
        w.rootViewController = nav; w.makeKeyAndVisible()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        let next = UIViewController(); next.view.backgroundColor = .red
        nav.pushViewController(next, animated: true)
        var run = Run(), samples: [(Double, Double)] = []
        let start = CACurrentMediaTime()
        while CACurrentMediaTime() - start < 0.6 {
            RunLoop.main.run(until: Date().addingTimeInterval(0.002))
            if run.stiffness == 0, let s = next.view.layer.animationKeys()?.compactMap({ next.view.layer.animation(forKey: $0) as? CASpringAnimation }).first {
                run.stiffness = Double(s.stiffness); run.damping = Double(s.damping); run.velocity = Double(s.initialVelocity)
            }
            if let p = next.view.layer.presentation() { samples.append((CACurrentMediaTime(), Double(p.transform.m41))) }
        }
        withExtendedLifetime(del) {}
        w.isHidden = true
        if let t0 = samples.first(where: { $0.1 < 389.5 })?.0, let t1 = samples.last(where: { abs($0.1) > 0.33 })?.0 { run.settledMs = 1000 * (t1 - t0) }
        return run
    }

    func testTransitionSpringIsUIKitsSpring() throws {
        let json = #"{ "mode": "push", "from": { "begin": {}, "end": { "translate": { "x": "-100%", "y": 0 } } }, "to": { "begin": { "translate": { "x": "100%", "y": 0 } }, "end": {} }, "animation": { "duration": 0.3, "spring": { "damping": 1.0, "velocity": 0.7 } } }"#
        let resolved = try XCTUnwrap(DSL.Model.ScreenTransition.resolve(try JSONDecoder().decode(DSL.Model.ScreenTransition.self, from: Data(json.utf8))))
        let uikit = film { ViewAnimateSpring(0.3, 1, 0.7) }
        let app8 = film { resolved.makeAnimator(direction: .forward) }
        XCTAssertGreaterThan(uikit.stiffness, 0)
        XCTAssertEqual(app8.stiffness, uikit.stiffness, accuracy: uikit.stiffness * 0.01)
        XCTAssertEqual(app8.damping, uikit.damping, accuracy: uikit.damping * 0.01)
        XCTAssertEqual(app8.velocity, 0.7, accuracy: 0.001)
        XCTAssertEqual(app8.settledMs, uikit.settledMs, accuracy: 17, "within a frame")
    }

    /// transitions.md "Interactive dismiss / pop": a pop that a button starts plays the
    /// authored spring also with `interactive` on; only a finger's release eases in and out.
    func testButtonPopKeepsTheSpringWithInteractiveOn() throws {
        let json = #"{ "mode": "push", "from": { "begin": {}, "end": { "translate": { "x": "-100%", "y": 0 } } }, "to": { "begin": { "translate": { "x": "100%", "y": 0 } }, "end": {} }, "animation": { "duration": 0.3, "spring": { "damping": 1.0, "velocity": 0.7 } }, "interactive": { "enabled": true } }"#
        let resolved = try XCTUnwrap(DSL.Model.ScreenTransition.resolve(try JSONDecoder().decode(DSL.Model.ScreenTransition.self, from: Data(json.utf8))))
        final class PopDelegate: NSObject, UINavigationControllerDelegate {
            let resolved: DSL.Model.ScreenTransition.Resolved
            init(_ r: DSL.Model.ScreenTransition.Resolved) { resolved = r }
            func navigationController(_ n: UINavigationController, animationControllerFor o: UINavigationController.Operation, from: UIViewController, to: UIViewController) -> UIViewControllerAnimatedTransitioning? {
                MainActor.assumeIsolated { resolved.makeAnimator(direction: o == .push ? .forward : .reverse) }
            }
        }
        let w = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        let nav = UINavigationController(rootViewController: UIViewController())
        let del = PopDelegate(resolved); nav.delegate = del
        w.rootViewController = nav; w.makeKeyAndVisible()
        let top = UIViewController()
        nav.pushViewController(top, animated: false)
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        nav.popViewController(animated: true)
        var springs = 0, cubics = 0
        let start = Date()
        while Date().timeIntervalSince(start) < 0.2, springs + cubics == 0 {
            RunLoop.main.run(until: Date().addingTimeInterval(0.002))
            for key in top.view.layer.animationKeys() ?? [] where key != "UIPacingAnimationForAnimatorsKey" {
                let a = top.view.layer.animation(forKey: key)
                if a is CASpringAnimation { springs += 1 } else if a is CABasicAnimation { cubics += 1 }
            }
        }
        withExtendedLifetime(del) {}
        w.isHidden = true
        XCTAssertGreaterThan(springs, 0, "the leaving screen moves on the authored spring")
        XCTAssertEqual(cubics, 0)
    }
}
