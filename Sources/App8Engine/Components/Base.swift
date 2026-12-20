import Foundation

extension DSL.Model.Component {
    typealias M = DSL.Model

    struct Content<Properties: Decodable & Sendable, StyleContent: Decodable & Sendable>: EntityContent, M.StatefulContent, M.VariablesHolder, M.EventTriggersHolder {
        typealias StateType = M.State<Properties, StyleContent>

        let properties: Properties
        var style: StyleContent?
        let layout: M.Layout?
        let actions: [M.ActionTrigger: [M.Action]]?
        let analytics: [M.ActionTrigger: M.AnalyticsBinding]?
        let gestures: M.Gestures?

        /// Long-press preview + menu items (view, stackView, image, button).
        let contextMenu: M.ContextMenu?

        /// Universal interaction overrides (isUserInteractionEnabled, clipsToBounds,
        /// zIndex). Applies to every component type — see `M.Interaction`.
        let interaction: M.Interaction?

        /// Universal accessibility metadata (label, hint, value, traits, …).
        /// Applies to every component type — see `M.Accessibility`.
        let accessibility: M.Accessibility?

        /// `properties.isHidden`, read for every component type.
        let hiddenFlag: String?
        /// `animation` of a wrapped `properties.isHidden`.
        let hiddenAnimation: M.Animation?

        /// Default state name - can be static ("normal") or expression ("{{condition ? 'a' : 'b'}}")
        let defaultStateName: String?
        var states: [String: M.State<Properties, StyleContent>]?
        let triggers: [M.Trigger: String]?

        let variables: [String: VariableDefinition]?

        /// Navigation bar configuration (for screens only)
        let navigationBar: M.NavigationBar?

        /// Content pinned to the bottom of the screen (for screens only)
        let bottomBar: M.BottomBar?

        /// Per-component transition context. On a **screen root** this is the
        /// screen's default `ScreenTransition` (used when navigating *to* this
        /// screen and the navigation action declares no transition of its own;
        /// overridden by an action-level transition, overrides the app default).
        /// On a **child component** this is an `ElementTransition` participation
        /// context (a matching `key`) for shared-element transitions. See
        /// `M.ComponentTransition`.
        let transition: M.ComponentTransition?

        /// Whether to hide the tab bar when this screen is pushed (for screens only)
        let hidesTabBar: Bool?

        /// Whether the interactive swipe-back (edge-pan pop) gesture is enabled
        /// while this screen is on top of the navigation stack (for screens only).
        /// Defaults to `true` (standard iOS behavior). Set `false` to make a
        /// screen non-dismissable by swipe — e.g. a forward-only onboarding step.
        let swipeBackEnabled: Bool?

        /// `false` (or an expression that is false) keeps a sheet showing this
        /// screen open when the person swipes it down (screen.md, 0.7.27):
        /// `isModalInPresentation`. Absent: true.
        let swipeToDismiss: String?

        /// Light or dark for this screen only (for screens only): UIKit's
        /// `overrideUserInterfaceStyle` on the screen, its navigation bar,
        /// status bar and what it presents. Absent (or an unknown value) follows
        /// the app's appearance.
        let userInterfaceStyle: M.App.UserInterfaceStyle?

        /// The status bar over this screen (for screens only, 0.7.27):
        /// "default", "light", "dark" or "hidden". Lenient: anything else is "default".
        let statusBar: String?

        /// Whether tapping outside text inputs dismisses the keyboard (for screens only)
        let dismissKeyboardOnTap: Bool?

        /// When true, ScreenViewController starts a StreamingSession after initial render (for screens only)
        let streaming: Bool?

        /// Additional safe area insets contributed by this component to its parent screen (optional)
        let additionalSafeAreaInsets: M.EdgeInsets?

        let onEvent: [M.EventTrigger]?

        @SafeArrayDecodable
        var children: [`Any`] = []

        mutating func resolveStateStylePointers(resolver: (String) -> (any M.Style.Entity)?) {
            guard var statesDict = states else { return }
            for (stateName, var state) in statesDict {
                if var stateStyle = state.style as? M.Style.StylePointerResolvable {
                    stateStyle.resolveStylePointers(resolver: resolver)
                    state.setResolvedStyle(stateStyle)
                    statesDict[stateName] = state
                }
            }
            states = statesDict
        }

