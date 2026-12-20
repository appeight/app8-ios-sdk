import Foundation
import Combine
import UIKit

// MARK: - App8

/// Main façade. Framework API
public struct App8 {
    
    @MainActor
    public static func instance(dataSource: App8DataSource) -> App8.Instance {
        return A8(dataSource: dataSource)
    }
    
    @MainActor
    public static func debugInstance(dataSource: App8DataSource) -> App8.DebugInstance {
        return A8(dataSource: dataSource)
    }

    /// Draw a component that fails to build (an unknown type, a template that
    /// does not exist, nesting past the depth limit) as a red box, so authors
    /// see it. Off: it renders nothing and only logs a warning, as apps should.
    /// Default: on in DEBUG builds, off in release builds. Preview and
    /// authoring hosts may turn it on (the web renderer's `showErrors`).
    @MainActor
    public static var showErrors: Bool = {
        #if DEBUG
        return true
        #else
        return false
        #endif
    }()

    /// First step of an account change (host-integration.md, "Account change"): everything of the
    /// old session stops. Running calls, app-scope requests and live subscriptions end and write
    /// nothing; the `persist: true` variables and the stored photos (photos.md) of every app on
    /// this device are removed; queries on screen go back to loading and send nothing. Until
    /// `startSession()`, calls wait, except those with `"session": "none"` (sign-in).
    /// Close running instances first if the next account must start from initial values: they
    /// keep their values in memory and would write them back.
    @MainActor
    public static func endSession() {
        App8Session.end()
        VariablePersistence.clearAll()
        PhotoStore.clearAll()
        VideoStore.clearAll()
    }

    /// Second step of an account change: call it once `prepareRequest` adds the new account's
    /// credentials. Waiting calls go out and queries on screen load again.
    @MainActor
    public static func startSession() {
        App8Session.start()
    }

    /// `endSession()` and `startSession()` at once (Android `App8.clearPersistedData(context)`).
    /// Call it only after the host has changed its credentials: queries on screen load again
    /// right away, through `prepareRequest`.
    @MainActor
    public static func clearPersistedData() {
        endSession()
        startSession()
    }
}

@MainActor
final class A8: App8.DebugInstance {

    typealias Error = App8.Error

    /// Strong reference - A8 instance owns its data source for its lifetime
    private(set) var dataSource: App8DataSource?

    /// Last decoded screen per id with the bytes it came from: pushing the
    /// same screen again (every product page) skips decoding an unchanged
    /// payload. New bytes from the data source are decoded and replace it.
    var decodedScreens: [String: (data: Data, screen: DSL.Model.Component.`Any`)] = [:]

    let context: App8Context

    init(dataSource: App8DataSource) {
        let context = App8Context()
        self.context = context
        self.dataSource = dataSource
        self.decoder = JSONDecoder()
        self.decoder.userInfo[.app8Logger] = context.logger
        appService = App8Service(publicDataSource: dataSource, context: context)
    }

    private(set) var app: DSL.Model.App? {
        didSet { appSubject.send(app) }
    }

    /// Publishes the decoded app once available, then subsequent updates.
    public var appPublisher: AnyPublisher<DSL.Model.App, Never> {
        appSubject.compactMap { $0 }.eraseToAnyPublisher()
    }
    private let appSubject = CurrentValueSubject<DSL.Model.App?, Never>(nil)

    var eventBus: App8EventBus { context.eventBus }
    var analyticsBus: App8AnalyticsBus { context.analyticsBus }
    var analyticsConfig: App8AnalyticsConfig {
        get { context.analyticsConfig }
        set { context.analyticsConfig = newValue }
    }

    var logLevel: A8Log.Level {
        get { context.logger.level }
        set { context.logger.level = newValue }
    }

    var userInterfaceStyle: UIUserInterfaceStyle {
        get { context.appearance.userInterfaceStyle }
        set { context.appearance.userInterfaceStyle = newValue }
    }

    var layoutModeEnabled: Bool {
        get { context.layoutMode.isEnabled }
        set { context.layoutMode.isEnabled = newValue }
    }

    var layoutModeShowsLabels: Bool {
        get { context.layoutMode.showLabels }
        set { context.layoutMode.showLabels = newValue }
    }

    func setLocale(_ locale: String?) {
        context.translationStore.setActive(locale)
    }

