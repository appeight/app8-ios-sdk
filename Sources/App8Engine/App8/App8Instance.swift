import UIKit
import Combine

public extension App8 {

    /// Current screen context within the app's navigation hierarchy
    struct ScreenContext: Sendable, Equatable {
        public let screenId: String
        public let title: String?
        public let flowId: String

        public init(screenId: String, title: String?, flowId: String) {
            self.screenId = screenId
            self.title = title
            self.flowId = flowId
        }
    }

    @MainActor
    protocol Instance: AnyObject {
        func startApp() async throws -> UIViewController

        /// Render a single flow from the app manifest, starting at `flowId`
        /// rather than `navigation.startFlow`. Member screens load lazily via
        /// the data source as the user navigates. A cloud-delivery SDK pairs
        /// this with a flow-scoped data source so a published flow's screens
        /// resolve through the flow channel, not the public screen channel.
        func renderFlow(flowId: String) async throws -> UIViewController

        func stopApp()

        /// Opens a link through the app's `routes` (routes.md): an http(s) URL
        /// of its `linkHosts`, a custom-scheme URL the host hands over (its
        /// host is the first path segment), or a bare path (`/items/42`).
        /// Returns true when a route matched, also when the link waits for
        /// the app to start or for a route's condition. An unknown link
        /// changes nothing and returns false. Since 0.7.27.
        @discardableResult
        func open(link: URL) -> Bool

        /// Publishes the currently visible screen context within the navigation hierarchy
        var screenContext: AnyPublisher<App8.ScreenContext, Never> { get }

        // MARK: - Event + Analytics buses

        /// Bus that delivers host-facing `.emit` action events from DSL
        /// screens. Use directly or via the convenience methods on
        /// `App8.Instance` (`subscribe(...)`, `events`, `eventStream`,
        /// `setEventHandler(_:)`).
        var eventBus: App8EventBus { get }

        /// Bus for analytics events — both author-declared and auto-fired
        /// (`app8.screen.appeared`, `app8.component.tapped`, etc.). Use
        /// directly or via the convenience methods (`observeAnalytics(...)`,
        /// `setAnalyticsHandler(_:)`).
        var analyticsBus: App8AnalyticsBus { get }

        /// Per-instance toggles for which auto-fired analytics events the
        /// engine emits. Defaults are sensible for product analytics; tweak
        /// `autoComponentTaps`, `autoScreenEvents`, etc. to suppress.
        var analyticsConfig: App8AnalyticsConfig { get set }

        // Independent screen rendering
        func renderScreen(screenId: String, options: ScreenRenderOptions) async throws -> UIViewController
        func screenshotScreen(screenId: String, options: ScreenRenderOptions) async throws -> UIImage

        // MARK: - Per-instance services (formerly process-wide singletons)

        /// Engine logging level. Default `.none`. Set to `.debug` during development
        /// to see render/decode/streaming logs printed to stdout.
        var logLevel: A8Log.Level { get set }

        /// User interface style override applied to every screen rendered by this
        /// instance. Default `.unspecified` (inherit from system / host).
        var userInterfaceStyle: UIUserInterfaceStyle { get set }

        /// Layout-inspection debug mode. When `true`, components render as
        /// semi-transparent boxes to verify layout structure. Default `false`.
        var layoutModeEnabled: Bool { get set }

        /// Whether layout-mode shows component-id labels in corners. Default `true`.
        var layoutModeShowsLabels: Bool { get set }

        // MARK: - Localisation

        /// Override the locale used for `{"$i18n": ...}` lookups and locale-aware
        /// formatters (currency, number, date). Pass `nil` to revert to the
        /// device's first preferred language. Visible on the next render only —
        /// already-rendered text is not re-resolved.
        func setLocale(_ locale: String?)

        /// Override → device default → app `defaultLocale`.
        var currentLocale: String { get }

        // MARK: - Asset discovery

