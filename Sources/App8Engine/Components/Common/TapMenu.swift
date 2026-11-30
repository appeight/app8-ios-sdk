//
//  TapMenu.swift
//  App8Engine
//
//  A menu that opens on a tap, anchored to the component (docs/menu.md), and
//  the `capturePhoto` chooser built as that menu (docs/photos.md, "The
//  chooser").
//
//  - `button`: `UIButton.menu` with `showsMenuAsPrimaryAction`, its items from
//    `UIDeferredMenuElement.uncached` (rebuilt each time it opens).
//  - `view`, `stackView`, `image`, and a button that also has a `contextMenu`:
//    a clear `TapMenuControl` behind the content that takes no touches. The
//    component's own tap presents its menu with the public
//    `UIControl.performPrimaryAction()`. Touches stay with the component, so
//    scrolling, nested controls and the long press are the system's.
//

import ObjectiveC
import UIKit

/// What a tap on a component opens instead of running its `tap` actions.
enum TapMenuKind {
    /// The component's own `content.menu`.
    case menu(DSL.Model.Menu)
    /// The anchored `capturePhoto` chooser: the top-level capture at `index`
    /// of the `tap` actions.
    case photoChooser(index: Int)
}

/// One evaluated menu row.
struct TapMenuEntry {
    let id: String
    let title: String
    let subtitle: String?
    let icon: String?
    let destructive: Bool
    let isEnabled: Bool
    let actions: [DSL.Model.Action]
}

@MainActor
enum TapMenu {

    // MARK: - What a tap opens

    /// The first top-level `capturePhoto` in `actions` whose source is
    /// `cameraOrLibrary` or missing. Any other source has no anchored chooser.
    nonisolated static func anchoredChooserIndex(in actions: [DSL.Model.Action]) -> Int? {
        actions.firstIndex { $0.type == .capturePhoto && ($0.source == nil || $0.source == "cameraOrLibrary") }
    }

    /// What a tap opens now: the component's enabled `menu`, else the
    /// anchored chooser (only where there is a camera), else nil (the tap runs).
    static func kind(for viewModel: ComponentViewModelAbstract, cameraAvailable: Bool = PhotoCapture.cameraAvailable) -> TapMenuKind? {
        if let menu = viewModel.menuProps {
            let enabled = menu.isEnabled.map { viewModel.resolvePropertyToBool($0) ?? true } ?? true
            if enabled { return .menu(menu) }
        }
        if cameraAvailable, let index = anchoredChooserIndex(in: viewModel.tapActionList) {
            return .photoChooser(index: index)
        }
        return nil
    }

    /// True when the component can ever open a tap menu (decides whether the
    /// view gets the menu machinery at all).
    static func mayOpen(_ viewModel: ComponentViewModelAbstract) -> Bool {
        viewModel.menuProps != nil || anchoredChooserIndex(in: viewModel.tapActionList) != nil
    }

    // MARK: - Items, evaluated when the menu opens

    /// The menu's title and visible items, evaluated in the component's scope.
    static func evaluate(_ menu: DSL.Model.Menu, in viewModel: ComponentViewModelAbstract) -> (title: String?, entries: [TapMenuEntry]) {
        var entries: [TapMenuEntry] = []
        for (index, item) in menu.items.enumerated() {
            if let hidden = item.hidden, viewModel.resolvePropertyToBool(hidden) == true { continue }
            let icon = item.icon.map { viewModel.resolvePropertyToString($0) }.flatMap { $0.isEmpty ? nil : $0 }
            let subtitle = item.subtitle.map { viewModel.resolvePropertyToString($0) }.flatMap { $0.isEmpty ? nil : $0 }
            let enabled = item.isEnabled.map { viewModel.resolvePropertyToBool($0) ?? true } ?? true
            entries.append(TapMenuEntry(
                id: item.id ?? String(index),
                title: viewModel.resolvePropertyToString(item.title),
                subtitle: subtitle,
                icon: icon,
                destructive: item.destructive,
                isEnabled: enabled,
                actions: item.actions
            ))
        }
        let title = menu.title.map { viewModel.resolvePropertyToString($0) }.flatMap { $0.isEmpty ? nil : $0 }
        return (title, entries)
    }