    var currentLocale: String {
        context.translationStore.activeLocale
    }

    /// Publishes the currently visible screen context within the navigation hierarchy
    public var screenContext: AnyPublisher<App8.ScreenContext, Never> {
        guard let coordinator = flowCoordinator else {
            return Empty().eraseToAnyPublisher()
        }
        return coordinator.screenContext
    }

    private(set) var styles: [String: DSL.Model.Style.`Any`] = [:] {
        didSet { decodedScreens.removeAll() } // decoding resolves style pointers
    }

    /// [animationId : Animation.Inline]. Built from `DSL.Model.App.animations`; consumed at
    /// screen decode time via `decoder.userInfo[.app8AnimationResolver]` so
    /// `{ "id": "..." }` references in screen JSON resolve to inline form.
    private(set) var animationsById: [String: DSL.Model.Animation.Inline] = [:]

    private(set) var templateResolver: TemplateResolver? {
        didSet { decodedScreens.removeAll() } // decoding expands templates
    }

    private(set) var initialScreen: DSL.Model.Component.`Any`?

    /// Deduplicate concurrent prefetch/startApp.
    private var inFlightReadyTask: Task<Void, Swift.Error>?

    private(set) var appService: App8Service?

    private var flowCoordinator: FlowCoordinator?

    private let decoder: JSONDecoder

    private(set) lazy var debug: App8.DebugProtocol = App8.Debug(self)
    
    /// Fetches and caches: app model, all declared stylesheets, and the initial screen.
    /// Safe to call multiple times; concurrent calls coalesce.
    public func prefetch() async throws {
        try await awaitReady()
    }

    /// Waits for readiness and returns the initial root view controller.
    public func startApp() async throws -> UIViewController {
        try await awaitReady()

        guard let app, let appService else {
            throw Error.appInitFailed
        }

        context.appBackground = AppBackgroundView.resolve(app.background, resolver: appService.styleResolver)
        MaterialView.defaultImageFillLoader = appService
        let root = App8RootViewController(app: app, context: context)
        if let id = app.overlay?.component { root.overlay = (id, appService, app.overlay?.level ?? .top) }

        context.screenLoader = self
        let coordinator = FlowCoordinator(app: app, screenLoader: self, appService: appService, context: context)
        self.flowCoordinator = coordinator

        do {
            let flowVC = try await coordinator.start()
            root.embedFlow(flowVC)
        } catch {
            return appService.renderErrorScreen(errorText: "Failed to start app: \(error.localizedDescription)")
        }
        attachRouter(app: app, appService: appService, coordinator: coordinator)

        return root
    }

    /// Render a single flow from the app manifest, starting at `flowId`
    /// instead of `navigation.startFlow`. Returns a root view controller that
    /// hosts the flow's navigation stack.
    ///
    /// Member screens load lazily through the data source's `getScreen` as the
    /// user navigates — a cloud-delivery SDK supplies a data source that routes
    /// those fetches to the flow-scoped endpoint, keeping a published flow's
    /// screens isolated from the public single-screen channel.
    public func renderFlow(flowId: String) async throws -> UIViewController {
        // Infrastructure only (app model + styles + templates). Unlike
        // `awaitReady()` we don't pre-load the manifest's initialScreen — the
        // coordinator loads `flowId`'s start screen, which may differ.
        try await ensureInfrastructureReady()

        guard let app, let appService else {
            throw Error.appInitFailed
        }

        context.appBackground = AppBackgroundView.resolve(app.background, resolver: appService.styleResolver)
        MaterialView.defaultImageFillLoader = appService
        let root = App8RootViewController(app: app, context: context)
        if let id = app.overlay?.component { root.overlay = (id, appService, app.overlay?.level ?? .top) }

        let coordinator = FlowCoordinator(
            app: app,
            screenLoader: self,
            appService: appService,
            context: context,
            startFlowId: flowId
        )
        self.flowCoordinator = coordinator

        do {
            let flowVC = try await coordinator.start()
            root.embedFlow(flowVC)
        } catch {
            return appService.renderErrorScreen(errorText: "Failed to start flow: \(error.localizedDescription)")
        }
        attachRouter(app: app, appService: appService, coordinator: coordinator)

        return root
    }

    public func stopApp() {
        flowCoordinator?.stop()
        flowCoordinator = nil
        context.router?.coordinator = nil
    }