        enum CodingKeys: CodingKey {
            case properties
            case style
            case layout
            case actions
            case analytics
            case gestures
            case contextMenu
            case interaction
            case accessibility
            case defaultStateName
            case states
            case triggers
            case variables
            case navigationBar
            case bottomBar
            case transition
            case hidesTabBar
            case swipeBackEnabled
            case swipeToDismiss
            case userInterfaceStyle
            case statusBar
            case dismissKeyboardOnTap
            case streaming
            case additionalSafeAreaInsets
            case onEvent
            case children
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            if let propertiesType = Properties.self as? CustomDecodable.Type {
                let decoded = try propertiesType.decode(fromContainer: c, key: .properties)
                guard let typed = decoded as? Properties else {
                    throw DecodingError.typeMismatch(
                        Properties.self,
                        DecodingError.Context(
                            codingPath: c.codingPath + [CodingKeys.properties],
                            debugDescription: "CustomDecodable returned \(type(of: decoded)), expected \(Properties.self)"
                        )
                    )
                }
                properties = typed
            } else if let decoded = try c.decodeIfPresent(Properties.self, forKey: .properties) {
                properties = decoded
            } else {
                properties = try JSONDecoder().decode(Properties.self, from: Data("{}".utf8))
            }
            if let styleType = StyleContent.self as? CustomDecodable.Type {
                let decoded = try styleType.decode(fromContainer: c, key: .style)
                guard let typed = decoded as? StyleContent else {
                    throw DecodingError.typeMismatch(
                        StyleContent.self,
                        DecodingError.Context(
                            codingPath: c.codingPath + [CodingKeys.style],
                            debugDescription: "CustomDecodable returned \(type(of: decoded)), expected \(StyleContent.self)"
                        )
                    )
                }
                style = typed
            } else {
                style = try c.decodeIfPresent(StyleContent.self, forKey: .style)
            }
            
            hiddenFlag       = HiddenFlagDecoding.decode(from: c, propertiesKey: .properties)
            hiddenAnimation  = HiddenFlagDecoding.decodeAnimation(from: c, propertiesKey: .properties)
            layout           = try c.decodeIfPresent(M.Layout.self, forKey: .layout)
            if let rawActions = try c.decodeIfPresent([String: M.ActionList].self, forKey: .actions) {
                var converted: [M.ActionTrigger: [M.Action]] = [:]
                for (key, value) in rawActions {
                    if let trigger = M.ActionTrigger(rawValue: key) {
                        converted[trigger] = value.actions
                    }
                }
                actions = converted.isEmpty ? nil : converted
            } else {
                actions = nil
            }
            if let rawAnalytics = try c.decodeIfPresent([String: M.AnalyticsBinding].self, forKey: .analytics) {
                var converted: [M.ActionTrigger: M.AnalyticsBinding] = [:]
                for (key, value) in rawAnalytics {
                    if let trigger = M.ActionTrigger(rawValue: key) {
                        converted[trigger] = value
                    }
                }
                analytics = converted.isEmpty ? nil : converted
            } else {
                analytics = nil
            }
            gestures         = try c.decodeIfPresent(M.Gestures.self, forKey: .gestures)
            contextMenu      = try c.decodeIfPresent(M.ContextMenu.self, forKey: .contextMenu)
            interaction      = try c.decodeIfPresent(M.Interaction.self, forKey: .interaction)
            accessibility    = try c.decodeIfPresent(M.Accessibility.self, forKey: .accessibility)
            defaultStateName = try c.decodeIfPresent(String.self, forKey: .defaultStateName)
            states           = try c.decodeIfPresent([String: M.State<Properties, StyleContent>].self, forKey: .states)
            variables        = try c.decodeIfPresent([String: VariableDefinition].self, forKey: .variables)
            navigationBar    = try c.decodeIfPresent(M.NavigationBar.self, forKey: .navigationBar)
            bottomBar        = try c.decodeIfPresent(M.BottomBar.self, forKey: .bottomBar)
            transition       = try c.decodeIfPresent(M.ComponentTransition.self, forKey: .transition)
            hidesTabBar      = try c.decodeIfPresent(Bool.self, forKey: .hidesTabBar)
            swipeBackEnabled = try c.decodeIfPresent(Bool.self, forKey: .swipeBackEnabled)
            swipeToDismiss = (try? c.decodeScalarOrExpressionIfPresent(forKey: .swipeToDismiss)) ?? nil
            // Lenient: an unknown value or type is ignored, never fails the screen.
            userInterfaceStyle = (try? c.decodeIfPresent(String.self, forKey: .userInterfaceStyle))
                .flatMap { $0 }
                .flatMap(M.App.UserInterfaceStyle.init(rawValue:))
            statusBar = (try? c.decodeIfPresent(String.self, forKey: .statusBar)).flatMap { $0 }
            dismissKeyboardOnTap = try c.decodeIfPresent(Bool.self, forKey: .dismissKeyboardOnTap)
            streaming        = try c.decodeIfPresent(Bool.self, forKey: .streaming)
            additionalSafeAreaInsets = try c.decodeIfPresent(M.EdgeInsets.self, forKey: .additionalSafeAreaInsets)
            onEvent          = try c.decodeIfPresent([M.EventTrigger].self, forKey: .onEvent)

            if let rawTriggers = try c.decodeIfPresent([String: String].self, forKey: .triggers) {
                var converted: [M.Trigger: String] = [:]
                for (key, value) in rawTriggers {
                    if let trigger = M.Trigger(rawValue: key) {
                        converted[trigger] = value
                    }
                }
                triggers = converted.isEmpty ? nil : converted
            } else {
                triggers = nil
            }

            if let children = try c.decodeIfPresent(SafeArrayDecodable<`Any`>.self, forKey: .children) {
                _children = children
            }
        }
    }
}