    /// "Take Photo" / "Choose from Library" (titles from the capture's
    /// `labels`). Each runs the whole `tap` list with the capture's source set.
    static func chooserEntries(tapActions: [DSL.Model.Action], index: Int, in viewModel: ComponentViewModelAbstract) -> [TapMenuEntry] {
        guard tapActions.indices.contains(index) else { return [] }
        let capture = tapActions[index]
        let label = { (key: String, fallback: String) -> String in
            guard let raw = capture.labels?[key] else { return fallback }
            let text = viewModel.resolvePropertyToString(raw)
            return text.isEmpty ? fallback : text
        }
        let defaults = PhotoCaptureRequest()
        func list(_ source: PhotoCaptureRequest.Source) -> [DSL.Model.Action] {
            var actions = tapActions
            actions[index].source = source.rawValue
            return actions
        }
        return [
            TapMenuEntry(id: "camera", title: label("camera", defaults.cameraLabel), subtitle: nil, icon: "camera",
                         destructive: false, isEnabled: true, actions: list(.camera)),
            TapMenuEntry(id: "library", title: label("library", defaults.libraryLabel), subtitle: nil, icon: "photo.on.rectangle",
                         destructive: false, isEnabled: true, actions: list(.library)),
        ]
    }
}

// MARK: - Session (one per component view)

/// Builds the menu, runs a chosen item's actions after the menu has closed,
/// and the capture's `onCancel` when the anchored chooser closes unchosen.
@MainActor
final class TapMenuSession {

    enum State {
        /// No menu: the component's `tap` actions run.
        case none
        /// A menu whose items are all hidden: the tap runs nothing.
        case empty
        case open(TapMenuKind)
    }

    private weak var host: ContextMenuHost?
    private var viewModel: ComponentViewModelAbstract? { host?.contextMenuViewModel }

    init(host: ContextMenuHost) {
        self.host = host
    }

    /// Whether the device offers a camera (replaced in tests).
    var cameraAvailable: () -> Bool = { PhotoCapture.cameraAvailable }

    /// What a tap does now. Evaluated on every read, nothing is kept from an
    /// earlier touch.
    var state: State {
        guard let viewModel, let kind = TapMenu.kind(for: viewModel, cameraAvailable: cameraAvailable()) else { return .none }
        if case .menu(let menu) = kind, TapMenu.evaluate(menu, in: viewModel).entries.isEmpty { return .empty }
        return .open(kind)
    }

    var ownsTap: Bool {
        if case .none = state { return false }
        return true
    }

    /// A tap on a menu with nothing to show: the `tap` analytics only.
    func tapOnEmptyMenu() {
        viewModel?.fireMenuTap(isOwnMenu: true)
    }

    // MARK: One opening of the menu

    /// Its outcome is settled once: a choice or a cancel, never both.
    private final class Presentation {
        var onCancel: [DSL.Model.Action] = []
        var chosen: [DSL.Model.Action]?
        var isClosed = false
        var isSettled = false
    }

    /// Built, not displayed yet.
    private var prepared: Presentation?
    /// On screen, or closed and not settled yet.
    private var current: Presentation?

    /// The time an item's handler has to arrive after the menu reported its
    /// end, before the opening counts as cancelled.
    static let cancelGrace: TimeInterval = 0.35
    /// The close is taken as ended after this, whatever UIKit reports.
    static let closeLimit: TimeInterval = 1.0