    // MARK: - Routes (routes.md)

    /// A link handed over before the app description had loaded.
    private var earlyLink: URL?

    @discardableResult
    public func open(link: URL) -> Bool {
        // The open web flow's return link closes it and opens nothing else.
        if context.webFlow?.take(link) == true { return true }
        guard let router = context.router else {
            // Before the app has loaded: kept and tried with the first screen.
            earlyLink = link
            return true
        }
        return router.open(url: link)
    }

    private func attachRouter(app: DSL.Model.App, appService: App8Service, coordinator: FlowCoordinator) {
        appService.setFlows(app.flows)
        let router = context.router ?? RouteRouter(app: app, service: appService, context: context)
        context.router = router
        if let link = earlyLink {
            earlyLink = nil
            router.open(url: link)
        }
        router.coordinator = coordinator
    }

    private var infrastructureReady = false

    /// Deduplicate concurrent infrastructure loading.
    private var inFlightInfraTask: Task<Void, Swift.Error>?

    /// Loads app model, styles, and templates without requiring initialScreenId.
    /// Safe to call multiple times; concurrent calls coalesce.
    func ensureInfrastructureReady() async throws {
        if infrastructureReady { return }

        if let t = inFlightInfraTask {
            try await t.value
            return
        }

        let task = Task { [weak self] in
            guard let self else { throw Self.Error.dataSourceDeallocated }
            guard let ds = self.dataSource else { throw Self.Error.dataSourceDeallocated }

            if self.app == nil {
                let appData = try await ds.getApp()
                if let appJson = String(data: appData, encoding: .utf8) {
                    context.logger.debug("App8: raw app.json = \(appJson)")
                }
                guard String(data: appData, encoding: .utf8) != nil else {
                    throw Self.Error.invalidUTF8("app.json")
                }
                do {
                    let model = try LenientDocumentDecoding.decode(DSL.Model.App.self, from: appData, using: self.decoder) {
                        context.logger.warning("app.json: \($0)")
                    }
                    self.app = model
                    context.appId = model.id
                    let persistenceId = model.persistenceId(hostId: ds.persistenceId)
                    context.persistenceId = persistenceId
                    if let operations = model.operations {
                        await self.appService?.operations.define(operations)
                    }
                    if let variables = model.variables {
                        await self.appService?.defineAppVariables(variables, appId: persistenceId)
                    }
                    // Photos no persisted variable mentions any more (photos.md, Cleanup).
                    PhotoStore.sweepInBackground(appId: persistenceId)
                    // Pointer-only entries would self-reference and are skipped (inlineOrNil → nil).
                    let registry: [String: DSL.Model.Animation.Inline] = (model.animations ?? [])
                        .reduce(into: [:]) { acc, entry in
                            if let inline = entry.inlineOrNil, let key = inline.id {
                                acc[key] = inline
                            }
                        }
                    self.animationsById = registry
                    self.decoder.userInfo[.app8AnimationResolver] = { @Sendable (id: String) -> DSL.Model.Animation.Inline? in
                        registry[id]
                    }
                    // Expose the animation registry to navigation-time transition
                    // resolution (e.g. a transition whose `animation` is a pointer).
                    self.context.animationResolver = { id in registry[id] }

                    // Build the transition registry. App.json is decoded before the
                    // animation resolver above is installed, so a registry transition's
                    // `animation` pointer is still unresolved here — normalize it now
                    // against `registry` so resolved entries carry concrete timing.
                    let resolveAnim: (String) -> DSL.Model.Animation.Inline? = { registry[$0] }
                    let transitionRegistry: [String: DSL.Model.ScreenTransition.Inline] =
                        (model.transitions ?? []).reduce(into: [:]) { acc, entry in
                            guard var inline = entry.inlineOrNil, let key = inline.id else { return }
                            inline.normalizeAnimation(resolveBy: resolveAnim)
                            acc[key] = inline
                        }
                    self.decoder.userInfo[.app8TransitionResolver] = { @Sendable (id: String) -> DSL.Model.ScreenTransition.Inline? in
                        transitionRegistry[id]
                    }

                    // App-wide default transition (lowest-priority fallback). Resolve
                    // its pointer against the registry we just built, and its animation
                    // pointer against the animation registry.
                    if var defaultInline = model.defaultTransition?.inline(resolveBy: { transitionRegistry[$0] }) {
                        defaultInline.normalizeAnimation(resolveBy: resolveAnim)
                        self.context.appDefaultTransition = defaultInline
                    }
                } catch {
                    throw Self.Error.appDecodeFailed(underlying: error)
                }
            }

            if self.styles.isEmpty {
                let stylesData = await self.followingScreen(try await ds.getStyles())
                var flatStyleItems: [DSL.Model.Style.`Any`] = stylesData.enumerated()
                    .compactMap { i, data -> [DSL.Model.Style.`Any`]? in
                        guard String(data: data, encoding: .utf8) != nil else {
                            return []
                        }
                        return (try? self.decoder.decode([FailableDecodable<DSL.Model.Style.`Any`>].self, from: data))?.resolve()
                    }
                    .flatMap { $0 }

                var styleItemsDict: [String: DSL.Model.Style.`Any`] = flatStyleItems.reduce(into: [:]) { acc, style in
                    acc[style.id] = style
                }
                var madeProgress = true
                while madeProgress {
                    madeProgress = false
                    for i in 0 ..< flatStyleItems.count {
                        let wasResolved = flatStyleItems[i].isResolved()
                        var itemCopy = flatStyleItems[i]
                        itemCopy.resolveStylePointers { id in
                            return styleItemsDict[id]?.asEntity()
                        }
                        flatStyleItems[i] = itemCopy
                        styleItemsDict[itemCopy.id] = itemCopy
                        if !wasResolved && itemCopy.isResolved() {
                            madeProgress = true
                        }
                    }
                }
                self.styles = styleItemsDict
            }

            // Must run before any screen renders so i18n keys don't flash as
            // raw keys. Non-fatal: a failure leaves the store empty and keys
            // render as debug placeholders.
            do {
                let translationsData = try await ds.getTranslations()
                let bundle = try JSONDecoder().decode(TranslationStore.Bundle.self, from: translationsData)
                self.context.translationStore.load(
                    defaultLocale: bundle.defaultLocale,
                    locales: bundle.locales
                )
                let localeList = bundle.locales.keys.sorted().joined(separator: ",")
                context.logger.debug("App8: loaded translations — defaultLocale=\(bundle.defaultLocale), locales=\(localeList)")
            } catch {
                context.logger.warning("App8: getTranslations failed — \(error). i18n keys will render as debug placeholders.")
            }

            if self.templateResolver == nil {
                let componentsData = await self.followingScreen(try await ds.getComponents())
                let templateItems: [DSL.Model.Component.Template] = componentsData.compactMap { data in
                    do {
                        return try LenientDocumentDecoding.decode(DSL.Model.Component.Template.self, from: data, using: self.decoder) {
                            context.logger.warning("template: \($0)")
                        }
                    } catch let excluded as PlatformOverrides.Excluded {
                        context.logger.debug("Skipping component template: \(excluded)")
                        return nil
                    } catch {
                        context.logger.warning("Failed to decode component template: \(error)")
                        return nil
                    }
                }
                var resolver = TemplateResolver(templates: templateItems)
                resolver.resolveAllTemplates()
                self.templateResolver = resolver

                self.appService?.setTemplateResolver(resolver, styleResolver: self.resolveStylePointer)

                // Lets StreamingSession push style changes at runtime.
                self.appService?.styleRegistryUpdater = { [weak self] newStyles in
                    MainActor.assumeIsolated { self?.mergeStyles(newStyles) }
                }
            }

            self.infrastructureReady = true
        }

        inFlightInfraTask = task
        do {
            try await task.value
        } catch {
            inFlightInfraTask = nil
            throw error
        }
    }

