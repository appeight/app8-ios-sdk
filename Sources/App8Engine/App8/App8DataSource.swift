import Foundation

// MARK: - Data Source (Public protocol)

public protocol App8DataSource: AnyObject, Sendable {
    func getApp() async throws -> Data
    func getStyles() async throws -> [Data]
    func getComponents() async throws -> [Data]
    func getScreen(screenId: String) async throws -> Data
    func getComponent(componentId: String) async throws -> Data
    func getAsset(assetId: String?, assetName: String?) async throws -> Data?
    /// Load a datasource file for a screen
    /// - Parameters:
    ///   - screenId: The screen that references this datasource
    ///   - datasourceId: The datasource path (e.g., "datasources/listings")
    func getDatasource(screenId: String, datasourceId: String) async throws -> Data

    /// Fetches a datasource again for the DSL `reloadDatasource` action. A
    /// data source that caches must bypass or refresh its cache here: the
    /// action asks for fresh data. `screenId` is empty for app variables.
    /// Default: `getDatasource(screenId:datasourceId:)`.
    func reloadDatasource(screenId: String, datasourceId: String) async throws -> Data

    /// Returns all available screen IDs if the datasource supports enumeration.
    /// Used for orphan screen detection in diagnostics.
    func getAllScreenIds() async throws -> [String]?

    /// Stream new screen definitions over time (structural updates).
    /// Return nil to opt out of screen streaming for the given screen.
    func streamScreen(screenId: String) -> AsyncStream<Data>?

    /// Stream variable-only updates for a specific datasource (fast path, no re-render).
    /// - Parameters:
    ///   - screenId: The screen that owns the variable
    ///   - datasourceId: The datasource path referenced by the variable's `source` field
    ///   - componentPath: Optional component path for component-scoped variables
    func streamDatasource(screenId: String, datasourceId: String, componentPath: String?) -> AsyncStream<Data>?

    /// Optionally returns a stream of style primitive updates (JSON array of style entities).
    /// Return nil if this data source does not support style streaming.
    func streamStyles() -> AsyncStream<Data>?

    /// JSON-encoded `TranslationStore.Bundle`
    /// (`{ defaultLocale, locales: { [locale]: {key: value} } }`), loaded once
    /// at boot. Default impl returns an empty bundle so pre-i18n data sources
    /// keep working unchanged.
    func getTranslations() async throws -> Data

    /// Called before every DSL `request` action is sent. Return the request
    /// to send — add credentials, rewrite the host, or return it unchanged.
    /// Throwing rejects the request: the action's `onError` runs with
    /// `response.status == 0`. The engine itself adds no auth.
    func prepareRequest(_ request: URLRequest) async throws -> URLRequest

    /// The identity of the app this data source serves, when the host knows
    /// it (a server id, a share code). Names the storage of persisted
    /// variables and stored photos, ahead of `app.json`'s `id`, `bundleId`
    /// and `title`. Set it when one host opens several apps, so their
    /// persisted state stays apart; keep it stable across launches.
    /// Default: `nil` (the app's own fields decide).
    var persistenceId: String? { get }
}

// MARK: - Default implementations for optional methods

extension App8DataSource {
    /// Default implementation throws notImplemented error
    public func getDatasource(screenId: String, datasourceId: String) async throws -> Data {
        throw DatasourceError.notImplemented
    }

    /// Default: the regular fetch (data sources without a cache are always fresh).
    public func reloadDatasource(screenId: String, datasourceId: String) async throws -> Data {
        try await getDatasource(screenId: screenId, datasourceId: datasourceId)
    }

    /// Default implementation returns nil (enumeration not supported)
    public func getAllScreenIds() async throws -> [String]? {
        return nil
    }

    /// Default implementation returns nil (screen streaming not supported)
    public func streamScreen(screenId: String) -> AsyncStream<Data>? {
        return nil
    }

    /// Default implementation returns nil (datasource streaming not supported)
    public func streamDatasource(screenId: String, datasourceId: String, componentPath: String?) -> AsyncStream<Data>? {
        return nil
    }

    /// Default implementation returns nil (style streaming not supported)
    public func streamStyles() -> AsyncStream<Data>? {
        return nil
    }

    public func getTranslations() async throws -> Data {
        return Data(#"{"defaultLocale":"en","locales":{}}"#.utf8)
    }

    /// Default: send the request unchanged.
    public func prepareRequest(_ request: URLRequest) async throws -> URLRequest {
        request
    }

    /// Default: no host identity.
    public var persistenceId: String? { nil }
}

// MARK: - Data Sources (Internal protocols)

extension A8 {

    protocol DataSourceHolder {
        var dataSource: DataSourceProtocol { get }
    }