    /// The menu's elements, evaluated now. Empty when there is nothing to show.
    func makeElements() -> [UIMenuElement] {
        guard let viewModel, case .open(let kind) = state else { return [] }
        let presentation: Presentation
        if let current, !current.isClosed { presentation = current } else {
            presentation = prepared ?? Presentation()
            prepared = presentation
        }
        let title: String?
        let entries: [TapMenuEntry]
        switch kind {
        case .menu(let menu):
            (title, entries) = TapMenu.evaluate(menu, in: viewModel)
            presentation.onCancel = []
        case .photoChooser(let index):
            title = nil
            entries = TapMenu.chooserEntries(tapActions: viewModel.tapActionList, index: index, in: viewModel)
            presentation.onCancel = viewModel.tapActionList[index].onCancel?.actions ?? []
        }
        let actions: [UIMenuElement] = entries.map { entry in
            let action = UIAction(
                title: entry.title,
                image: entry.icon.flatMap { UIImage(systemName: $0) },
                identifier: UIAction.Identifier("app8.menu.\(entry.id)")
            ) { [weak self] _ in
                self?.choose(entry.actions, in: presentation)
            }
            if let subtitle = entry.subtitle { action.subtitle = subtitle }
            var attributes: UIMenuElement.Attributes = []
            if entry.destructive { attributes.insert(.destructive) }
            if !entry.isEnabled { attributes.insert(.disabled) }
            action.attributes = attributes
            return action
        }
        if let title { return [UIMenu(title: title, options: .displayInline, children: actions)] }
        return actions
    }

    /// A whole menu for a `UIControl` configuration.
    func makeMenu() -> UIMenu? {
        let elements = makeElements()
        guard !elements.isEmpty else { return nil }
        if elements.count == 1, let inline = elements.first as? UIMenu {
            return UIMenu(title: inline.title, children: inline.children)
        }
        return UIMenu(children: elements)
    }

    // MARK: Display and close

    func menuWillDisplay() {
        // Reopened before the last opening settled: settle that one first.
        if let last = current {
            last.isClosed = true
            settle(last)
        }
        current = prepared ?? Presentation()
        prepared = nil
        if let viewModel {
            var own = false
            if case .open(.menu) = state { own = true }
            viewModel.fireMenuTap(isOwnMenu: own)
        }
    }

    /// The menu starts to close. Item actions (or the chooser's `onCancel`)
    /// run when it has gone.
    func menuWillEnd(animator: UIContextMenuInteractionAnimating?) {
        guard let ending = current else { return }
        if let animator {
            animator.addCompletion { [weak self] in self?.didClose(ending) }
        } else {
            DispatchQueue.main.async { [weak self] in self?.didClose(ending) }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.closeLimit) { [weak self] in self?.didClose(ending) }
    }

    private func didClose(_ presentation: Presentation) {
        guard !presentation.isClosed else { return }
        presentation.isClosed = true
        if presentation.chosen != nil { return settle(presentation) }
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.cancelGrace) { [weak self] in self?.settle(presentation) }
    }

    private func choose(_ actions: [DSL.Model.Action], in presentation: Presentation) {
        guard !presentation.isSettled, presentation.chosen == nil else { return }
        presentation.chosen = actions
        if presentation.isClosed { settle(presentation) }
    }

    private func settle(_ presentation: Presentation) {
        guard !presentation.isSettled else { return }
        presentation.isSettled = true
        if current === presentation { current = nil }
        viewModel?.executeContextMenuActions(presentation.chosen ?? presentation.onCancel)
    }
}

// MARK: - Binding

/// Owns a component view's session and, for everything but a plain button,
/// the tap recognizer and the control that presents the menu.
@MainActor
final class TapMenuBinder: NSObject, UIGestureRecognizerDelegate {

    private static var key: UInt8 = 0

    let session: TapMenuSession
    private weak var view: UIView?
    private var control: TapMenuControl?

    private init(session: TapMenuSession, view: UIView) {
        self.session = session
        self.view = view
    }