    /// Ensures app, stylesheets, and initial screen are loaded.
    private func awaitReady() async throws {
        try await ensureInfrastructureReady()

        if let t = inFlightReadyTask {
            try await t.value
            return
        }

        let task = Task { [weak self] in
            guard let self else { throw Self.Error.dataSourceDeallocated }
            guard let ds = self.dataSource else { throw Self.Error.dataSourceDeallocated }

            guard let app = self.app else { throw Self.Error.appDecodeFailed(underlying: NSError(domain: "App8", code: -1)) }
            guard let initialScreenId = app.initialScreenId, !initialScreenId.isEmpty else {
                context.logger.error("appMissingInitialScreenId — app: title=\(app.title ?? "nil"), navigation=\(app.navigation.map { "startFlow=\($0.startFlow), flows=[\($0.flows.map(\.id).joined(separator: ", "))]" } ?? "nil")")
                throw Self.Error.appMissingInitialScreenId
            }

            if self.initialScreen == nil {
                let screenData = await followingScreen([try await ds.getScreen(screenId: initialScreenId)])[0]
                guard String(data: screenData, encoding: .utf8) != nil else {
                    throw Self.Error.invalidUTF8("\(initialScreenId).json")
                }
                do {
                    let screen = try self.decodeComponent(screenData, as: DSL.Model.Component.`Any`.self)
                    self.initialScreen = screen
                } catch {
                    throw Self.Error.screenDecodeFailed(id: initialScreenId, underlying: error)
                }
            }
        }

        inFlightReadyTask = task
        do {
            try await task.value
        } catch {
            inFlightReadyTask = nil
            throw error
        }
    }
    