    protocol DataSourceProtocol: Sendable {
        func getApp() async throws -> Data
        func getStyles() async throws -> [Data]
        func getComponents() async throws -> [Data]
        func getScreen(screenId: String) async throws -> Data
        func getComponent(componentId: String) async throws -> Data
        func getAsset(assetId: String?, assetName: String?) async throws -> Data?
        func getDatasource(screenId: String, datasourceId: String) async throws -> Data
        func reloadDatasource(screenId: String, datasourceId: String) async throws -> Data
        func getAllScreenIds() async throws -> [String]?
        func streamScreen(screenId: String) -> AsyncStream<Data>?
        func streamDatasource(screenId: String, datasourceId: String, componentPath: String?) -> AsyncStream<Data>?
        func streamStyles() -> AsyncStream<Data>?
        func getTranslations() async throws -> Data
        func prepareRequest(_ request: URLRequest) async throws -> URLRequest
    }

    class DataSource: @unchecked Sendable, DataSourceProtocol {

        /// Strong reference for async operation safety.
        private let ds: App8DataSource

        /// Works out numbers that follow the screen's size (`ScreenNumbers`) in every document handed on. Set once, before the first load.
        var prepareDocument: (@MainActor (Data) -> Data)?

        private func prepared(_ data: Data) async -> Data {
            await MainActor.run { prepareDocument?(data) ?? data }
        }

        private func prepared(_ documents: [Data]) async -> [Data] {
            await MainActor.run { documents.map { prepareDocument?($0) ?? $0 } }
        }

        private func prepared(_ stream: AsyncStream<Data>?) -> AsyncStream<Data>? {
            guard let stream else { return nil }
            return AsyncStream { continuation in
                let task = Task {
                    for await data in stream { continuation.yield(await prepared(data)) }
                    continuation.finish()
                }
                continuation.onTermination = { _ in task.cancel() }
            }
        }

        init(publicDataSource: App8DataSource) {
            ds = publicDataSource
        }
        
        func getApp() async throws -> Data {
            try await ds.getApp()
        }

        func getStyles() async throws -> [Data] {
            await prepared(try await ds.getStyles())
        }

        func getComponents() async throws -> [Data] {
            await prepared(try await ds.getComponents())
        }

        func getScreen(screenId: String) async throws -> Data {
            await prepared(try await ds.getScreen(screenId: screenId))
        }

        func getComponent(componentId: String) async throws -> Data {
            await prepared(try await ds.getComponent(componentId: componentId))
        }

        func getAsset(assetId: String?, assetName: String?) async throws -> Data? {
            try await ds.getAsset(assetId: assetId, assetName: assetName)
        }

        func getDatasource(screenId: String, datasourceId: String) async throws -> Data {
            try await ds.getDatasource(screenId: screenId, datasourceId: datasourceId)
        }

        func reloadDatasource(screenId: String, datasourceId: String) async throws -> Data {
            try await ds.reloadDatasource(screenId: screenId, datasourceId: datasourceId)
        }

        func getAllScreenIds() async throws -> [String]? {
            try await ds.getAllScreenIds()
        }

        func streamScreen(screenId: String) -> AsyncStream<Data>? {
            prepared(ds.streamScreen(screenId: screenId))
        }

        func streamDatasource(screenId: String, datasourceId: String, componentPath: String?) -> AsyncStream<Data>? {
            ds.streamDatasource(screenId: screenId, datasourceId: datasourceId, componentPath: componentPath)
        }

        func streamStyles() -> AsyncStream<Data>? {
            prepared(ds.streamStyles())
        }

        func getTranslations() async throws -> Data {
            try await ds.getTranslations()
        }

        func prepareRequest(_ request: URLRequest) async throws -> URLRequest {
            try await ds.prepareRequest(request)
        }
    }
}

/// Mirrors the public-protocol default so internal mocks that pre-date i18n
/// keep compiling.
extension A8.DataSourceProtocol {
    func reloadDatasource(screenId: String, datasourceId: String) async throws -> Data {
        try await getDatasource(screenId: screenId, datasourceId: datasourceId)
    }

    func getTranslations() async throws -> Data {
        return Data(#"{"defaultLocale":"en","locales":{}}"#.utf8)
    }

    func prepareRequest(_ request: URLRequest) async throws -> URLRequest {
        request
    }
}

// MARK: Granular DataSource definitions

extension A8.DataSource {

    protocol AssetSource: AnyObject, Sendable {
        func getAsset(asset: DSL.Model.Asset) async throws -> Data?
    }
}

extension A8.DataSource: A8.DataSource.AssetSource {

    func getAsset(asset: DSL.Model.Asset) async throws -> Data? {
        return try await getAsset(assetId: asset.id, assetName: asset.name)
    }
}
