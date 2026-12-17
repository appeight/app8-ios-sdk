import UIKit

extension DSL.Model {

    public struct App: Decodable {
        /// App id. Names persisted-variable storage (`app8.<id>`).
        let id: String?
        let title: String?
        let bundleId: String?
        let defaultUserInterfaceStyle: UserInterfaceStyle?
        let navigation: Navigation?
        /// Reusable animation registry. Each entry is a wrapped or flat
        /// `Animation` (no pointer-only entries here — those would self-reference).
        let animations: [Animation]?
        /// Reusable screen-transition registry. Mirrors `animations`: each entry
        /// is a wrapped or flat `ScreenTransition`, referenced elsewhere by
        /// `{ "id": "..." }` pointer.
        let transitions: [ScreenTransition]?
        /// App-wide default transition. Lowest-priority fallback when neither the
        /// navigation action nor the target screen declares one.
        let defaultTransition: ScreenTransition?
        /// App-scope variables, visible from every screen (`component → screen →
        /// app` lookup). They live as long as the app instance: a cart, a session.
        let variables: [String: VariableDefinition]?
        /// API calls by name (operations.md), used by `query` variables and `runOperation`.
        let operations: [String: Operation]?
        /// Drawn once behind every screen and kept still in transitions
        /// (navigation.md, "App background"). Since 0.7.26.
        let background: Background?
        /// Web hosts whose http(s) links belong to the app (routes.md). Since 0.7.27.
        let linkHosts: [String]?
        /// Links into the app, first match wins (routes.md). Since 0.7.27.
        let routes: SafeArray<Route>?
        /// A component drawn above every screen, the tab bar and modals
        /// (navigation.md, "App overlay"). Since 0.7.27.
        let overlay: Overlay?
        /// Flows of ordered steps by id (flows.md), read when a `flow` action runs. Since 0.7.27.
        let flows: JSONValue?

        /// `overlay`: the id of a component in `components/` (or `{ "component": id }`).
        struct Overlay: Decodable {
            let component: String?
            /// `top` (default): above modals too. `belowModals`: under popups,
            /// sheets and their dimming, above every screen and the tab bar.
            var level: Level = .top

            enum Level: String, Decodable { case top, belowModals }

            private enum CodingKeys: String, CodingKey { case component, level }

            /// Lenient: anything else is no overlay; an unknown level is `top`.
            init(from decoder: any Decoder) throws {
                if let id = try? decoder.singleValueContainer().decode(String.self) {
                    component = id.isEmpty ? nil : id
                } else {
                    let c = try? decoder.container(keyedBy: CodingKeys.self)
                    component = (try? c?.decodeIfPresent(String.self, forKey: .component)) ?? nil
                    level = ((try? c?.decodeIfPresent(Level.self, forKey: .level)) ?? nil) ?? .top
                }
            }
        }

        /// `{ "style": { "material": … } }`, the shape of a section layout's `background` without `padding`.
        struct Background: Decodable {
            var style: DSL.Model.Style.View?
        }

        /// Storage namespace for `persist: true` variables and stored photos:
        /// the host's id (`App8DataSource.persistenceId`), else `id`, else
        /// `bundleId`, else `title`, else the host app's bundle identifier.
        /// The title keeps two apps without ids in one host apart.
        var persistenceId: String { persistenceId(hostId: nil) }

        func persistenceId(hostId: String?) -> String {
            for candidate in [hostId, id, bundleId, title, Bundle.main.bundleIdentifier] {
                if let c = candidate?.trimmingCharacters(in: .whitespaces), !c.isEmpty { return c }
            }
            return "default"
        }

        var initialScreenId: String? {
            guard let navigation else { return nil }
            return navigation.flows.first(where: { $0.id == navigation.startFlow })?.startScreen
        }

        enum UserInterfaceStyle: String, Decodable, SafeEnumCodable {
            case light, dark
            static var unknownCase: Self { .light }
            var ui: UIUserInterfaceStyle {
                switch self {
                case .light:
                    return .light
                case .dark:
                    return .dark
                }
            }
        }
    }
}

extension DSL.Model.App {

    struct Navigation: Decodable {
        let startFlow: String
        @SafeArrayDecodable
        var flows: [Flow]

        struct Flow: Decodable {
            let id: String
            let startScreen: String
        }
    }
}