    /// Documents with their numbers that follow the screen worked out (`ScreenNumbers`).
    private func followingScreen(_ documents: [Data]) async -> [Data] {
        guard let service = appService else { return documents }
        return await MainActor.run { documents.map(service.resolveScreenNumbers) }
    }

    private func decodeComponent<T: Decodable>(_ data: Data, as type: T.Type) throws -> DSL.Model.Component.`Any` {
        // Templates expanded, platform overrides applied (platforms.md).
        let processedData = try TemplatePreprocessor.prepareScreen(data, resolver: templateResolver)

        var component = try LenientDocumentDecoding.decode(DSL.Model.Component.`Any`.self, from: processedData, using: self.decoder) {
            context.logger.warning("screen: \($0)")
        }
        component.resolveStylePointers(resolver: resolveStylePointer)
        return component
    }

    private func resolveStylePointer(styleId: String) -> (any DSL.Model.Style.Entity)? {
        return styles[styleId]?.asEntity()
    }

    /// Merges new style entities into the live registry, then re-runs multi-pass resolution
    /// so transitive changes (e.g. color → fill → material) propagate automatically.
    private func mergeStyles(_ newStyles: [DSL.Model.Style.`Any`]) {
        // Insert in raw (pointer) form so re-resolution can propagate changes.
        for style in newStyles {
            styles[style.id] = style
        }
        var madeProgress = true
        while madeProgress {
            madeProgress = false
            for key in styles.keys {
                guard var style = styles[key] else { continue }
                let wasResolved = style.isResolved()
                style.resolveStylePointers { [weak self] id in self?.styles[id]?.asEntity() }
                styles[key] = style
                if !wasResolved && style.isResolved() { madeProgress = true }
            }
        }
    }
}

// MARK: - Asset reference discovery

extension A8 {

    public func collectAssetReferences(screenId: String) async throws -> App8.AssetReferenceSet {
        try await ensureInfrastructureReady()
        let component = try await loadScreen(id: screenId)
        let collector = AssetReferenceCollector(fontAssetResolver: makeFontAssetResolver())
        return collector.collect(component: component)
    }

    public func collectAllAssetReferences() async throws -> App8.AssetReferenceSet {
        try await ensureInfrastructureReady()
        guard let app = self.app else {
            throw Error.appInitFailed
        }
        let collector = AssetReferenceCollector(fontAssetResolver: makeFontAssetResolver())
        return await collector.collectForApp(app) { [weak self] screenId in
            guard let self else { throw Error.dataSourceDeallocated }
            return try await self.loadScreen(id: screenId)
        }
    }

    // MARK: - Prefetch (image-cache warming)

    public func prefetchImages(forScreens screenIds: [String]) async {
        guard !screenIds.isEmpty else { return }
        let logger = context.logger
        var urlsToWarm: Set<String> = []
        for screenId in screenIds {
            do {
                let refs = try await collectAssetReferences(screenId: screenId)
                let urls = refs.images.compactMap { $0.url }.filter { !$0.isEmpty }
                logger.debug("prefetchImages: screen='\(screenId)' — \(refs.images.count) image ref(s), \(urls.count) with URLs")
                for url in urls { urlsToWarm.insert(url) }
            } catch {
                logger.warning("prefetchImages: collectAssetReferences failed for '\(screenId)': \(error)")
            }
        }
        if urlsToWarm.isEmpty {
            logger.debug("prefetchImages: nothing to warm across \(screenIds.count) screen(s).")
            return
        }
        let started = Date()
        await Self.warmURLs(Array(urlsToWarm), logger: logger)
        let ms = Int(Date().timeIntervalSince(started) * 1000)
        logger.debug("prefetchImages: warmed \(urlsToWarm.count) URL(s) across \(screenIds.count) screen(s) in \(ms)ms.")
    }