        /// Walks the decoded DSL tree for `screenId` and returns every
        /// remote-image asset reference and font (PostScript-name +
        /// optional face asset) the screen requires. Internally calls
        /// `ensureInfrastructureReady()` so app-level styles / templates
        /// / font families are available for font-asset resolution.
        /// Results are deduplicated.
        ///
        /// Partners (typically a cloud-delivery SDK) use this to prefetch
        /// only what's actually referenced — image bytes for `image`
        /// components, font bytes for fonts referenced by `text.fontFamily`
        /// or `font.family.displayName` — instead of eagerly downloading
        /// every asset declared by the asset manifest.
        func collectAssetReferences(screenId: String) async throws -> App8.AssetReferenceSet

        /// Walks every screen reachable from the app manifest's flows
        /// (each `navigation.flows[].startScreen` plus screens linked via
        /// actions, tabs, navigation bar, collection templates) and
        /// unions their asset references. For boot-time "prefetch the
        /// whole app" flows. Per-screen decode failures are silently
        /// skipped so a single broken screen doesn't abort the batch.
        func collectAllAssetReferences() async throws -> App8.AssetReferenceSet

        /// Returns every screen id reachable from the app manifest — the
        /// `startScreen` of each `navigation.flows[]` entry plus screens
        /// linked transitively via actions, tabs, navigation bar items,
        /// and collection templates. Cloud-delivery SDKs use this to
        /// warm the full app graph rather than just the flow entry
        /// points. Per-screen load failures are silently skipped so a
        /// single broken screen doesn't abort discovery.
        func discoverAllReachableScreenIds() async throws -> [String]

        // MARK: - Prefetch

        /// Decodes the DSL for each screen (loads the JSON, runs template
        /// preprocessing, decodes the typed tree) and warms `URLCache.shared`
        /// with every remote image those screens reference. At render time the
        /// engine's `ImageLoader` (built on `URLSessionConfiguration.default`)
        /// reads from `URLCache.shared`, so a prefetched flow paints with no
        /// network round-trip for cache-hit URLs.
        ///
        /// Errors per-screen are logged and skipped — one broken screen never
        /// aborts the batch. Returns when every in-flight request has settled.
        ///
        /// Hosts using `App8Cloud.Instance` should usually call the cloud SDK's
        /// own `prefetch(screens:)` / `prefetchAll(includingAssets:)` instead,
        /// which additionally seeds the disk-backed asset cache and font
        /// registry; this engine-level API targets bundled-DSL integrations.
        func prefetchImages(forScreens screenIds: [String]) async

        /// Convenience over `prefetchImages(forScreens:)` that walks every
        /// screen reachable from the app manifest's flows via
        /// `discoverAllReachableScreenIds()`.
        func prefetchAllImages() async
    }

    @MainActor
    protocol DebugInstance: Instance {
        var debug: App8.DebugProtocol { get }

        // Screen analysis
        func analyzeScreen(screenId: String) async throws -> ScreenAnalysis
        func getAllScreenManifest() async throws -> [ScreenManifestEntry]

        /// Renders a screen with host-supplied safe-area insets, for tooling that
        /// renders screens onto a transformed / zoomed canvas (e.g. the App8 design
        /// canvas), where UIKit's propagated safe area is unreliable.
        ///
        /// The supplied insets are ADDED to the screen's live `safeAreaInsets`
        /// (alongside any `additionalSafeAreaInsets` declared by the DSL). This
        /// assumes the host renders into a container whose real safe area is ~zero
        /// — against a normal window with non-zero system insets the values would
        /// double-count. Non-finite or negative components are sanitized to 0.
        ///
        /// Not part of the production `Instance` API.
        func renderScreen(screenId: String, options: ScreenRenderOptions,
                          fixedSafeAreaInsets: UIEdgeInsets) async throws -> UIViewController
    }
}

public extension App8.Instance {
    /// Hosts and test doubles that do not route links.
    @discardableResult
    func open(link: URL) -> Bool { false }
}
