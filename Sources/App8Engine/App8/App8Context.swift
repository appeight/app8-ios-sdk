import Foundation
import UIKit
import Combine

/// Per-instance container for engine services. Owned by the `App8.Instance` impl and
/// threaded through internal types via init parameters.
@MainActor
final class App8Context {
    let logger: A8Log
    let appearance: App8Appearance
    let layoutMode: App8LayoutMode
    let focusManager: FocusManager
    let keyboardService: KeyboardHeightServiceProtocol
    /// A keyboard change once the app's layout has followed it: App8Service
    /// has written `system.keyboard.height` and the live constants that read
    /// it are applied (scroll-view.md, "A layout that moves with the keyboard").
    let keyboardSettled = PassthroughSubject<KeyboardHeightAnimationModel, Never>()
    let translationStore: TranslationStore

    /// In-process bus for host-facing action events (`.emit` actions).
    let eventBus: App8EventBus

    /// In-process bus for analytics events (author-declared + auto-fired).
    let analyticsBus: App8AnalyticsBus

    /// Per-instance analytics configuration. Mutating this affects
    /// subsequently-fired auto events; in-flight events are unaffected.
    var analyticsConfig: App8AnalyticsConfig = App8AnalyticsConfig()

    /// Names that have already triggered a once-per-instance warning at the
    /// analytics emit site. Covers both author-event-name collisions (an
    /// author binding whose name matches a reserved auto-event) and
    /// author-property-key collisions (a binding whose `properties` writes a
    /// key in `App8AnalyticsEvent.canonicalKeys`). Read/written from
    /// `CBaseViewModel`'s `fireTriggerAnalytics` / `fireRowTapAnalytics` —
    /// the bus stays a dumb pipe and never touches this set.
    var warnedNames: Set<String> = []

    /// App-wide default screen transition (resolved inline form). Lowest-priority
    /// fallback applied by the navigation containers. Set during app load.
    var appDefaultTransition: DSL.Model.ScreenTransition.Inline?

    /// The app's `background` style with its pointers resolved, when it draws
    /// anything. Set when the app starts. Containers between it and the screens
    /// stay clear while it is set, so a screen without its own background shows it.
    var appBackground: DSL.Model.Style.View?

    /// Resolves animation pointers when expanding a transition to its concrete
    /// form at navigation time. Set during app load from the animation registry.
    var animationResolver: ((String) -> DSL.Model.Animation.Inline?)?

    /// `app.id` of the loaded app. Handed to native components
    /// (`App8NativeContext.appId`). Set during app load.
    var appId: String?

    /// The app's persistence id (`app.id`, `bundleId`, the host bundle id):
    /// where persisted variables and stored photos live. Set during app load.
    var persistenceId: String = "default"

    /// Session the DSL `request` action sends through. Tests swap in a
    /// session with a stub `URLProtocol`.
    var urlSession: URLSession = .shared

    /// Set while a `dismiss` action's modal dismissal is in flight. Navigation
    /// requests posted after it (a `dismiss` followed by `navigation` in one
    /// action list) wait for it, then run on the presenting screen's stack.
    var pendingDismissal: Task<Void, Never>?

    /// Opens links through the app's `routes` (routes.md); nil before the app loads.
    var router: RouteRouter?

    /// The open web flow (actions.md, "Web flow with a return"); it takes its return link first.
    var webFlow: WebFlow?

    /// Set while a flow step with `history: "replace"` posts its navigation
    /// (flows.md): the pushed step takes the place of one of these screens.
    var flowReplacing: Set<String>?

    /// Set while a context menu's `onPreviewTap` runs: the expanding preview
    /// is the transition, so a push it starts runs without one of its own
    /// (context-menu.md, `onPreviewTap`).
    var suppressesNavigationTransitions = false

    /// Loads screens by id (the app instance), for screens built ahead of a push.
    weak var screenLoader: (any ScreenLoaderProtocol)?

    /// A screen built while a context menu was open, for the push its
    /// preview tap runs: pushed at once when the preview expands, so the
    /// expansion dissolves straight into it (no frame of the old screen, no
    /// empty images).
    var preparedPush: (screenId: String, params: [String: Any], controller: UIViewController)?

    /// Takes the prepared screen when it is the one a push to `screenId`
    /// with `params` opens.
    func takePreparedPush(screenId: String, params: [String: Any]) -> UIViewController? {
        guard let prepared = preparedPush, prepared.screenId == screenId,
              NSDictionary(dictionary: prepared.params).isEqual(to: params) else { return nil }
        preparedPush = nil
        return prepared.controller
    }

    init(
        logger: A8Log = A8Log(),
        appearance: App8Appearance = App8Appearance(),
        layoutMode: App8LayoutMode = App8LayoutMode(),
        focusManager: FocusManager = FocusManager(),
        keyboardService: KeyboardHeightServiceProtocol = KeyboardHeightService(),
        translationStore: TranslationStore = TranslationStore(),
        eventBus: App8EventBus = App8EventBus(),
        analyticsBus: App8AnalyticsBus = App8AnalyticsBus()
    ) {
        self.logger = logger
        self.appearance = appearance
        self.layoutMode = layoutMode
        self.focusManager = focusManager
        self.keyboardService = keyboardService
        self.translationStore = translationStore
        self.eventBus = eventBus
        self.analyticsBus = analyticsBus
        focusManager.logger = logger
    }
}

extension CodingUserInfoKey {
    /// Inject the context's logger into a `JSONDecoder` via `userInfo` so decode-time
    /// helpers (FailableDecodable, SafeArrayCodable, ColorHex) can log without holding
    /// a context reference. Absent → no-op (safe for tests that decode raw fixtures).
    static let app8Logger = CodingUserInfoKey(rawValue: "dev.app8.engine.logger")!

    /// Inject an animation pointer resolver. When a screen references a named
    /// animation by `{ "id": "..." }`, the engine sets a closure here so
    /// `DSL.Model.Animation.init(from:)` can replace the pointer with the
    /// resolved inline form during decode. Absent → pointer is preserved as
    /// `.pointer(id)` (instantaneous at runtime + warning).
    /// Stored value type: `(String) -> DSL.Model.Animation.Inline?`.
    static let app8AnimationResolver = CodingUserInfoKey(rawValue: "dev.app8.engine.animationResolver")!

    /// Inject a transition pointer resolver. When an action/screen references a
    /// named transition by `{ "id": "..." }`, the engine sets a closure here so
    /// `DSL.Model.ScreenTransition.init(from:)` can replace the pointer with the
    /// resolved inline form during decode. Absent → pointer is preserved as
    /// `.pointer(id)` (falls back to the native transition at runtime).
    /// Stored value type: `(String) -> DSL.Model.ScreenTransition.Inline?`.
    static let app8TransitionResolver = CodingUserInfoKey(rawValue: "dev.app8.engine.transitionResolver")!
}