    public func prefetchAllImages() async {
        do {
            try await ensureInfrastructureReady()
            let ids = try await discoverAllReachableScreenIds()
            await prefetchImages(forScreens: ids)
        } catch {
            context.logger.warning("prefetchAllImages: discovery failed — \(error)")
        }
    }

    /// Bounded-concurrency parallel warm of `URLCache.shared` via
    /// `URLSession.shared`. Mirrors the Cloud SDK's `prefetchRawURL` shape so
    /// hosts that move from local-bundle to cloud-delivery see the same
    /// caching behavior.
    private static func warmURLs(_ urls: [String], logger: A8Log) async {
        await withTaskGroup(of: Void.self) { group in
            let bound = 4
            var iter = urls.makeIterator()
            func enqueueNext() {
                guard let urlString = iter.next() else { return }
                group.addTask {
                    await Self.warmURL(urlString, logger: logger)
                }
            }
            for _ in 0..<min(bound, urls.count) { enqueueNext() }
            for await _ in group { enqueueNext() }
        }
    }

    private static func warmURL(_ urlString: String, logger: A8Log) async {
        guard let url = URL(string: urlString) else {
            logger.warning("prefetchImages: invalid URL '\(urlString)' — skipped.")
            return
        }
        guard url.scheme?.lowercased() == "https" else {
            logger.warning("prefetchImages: non-HTTPS URL '\(urlString)' — skipped.")
            return
        }
        let request = URLRequest(url: url, cachePolicy: .useProtocolCachePolicy)
        let started = Date()
        do {
            let (data, _) = try await URLSession.shared.data(for: request)
            let ms = Int(Date().timeIntervalSince(started) * 1000)
            // `URLCache.shared` only keeps responses with usable
            // Cache-Control / Expires headers. If `postCached` is false the
            // warm runs but the cache evicts immediately — surface that as
            // a one-time warning per URL so the cause is visible without
            // running at debug log level.
            let postCached = URLCache.shared.cachedResponse(for: request) != nil
            if postCached {
                logger.debug("prefetchImages: cached \(data.count)B in \(ms)ms — \(urlString)")
            } else {
                logger.warning("prefetchImages: URLCache.shared rejected '\(urlString)' (no usable Cache-Control / Expires). Image will re-download at render time.")
            }
        } catch {
            logger.warning("prefetchImages: URL warm failed '\(urlString)' — \(error)")
        }
    }

    public func discoverAllReachableScreenIds() async throws -> [String] {
        try await ensureInfrastructureReady()
        guard let app = self.app, let dataSource = self.dataSource else {
            throw Error.appInitFailed
        }
        // Reuse the diagnostic-side walker so prefetch coverage matches what
        // diagnostics treat as reachable.
        let walker = ScreenReferenceWalker(
            dataSource: dataSource,
            templateResolver: templateResolver
        )
        let (ids, _) = await walker.discoverAllScreens(app: app)
        return Array(ids)
    }

    /// Build a PostScript-name → `DSL.Model.Asset` lookup over the
    /// engine's currently-decoded style entities. Used by the collector
    /// to populate `FontReference.asset` when a screen references a font
    /// by `text.fontFamily` (or `font.family.displayName`) and there's a
    /// matching `Font.Family.Face` in the style sheet.
    ///
    /// Snapshotted at call time — subsequent style merges don't affect
    /// the returned closure's results.
    private func makeFontAssetResolver() -> @Sendable (String) -> DSL.Model.Asset? {
        var mutableIndex: [String: DSL.Model.Asset] = [:]
        for styleAny in self.styles.values {
            guard let entity: DSL.Model.Style.ConcreteEntity<DSL.Model.Style.Font> = styleAny.asConcreteEntity()
            else { continue }
            let family = entity.content.family
            for face in family.faces ?? [] {
                if mutableIndex[face.postScriptName] == nil {
                    mutableIndex[face.postScriptName] = face.asset
                }
            }
            // A Font without faces but with a top-level `family.asset` is still a
            // downloadable font file, keyed by displayName.
            let facesEmpty = (family.faces?.isEmpty ?? true)
            if facesEmpty,
               let asset = family.asset,
               mutableIndex[family.displayName] == nil {
                mutableIndex[family.displayName] = asset
            }
        }
        let index = mutableIndex
        return { postScriptName in index[postScriptName] }
    }
}

