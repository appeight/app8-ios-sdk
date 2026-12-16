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
        guard let id = resolve(target: target, from: componentPath) else {
            logger?.warning("focus: no field '\(target)' on the screen (or more than one)")
            return
        }
        focus(id: id)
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
