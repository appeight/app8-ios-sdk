//
//  MenuPresence.swift
//  App8Engine
//
//  A system menu (a picker's pop-up menu, a context menu) leaves the focus
//  where it is (text-field.md, "Focus"): the field that has the focus keeps
//  it and the keyboard while the menu opens, is open and closes. UIKit hands
//  the first responder to an opening menu (for keyboard navigation), and the
//  screen's tap-to-dismiss would end editing on the tap that opens it.
//

import UIKit

@MainActor
enum MenuPresence {

    /// Menus opening or open (a menu that was asked for but never shows
    /// counts for a second at most).
    private static var tokens: Set<Int> = []
    private static var nextToken = 0

    /// True while a menu is opening or open.
    static var isOpen: Bool { !tokens.isEmpty }

    /// A menu is about to open; returns the token for `shown` / `ended`.
    @discardableResult
    static func opening() -> Int {
        nextToken += 1
        let token = nextToken
        tokens.insert(token)
        // A configuration UIKit asked for but did not show (the touch moved
        // away) gets no end call: let it go after a second.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            if !shownTokens.contains(token) { tokens.remove(token) }
        }
        return token
    }

    private static var shownTokens: Set<Int> = []

    static func shown(_ token: Int?) {
        guard let token, tokens.contains(token) else { return }
        shownTokens.insert(token)
    }

    static func ended(_ token: Int?) {
        guard let token else { return }
        tokens.remove(token)
        shownTokens.remove(token)
    }

    /// Whether the touch lands on a control whose primary action opens a menu.
    static func touchOpensMenu(_ touch: UITouch) -> Bool {
        var view = touch.view
        while let current = view {
            if let control = current as? UIControl, control.showsMenuAsPrimaryAction,
               (control as? UIButton)?.menu != nil || control.contextMenuInteraction != nil { return true }
            view = current.superview
        }
        return false
    }
}

/// The delegate of a screen's tap-to-dismiss: a tap that opens a menu, or
/// any tap while a menu is open, leaves the keyboard up.
@MainActor
final class KeyboardTapFilter: NSObject, UIGestureRecognizerDelegate {
    static let shared = KeyboardTapFilter()

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        !MenuPresence.isOpen && !MenuPresence.touchOpensMenu(touch)
    }

    // No `shouldRecognizeSimultaneouslyWith`: the tap keeps UIKit's default
    // (as in 0.7.26). Recognizing together with every gesture let the tap
    // end editing under a field's own long press, so its edit menu (Paste)
    // never showed.
}

/// A button whose menu (its primary action) leaves the focus where it is.
final class MenuButton: UIButton {
    private var menuToken: Int?

    override func contextMenuInteraction(_ interaction: UIContextMenuInteraction,
                                         configurationForMenuAtLocation location: CGPoint) -> UIContextMenuConfiguration? {
        let configuration = super.contextMenuInteraction(interaction, configurationForMenuAtLocation: location)
        if configuration != nil { menuToken = MenuPresence.opening() }
        return configuration
    }

    override func contextMenuInteraction(_ interaction: UIContextMenuInteraction,
                                         willDisplayMenuFor configuration: UIContextMenuConfiguration,
                                         animator: UIContextMenuInteractionAnimating?) {
        super.contextMenuInteraction(interaction, willDisplayMenuFor: configuration, animator: animator)
        MenuPresence.shown(menuToken)
    }

    override func contextMenuInteraction(_ interaction: UIContextMenuInteraction,
                                         willEndFor configuration: UIContextMenuConfiguration,
                                         animator: UIContextMenuInteractionAnimating?) {
        super.contextMenuInteraction(interaction, willEndFor: configuration, animator: animator)
        let token = menuToken
        menuToken = nil
        if let animator {
            animator.addCompletion { MenuPresence.ended(token) }
        } else {
            MenuPresence.ended(token)
        }
    }
}