extension A8: ScreenLoaderProtocol {

    func loadScreen(id: String) async throws -> DSL.Model.Component.`Any` {
        guard let ds = dataSource else {
            throw Error.dataSourceDeallocated
        }

        let screenData = await followingScreen([try await ds.getScreen(screenId: id)])[0]

        guard String(data: screenData, encoding: .utf8) != nil else {
            throw Error.invalidUTF8("\(id).json")
        }

        if let cached = decodedScreens[id], cached.data == screenData {
            return cached.screen
        }
        do {
            let screen = try decodeComponent(screenData, as: DSL.Model.Component.`Any`.self)
            if decodedScreens.count >= 16 { decodedScreens.removeAll() }
            decodedScreens[id] = (screenData, screen)
            return screen
        } catch {
            throw Error.screenDecodeFailed(id: id, underlying: error)
        }
    }
}

// MARK: - Independent Screen Rendering

extension A8 {

    /// Render a screen independently, outside the normal app flow.
    func renderScreen(screenId: String, options: ScreenRenderOptions) async throws -> UIViewController {
        try await renderScreenInternal(screenId: screenId, options: options, fixedSafeAreaInsets: nil)
    }

    func renderScreen(screenId: String, options: ScreenRenderOptions,
                      fixedSafeAreaInsets: UIEdgeInsets) async throws -> UIViewController {
        try await renderScreenInternal(screenId: screenId, options: options,
                                       fixedSafeAreaInsets: fixedSafeAreaInsets)
    }

    private func renderScreenInternal(screenId: String, options: ScreenRenderOptions,
                                      fixedSafeAreaInsets: UIEdgeInsets?) async throws -> UIViewController {
        try await ensureInfrastructureReady()

        guard let appService else {
            throw Error.serviceNotAvailable
        }
        MaterialView.defaultImageFillLoader = appService

        let component = try await loadScreen(id: screenId)
        let analysis = try await performAnalysis(screenId: screenId)

        var finalParams = options.params ?? [:]

        // Resolve preview hints before the missing-param strategy runs, so preview-supplied
        // values are treated as provided and don't get overwritten by type defaults.
        if let entity: DSL.Model.Component.View.Entity = component.asConcreteEntity(),
           let variables = entity.content.variables {
            var resolvedPreviewNames: [String] = []
            for (name, definition) in variables {
                guard let preview = definition.preview, finalParams[name] == nil else { continue }

                if let literalValue = preview.value {
                    finalParams[name] = literalValue.value
                    resolvedPreviewNames.append(name)
                } else if let sourceId = preview.source {
                    guard let ds = dataSource else {
                        context.logger.error("Screen '\(screenId)': preview for '\(name)' requires datasource '\(sourceId)' but no dataSource is registered on App8. Variable '\(name)' will have no value.")
                        continue
                    }
                    let index = preview.index ?? 0
                    do {
                        context.logger.debug("Screen '\(screenId)': loading preview datasource '\(sourceId)' for '\(name)' (index \(index))")
                        let data = try await ds.getDatasource(screenId: screenId, datasourceId: sourceId)
                        let datasource = try self.decoder.decode(DatasourceDefinition.self, from: data)
                        guard let array = datasource.rawData as? [Any] else {
                            context.logger.error("Screen '\(screenId)': preview datasource '\(sourceId)' for '\(name)' is not an array — check datasource format. Variable '\(name)' will have no value.")
                            continue
                        }
                        guard index < array.count else {
                            context.logger.error("Screen '\(screenId)': preview datasource '\(sourceId)' for '\(name)' has \(array.count) item(s) but index \(index) was requested. Variable '\(name)' will have no value.")
                            continue
                        }
                        finalParams[name] = array[index]
                        resolvedPreviewNames.append(name)
                    } catch {
                        context.logger.error("Screen '\(screenId)': failed to load preview datasource '\(sourceId)' for '\(name)': \(error). Variable '\(name)' will have no value.")
                    }
                }
            }
            if !resolvedPreviewNames.isEmpty {
                context.logger.debug("Screen '\(screenId)': resolved \(resolvedPreviewNames.count) preview param(s): \(resolvedPreviewNames.sorted().joined(separator: ", "))")
            }
        }

        // App-scope variables aren't params: defaulting one here would shadow it.
        let appVariables = Set(app?.variables?.keys.map { $0 } ?? [])
        let missingParams = analysis.requiredParams.filter {
            !finalParams.keys.contains($0.name) && !appVariables.contains($0.name)
        }

        if !missingParams.isEmpty {
            switch options.missingParamStrategy {
            case .strict:
                throw Error.missingRequiredParams(missingParams.map(\.name))

            case .typeDefaults:
                for param in missingParams {
                    let type = VariableType(rawValue: param.inferredType ?? "string") ?? .string
                    finalParams[param.name] = type.defaultValue()
                }

            case .deriveSample:
                guard let ds = dataSource else {
                    throw Error.dataSourceDeallocated
                }
                let deriver = SampleDataDeriver(dataSource: ds, templateResolver: templateResolver)
                let sampleData = await deriver.deriveSampleData(
                    forScreen: screenId,
                    requiredParams: missingParams
                )
                for (name, value) in sampleData {
                    if finalParams[name] == nil {
                        finalParams[name] = value
                    }
                }
                let stillMissing = missingParams.filter { finalParams[$0.name] == nil }
                for param in stillMissing {
                    let type = VariableType(rawValue: param.inferredType ?? "string") ?? .string
                    finalParams[param.name] = type.defaultValue()
                }
            }
        }

        return await appService.renderScreen(
            component,
            screenId: screenId,
            params: finalParams.isEmpty ? nil : finalParams,
            fixedSafeAreaInsets: fixedSafeAreaInsets
        )
    }