    /// Installs the tap menu on a button, view, stack view or image whose
    /// component declares a `menu` or a tap that captures a photo.
    static func bind(view: UIView, viewModel: ComponentViewModelAbstract) {
        guard let host = view as? ContextMenuHost, TapMenu.mayOpen(viewModel), binder(of: view) == nil else { return }
        let binder = TapMenuBinder(session: TapMenuSession(host: host), view: view)
        objc_setAssociatedObject(view, &key, binder, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        if let button = view as? CButtonView {
            button.installTapMenu(binder)
        } else {
            let tap = UITapGestureRecognizer(target: binder, action: #selector(handleTap))
            tap.delegate = binder
            view.addGestureRecognizer(tap)
            if view.accessibilityTraits.isDisjoint(with: .button) { view.accessibilityTraits.insert(.button) }
            // A view's explicit `interaction.enabled` stays in charge.
            if viewModel.interactionProps?.enabled == nil { view.isUserInteractionEnabled = true }
        }
    }

    static func binder(of view: UIView) -> TapMenuBinder? {
        objc_getAssociatedObject(view, &key) as? TapMenuBinder
    }

    static func session(of view: UIView) -> TapMenuSession? { binder(of: view)?.session }

    /// True while the component's tap belongs to its menu.
    static func ownsTap(_ view: UIView) -> Bool { session(of: view)?.ownsTap ?? false }

    /// VoiceOver's double tap on the component itself.
    static func activate(_ view: UIView) -> Bool {
        guard !(view is CButtonView), let binder = binder(of: view), binder.session.ownsTap else { return false }
        binder.handleTap()
        return true
    }

    /// Opens the menu (or, with every item hidden, fires the analytics).
    @objc func handleTap() {
        switch session.state {
        case .none: break
        case .empty: session.tapOnEmptyMenu()
        case .open: present()
        }
    }

    private func present() {
        guard let view else { return }
        let control = self.control ?? TapMenuControl(session: session)
        self.control = control
        if control.superview !== view {
            control.frame = view.bounds
            control.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            view.insertSubview(control, at: 0)
        }
        control.performPrimaryAction()
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool { session.ownsTap }

    /// A nested control keeps its touches.
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        var current = touch.view
        while let v = current, v !== view {
            if v is UIControl || v is UITextInput { return false }
            current = v.superview
        }
        return true
    }

    /// Together with the view's own tap recognizer (which then runs nothing),
    /// with nothing else.
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        other.view === gestureRecognizer.view && other is UITapGestureRecognizer
    }
}

// MARK: - Controls

/// The clear control behind a component's content that presents its menu. It
/// takes no touches: `performPrimaryAction()` opens it.
final class TapMenuControl: UIControl {

    private let session: TapMenuSession

    init(session: TapMenuSession) {
        self.session = session
        super.init(frame: .zero)
        backgroundColor = .clear
        isAccessibilityElement = false
        isContextMenuInteractionEnabled = true
        showsMenuAsPrimaryAction = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool { false }

    override func contextMenuInteraction(_ interaction: UIContextMenuInteraction, configurationForMenuAtLocation location: CGPoint) -> UIContextMenuConfiguration? {
        guard let menu = session.makeMenu() else { return nil }
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in menu }
    }

    override func contextMenuInteraction(_ interaction: UIContextMenuInteraction, willDisplayMenuFor configuration: UIContextMenuConfiguration, animator: (any UIContextMenuInteractionAnimating)?) {
        super.contextMenuInteraction(interaction, willDisplayMenuFor: configuration, animator: animator)
        session.menuWillDisplay()
    }

    override func contextMenuInteraction(_ interaction: UIContextMenuInteraction, willEndFor configuration: UIContextMenuConfiguration, animator: (any UIContextMenuInteractionAnimating)?) {
        super.contextMenuInteraction(interaction, willEndFor: configuration, animator: animator)
        session.menuWillEnd(animator: animator)
    }
}

/// The inner button of a `button` component: tells the session when its
/// primary-action menu opens and closes.
final class TapMenuButton: UIButton {

    weak var session: TapMenuSession?

    override func contextMenuInteraction(_ interaction: UIContextMenuInteraction, willDisplayMenuFor configuration: UIContextMenuConfiguration, animator: (any UIContextMenuInteractionAnimating)?) {
        super.contextMenuInteraction(interaction, willDisplayMenuFor: configuration, animator: animator)
        session?.menuWillDisplay()
    }

    override func contextMenuInteraction(_ interaction: UIContextMenuInteraction, willEndFor configuration: UIContextMenuConfiguration, animator: (any UIContextMenuInteractionAnimating)?) {
        super.contextMenuInteraction(interaction, willEndFor: configuration, animator: animator)
        session?.menuWillEnd(animator: animator)
    }
}
