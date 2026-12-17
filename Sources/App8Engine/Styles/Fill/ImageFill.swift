import UIKit

extension DSL.Model.Style {

    /// `fill.image`: a picture as a material layer (styles.md, Image Fill).
    /// The source has the names of the `image` component (`url`, `asset`,
    /// `name`, `type`); `contentMode` those of `ContentMode`.
    struct ImageFill: Decodable, Sendable, Equatable {
        enum Source: Sendable, Equatable {
            /// A local asset name: the app's asset map, then an image compiled into the host app.
            case asset(String)
            /// A URL, or a file of the bundle's assets when it is not absolute; `id` is the asset id.
            case remote(id: String?, name: String?, url: String?)
        }

        let source: Source
        let contentMode: View.ContentMode

        init(source: Source, contentMode: View.ContentMode = .scaleAspectFill) {
            self.source = source
            self.contentMode = contentMode
        }

        private enum CodingKeys: String, CodingKey { case contentMode }

        init(from decoder: any Decoder) throws {
            let properties = try DSL.Model.Component.Image.Properties(from: decoder)
            switch properties.model {
            case .asset(let asset):
                source = .asset(asset.name)
            case .remoteAsset(let asset):
                source = .remote(id: asset.id, name: asset.name, url: asset.url)
            case .none:
                throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "image fill without url, asset or name"))
            }
            let c = try decoder.container(keyedBy: CodingKeys.self)
            contentMode = (try? c.decodeIfPresent(View.ContentMode.self, forKey: .contentMode)) ?? .scaleAspectFill
        }

        /// The key the loaded picture is cached and compared by.
        var key: String {
            switch source {
            case .asset(let name): return "asset:" + name
            case .remote(let id, let name, let url): return "remote:\(id ?? "")|\(name ?? "")|\(url ?? "")"
            }
        }
    }
}

/// Loads the picture of an image fill. `App8Service` is the engine's loader:
/// the host's data source first (`getAsset`), then a compiled image or the URL.
@MainActor
protocol ImageFillLoading: AnyObject {
    func loadImageFill(_ fill: DSL.Model.Style.ImageFill) async -> UIImage?
}

extension App8Service: ImageFillLoading {

    func loadImageFill(_ fill: DSL.Model.Style.ImageFill) async -> UIImage? {
        switch fill.source {
        case .asset(let name):
            guard !name.isEmpty else { return nil }
            if let data = try? await dataSource.getAsset(assetId: nil, assetName: name),
               let image = await ImageLoader.decodeForDisplay(data: data, name: name) {
                return image
            }
            return UIImage(named: name)
        case .remote(let id, let name, let url):
            let relative = url.flatMap { $0.contains("://") || $0.hasPrefix("data:") ? nil : $0 }
            let assetName = name ?? relative
            let effectiveURL = (relative == nil ? url : nil)
                ?? (name.flatMap { $0.hasPrefix("http://") || $0.hasPrefix("https://") ? $0 : nil })
            if let data = try? await dataSource.getAsset(assetId: id, assetName: assetName),
               let image = await ImageLoader.decodeForDisplay(data: data, name: assetName) {
                return image
            }
            if let effectiveURL { return await imageLoader.loadImage(urlString: effectiveURL) }
            return nil
        }
    }
}

/// The layer of an image fill. Draws nothing until its picture is loaded,
/// clipped to its bounds (and the material's corner).
final class ImageFillLayer: CALayer {

    private(set) var fill: DSL.Model.Style.ImageFill
    /// The key of the picture shown (nil: none yet).
    private(set) var loadedKey: String?
    private var loadTask: Task<Void, Never>?

    init(fill: DSL.Model.Style.ImageFill) {
        self.fill = fill
        super.init()
        masksToBounds = true
        contentsGravity = Self.gravity(for: fill.contentMode)
    }

    override init(layer: Any) {
        let other = layer as? ImageFillLayer
        fill = other?.fill ?? .init(source: .asset(""))
        loadedKey = other?.loadedKey
        super.init(layer: layer)
    }

    required init?(coder: NSCoder) { nil }

    deinit { loadTask?.cancel() }

    /// Always clipped: an aspect-fill picture never spills out of the layer,
    /// also where a corner style without a radius turns clipping off.
    override var masksToBounds: Bool {
        get { true }
        set { super.masksToBounds = true }
    }

    /// Shows `fill`, loading its picture with `loader` unless it is already shown.
    @MainActor
    func update(fill: DSL.Model.Style.ImageFill, loader: ImageFillLoading?) {
        let sourceChanged = fill.key != self.fill.key
        self.fill = fill
        contentsGravity = Self.gravity(for: fill.contentMode)
        guard sourceChanged || (loadedKey == nil && loadTask == nil) else { return }
        if sourceChanged {
            contents = nil
            loadedKey = nil
        }
        loadTask?.cancel()
        guard let loader else { loadTask = nil; return }
        let key = fill.key
        loadTask = Task { @MainActor [weak self, weak loader] in
            let image = await loader?.loadImageFill(fill)
            guard let self, !Task.isCancelled, self.fill.key == key else { return }
            self.loadTask = nil
            guard let image else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            self.contents = image.cgImage
            self.contentsScale = image.scale
            CATransaction.commit()
            self.loadedKey = key
        }
    }

    /// `contentsGravity` for a content mode. A layer's y axis points down on
    /// iOS (geometry flipped), so `top` is `kCAGravityBottom`'s mirror: UIKit
    /// views' layers use `.top` for the top edge.
    static func gravity(for mode: DSL.Model.Style.View.ContentMode) -> CALayerContentsGravity {
        switch mode {
        case .scaleToFill: return .resize
        case .scaleAspectFit: return .resizeAspect
        case .scaleAspectFill, .redraw: return .resizeAspectFill
        case .center: return .center
        case .top: return .bottom
        case .bottom: return .top
        case .left: return .left
        case .right: return .right
        case .topLeft: return .bottomLeft
        case .topRight: return .bottomRight
        case .bottomLeft: return .topLeft
        case .bottomRight: return .topRight
        }
    }
}