    func screenshotScreen(screenId: String, options: ScreenRenderOptions) async throws -> UIImage {
        let viewController = try await renderScreen(screenId: screenId, options: options)
        // A snapshot is not "on screen": its native components stay invisible.
        (viewController as? ScreenViewController)?.rendersOffscreen = true

        let size = options.size ?? CGSize(width: 390, height: 844)

        // Offscreen window needed for blur/vibrancy to render.
        let window = UIWindow(frame: CGRect(origin: .zero, size: size))
        window.rootViewController = viewController
        window.isHidden = false
        window.makeKeyAndVisible()

        viewController.view.setNeedsLayout()
        viewController.view.layoutIfNeeded()

        let renderer = UIGraphicsImageRenderer(size: size)
        let image = renderer.image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }

        window.isHidden = true
        window.rootViewController = nil

        return image
    }

    /// Analyze a screen's variable dependencies.
    func analyzeScreen(screenId: String) async throws -> ScreenAnalysis {
        try await ensureInfrastructureReady()
        return try await performAnalysis(screenId: screenId)
    }

    func getAllScreenManifest() async throws -> [ScreenManifestEntry] {
        try await ensureInfrastructureReady()

        guard let ds = dataSource else {
            throw Error.dataSourceDeallocated
        }

        guard let screenIds = try await ds.getAllScreenIds() else {
            return []
        }

        var entries: [ScreenManifestEntry] = []
        for screenId in screenIds {
            do {
                let analysis = try await performAnalysis(screenId: screenId)
                entries.append(ScreenManifestEntry(screenId: screenId, analysis: analysis))
            } catch {
                context.logger.warning("Failed to analyze screen '\(screenId)': \(error)")
            }
        }

        return entries
    }

    // MARK: - Private Analysis

    /// Perform static analysis on a screen by loading its raw JSON and running the analyzer.
    private func performAnalysis(screenId: String) async throws -> ScreenAnalysis {
        guard let ds = dataSource else {
            throw Error.dataSourceDeallocated
        }

        let screenData: Data
        do {
            screenData = await followingScreen([try await ds.getScreen(screenId: screenId)])[0]
        } catch {
            throw Error.screenNotFound(screenId)
        }

        // Preprocess templates so expressions inside expanded templates are found.
        let processedData = (try? TemplatePreprocessor.prepareScreen(screenData, resolver: templateResolver)) ?? screenData

        let analyzer = ScreenAnalyzer()
        return analyzer.analyze(screenData: processedData, screenId: screenId)
    }
}
