import UIKit
import Combine

/// Protocol for views that can receive focus (text inputs).
@MainActor
protocol Focusable: UIView {
    var focusableId: String? { get }
    func requestFocus()
    func resignFocus()
}

/// Service for managing focus across text input components.
@MainActor
final class FocusManager {

    /// Optional logger injected by the owning context. Nil during tests that
    /// construct FocusManager directly without an App8Context.
    weak var logger: A8Log?

    private var focusables: [String: Weak<UIView>] = [:]

    /// Order of focusable component IDs, for tab navigation.
    private var focusOrder: [String] = []

    private(set) var currentFocusId: String?

    /// The focused field's view.
    var focusedView: UIView? { currentFocusId.flatMap { focusables[$0]?.value } }

    /// The id a field's view is registered under.
    func registeredFocusId(of view: UIView) -> String? {
        focusables.first { $0.value.value === view }?.key
    }

    /// The views of the registered focusable fields, other than the focused one.
    var otherFocusableViews: [UIView] {
        focusables.compactMap { id, box in id == currentFocusId ? nil : box.value }
    }

    private let focusChangeSubject = PassthroughSubject<String?, Never>()
    var focusChange: AnyPublisher<String?, Never> {
        focusChangeSubject.eraseToAnyPublisher()
    }

    init() {}

    // MARK: - Registration

    func register(id: String, view: UIView) {
        focusables[id] = Weak(view)
        if !focusOrder.contains(id) {
            focusOrder.append(id)
        }
        // A `focus` asked for before this field existed (a screen's `appear`).
        if pending != nil { DispatchQueue.main.async { [weak self] in self?.retryPending() } }
    }

    /// Forgets `id` only while `view` is the one registered under it: a cell
    /// whose content is built again registers its new field under the same id
    /// before the old one leaves, and the old one must not take it away.
    func unregister(id: String, view: UIView) {
        guard focusables[id]?.value == nil || focusables[id]?.value === view else { return }
        unregister(id: id)
    }

    func unregister(id: String) {
        focusables.removeValue(forKey: id)
        focusOrder.removeAll { $0 == id }
        if currentFocusId == id {
            currentFocusId = nil
        }
    }

    func clearAll() {
        focusables.removeAll()
        focusOrder.removeAll()
        currentFocusId = nil
    }

    // MARK: - Focus Actions

    func focus(id: String) {
        guard let weakRef = focusables[id], let view = weakRef.value else {
            logger?.warning("View not found for id: \(id)")
            return
        }

        if let focusable = view as? Focusable {
            focusable.requestFocus()
        } else {
            view.becomeFirstResponder()
        }

        currentFocusId = id
        focusChangeSubject.send(id)
    }

    /// `focus` action target (actions.md, Focus): a component id that is
    /// unique on the screen, or a path (`card.email`). Tried in order: the
    /// path as written, the id under the acting component (the old reading),
    /// then the one registered field on the acting component's screen whose
    /// id is `target`. Before, an id was looked up only under the acting
    /// component, so a button outside the field's container focused nothing.
    func focus(target: String, from componentPath: String) {
        // Asked for while the screen is still being presented (a popup's
        // `appear`, an early timer): the field may not exist yet, may not be
        // in a window, or UIKit may refuse it until the presentation ends.
        // It is tried again each frame for up to 1.5 s, and once more when
        // the presentation ends, so the keyboard comes up as early as UIKit allows.
        pending = (target, componentPath, CACurrentMediaTime() + 1.5)
        retryPending(first: true)
    }

    private var pending: (target: String, from: String, until: CFTimeInterval)?
    private var retryScheduled = false

    private func retryPending(first: Bool = false) {
        guard let request = pending else { return }
        if let id = resolve(target: request.target, from: request.from),
           let view = focusables[id]?.value, first || view.window != nil {
            focus(id: id)
            if Self.holdsFirstResponder(view) {
                pending = nil
                refocusAfterPresentation(of: view, id: id)
                return
            }
        }
        guard CACurrentMediaTime() < request.until else {
            pending = nil
            logger?.warning("focus: no field '\(request.target)' on the screen (or more than one), or it could not take the focus")
            return
        }
        guard !retryScheduled else { return }
        retryScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0 / 60) { [weak self] in
            self?.retryScheduled = false
            self?.retryPending()
        }
    }

    /// A field focused while its screen is presented: UIKit may take the
    /// focus away as the transition ends; give it back then.
    private func refocusAfterPresentation(of view: UIView, id: String) {
        var responder: UIResponder? = view
        while let r = responder, !(r is UIViewController) { responder = r.next }
        guard let vc = responder as? UIViewController, let coordinator = vc.transitionCoordinator ?? vc.parent?.transitionCoordinator else { return }
        coordinator.animate(alongsideTransition: nil) { [weak self, weak view] context in
            MainActor.assumeIsolated {
                guard let self, let view, !context.isCancelled, !Self.holdsFirstResponder(view), self.currentFocusId == id else { return }
                self.focus(id: id)
            }
        }
    }

    private static func holdsFirstResponder(_ view: UIView) -> Bool {
        if view.isFirstResponder { return true }
        return view.subviews.contains { holdsFirstResponder($0) }
    }

    func resolve(target: String, from componentPath: String) -> String? {
        let live = focusables.filter { $0.value.value != nil }
        if live[target] != nil { return target }
        let under = "\(componentPath).\(target)"
        if live[under] != nil { return under }
        let root = componentPath.split(separator: ".").first.map(String.init) ?? componentPath
        let suffix = "." + target
        let matches = live.keys.filter { key in
            (key == root + suffix || key.hasPrefix(root + ".")) && key.hasSuffix(suffix)
        }
        return matches.count == 1 ? matches[0] : nil
    }

    func focusNext() {
        guard let currentId = currentFocusId,
              let currentIndex = focusOrder.firstIndex(of: currentId) else {
            if let firstId = focusOrder.first {
                focus(id: firstId)
            }
            return
        }

        let nextIndex = currentIndex + 1
        if nextIndex < focusOrder.count {
            focus(id: focusOrder[nextIndex])
        } else {
            dismissKeyboard()
        }
    }

    func focusPrevious() {
        guard let currentId = currentFocusId,
              let currentIndex = focusOrder.firstIndex(of: currentId) else {
            if let lastId = focusOrder.last {
                focus(id: lastId)
            }
            return
        }

        let previousIndex = currentIndex - 1
        if previousIndex >= 0 {
            focus(id: focusOrder[previousIndex])
        }
    }

    func dismissKeyboard() {
        pending = nil
        if let windowScene = UIApplication.shared.connectedScenes.first as? UIWindowScene,
           let window = windowScene.windows.first(where: { $0.isKeyWindow }) {
            window.endEditing(true)
        }

        currentFocusId = nil
        focusChangeSubject.send(nil)
    }

    /// Called by views when they become/resign first responder.
    func didFocus(id: String?) {
        currentFocusId = id
        focusChangeSubject.send(id)
    }

    /// Remove dead weak references.
    func cleanUp() {
        focusables = focusables.filter { $0.value.value != nil }
        focusOrder = focusOrder.filter { focusables[$0]?.value != nil }
    }

    /// Reset manager state (for testing only).
    func reset() {
        focusables.removeAll()
        focusOrder.removeAll()
        currentFocusId = nil
    }

    /// Current focus order (for testing).
    var registeredIds: [String] {
        focusOrder
    }
}

private final class Weak<T: AnyObject> {
    weak var value: T?
    init(_ value: T) {
        self.value = value
    }
}
