import UIKit
import Combine

class CImageView: App8BaseView<DSL.Model.Component.Image.C>, CViewProtocol {

    private var viewModel: CImageViewModel?
    var layoutModeId: String? { viewModel?.componentPath.split(separator: ".").last.map(String.init) }
    var layoutModeContext: App8LayoutMode? { viewModel?.service.context.layoutMode }
    weak var materialView: MaterialView?
    let contentView = UIView()
    private let imageView = FocusImageView()

    override var intrinsicContentSource: UIView? { imageView }

    private var variablesCancellable: AnyCancellable?
    /// Observer that clears a shown stored photo when it is deleted (photos.md).
    private var photoDeletion: NSObjectProtocol? {
        didSet { oldValue.map(NotificationCenter.default.removeObserver) }
    }

    override func setup() {
        super.setup()
        
        addSubview(contentView)
        contentView.cMakeEqualToSuperview()
        
        contentView.addSubview(imageView)
        imageView.cMakeEqualToSuperview()
    }
    
    func configure(viewModel: CImageViewModel, superview: UIView? = nil, animated: Bool = true) {
        self.viewModel = viewModel
        guard let superview = superview ?? self.superview else {
            return
        }
        bindLayout(viewModel.layout, in: superview, viewRegistry: viewModel.service.componentRegistry.viewRegistry, parentComponentPath: viewModel.parentPath, keyboardService: viewModel.service.context.keyboardService, animated: animated)
        bindStyle(viewModel.style, animation: viewModel.animation)
        bindVariables(viewModel: viewModel)
        configureContent(viewModel: viewModel, animated: animated)
    }

    /// Subscribe to "item" variable changes and reparent signals ("") —
    /// re-resolves image URL when cell data changes.
    /// Filters out unrelated variable changes (e.g. scroll offset) that would trigger
    /// expensive resolvePropertyToString calls on every scroll frame for no reason.
    private func bindVariables(viewModel: CImageViewModel) {
        variablesCancellable?.cancel()
        // React to the variables the image's own expressions read, plus `item`
        // and reparent signals ("") for reused cells.
        var expressions: [String?] = []
        switch viewModel.component.properties.model {
        case .remoteAsset(let asset): expressions = [asset.url, asset.name]
        case .asset(let asset): expressions = [asset.name]
        default: break
        }
        expressions += viewModel.component.properties.focus?.expressions ?? []
        let deps = ExpressionDependencies.names(in: expressions)
        variablesCancellable = viewModel.variablesChanged
            .filter { name in name == "item" || name.isEmpty || deps?.contains(name) ?? true }
            .prepend("")
            .sink { [weak self] _ in
                guard let self, let vm = self.viewModel else { return }
                self.applyFocus(viewModel: vm)
                self.applyImageContent(viewModel: vm, animated: false)
            }
    }

    override func applyStyle(
        _ style: Content.Style?,
        animated: Bool = true,
        duration: TimeInterval = 0.25,
        options: UIView.AnimationOptions = [.curveEaseInOut],
        useSpring: Bool = false
    ) {
        super.applyStyle(style, animated: animated, duration: duration, options: options, useSpring: useSpring)
        applyBaseStyle(style, animated: animated, duration: duration, options: options, useSpring: useSpring)
        imageView.clipsToBounds = true

        guard !(viewModel?.service.context.layoutMode.isEnabled == true) else {
            imageView.image = nil
            return
        }

        imageView.contentMode = style?.contentMode?.ui ?? .scaleAspectFill
        imageView.tintColor = style?.tintColor?.ui

        // Corner radius: direct corner takes precedence over the material's corner.
        // Register the corner so a `fraction` radius is re-resolved on resize.
        if let corner = style?.corner {
            imageView.layer.apply(cornerStyle: corner)
            trackRelativeCorner(corner, on: imageView.layer)
        } else if let material = style?.material,
                  let cornerStyle = MaterialView.cornerStyle(inMaterial: material) {
            imageView.layer.apply(cornerStyle: cornerStyle.content)
            trackRelativeCorner(cornerStyle.content, on: imageView.layer)
        } else {
            imageView.layer.cornerRadius = 0
            trackRelativeCorner(.none, on: imageView.layer)
        }
    }
    
    /// Tracks rendered children by component id → (view, type name) for diffing during reuse
    private var trackedChildren: [String: (view: UIView, typeName: String)] = [:]

    /// Last loaded image key to skip redundant loads on reuse
    private var lastLoadedImageKey: String?
    /// The image source this view shows or is loading (URL, asset name or photo reference); nil without one. Read by
    /// the native zoom to tell whether a destination photo is the same picture as its source.
    var shownImageKey: String? { lastLoadedImageKey }

    // TODO: take 'animated' flag into account
    private func configureContent(viewModel: CImageViewModel, animated: Bool = false) {
        if viewModel.service.context.layoutMode.isEnabled {
            imageView.image = nil
            viewModel.component.children.forEach { c in
                viewModel.service.renderComponent(c, superview: contentView, parentPath: viewModel.componentPath, parentVariableStore: viewModel.variableStore)
            }
            return
        }

        applyImageContent(viewModel: viewModel, animated: animated)
        updateChildren(viewModel: viewModel, animated: animated)
    }

    /// `properties.focus` (image.md, Focus), resolved in the image's scope.
    private func applyFocus(viewModel: CImageViewModel) {
        guard let focus = viewModel.component.properties.focus else {
            imageView.focus = nil
            return
        }
        func resolve(_ raw: AnyCodableValue?) -> CGFloat {
            guard let value = raw?.value else { return 0.5 }
            if let expression = value as? String { return ImageFocus.coordinate(viewModel.resolveProperty(expression)) }
            return ImageFocus.coordinate(value)
        }
        imageView.focus = CGPoint(x: resolve(focus.x), y: resolve(focus.y))
    }

    private func applyImageContent(viewModel: CImageViewModel, animated: Bool) {
        let props = viewModel.component.properties
        switch props.model {
        case .asset(let asset):
            // The name is an expression like any text (`{{item.image}}` in a
            // collection cell): resolve it before looking the asset up.
            let name = asset.name.contains("{{") ? viewModel.resolvePropertyToString(asset.name) : asset.name
            guard lastLoadedImageKey != name else { return }
            lastLoadedImageKey = name
            guard !name.isEmpty else {
                imageView.image = nil
                return
            }
            // A local asset name resolves (image.md, Image source): 1. in the
            // app's asset map, through the host data source (the bundle's
            // assets), 2. as an image compiled into the host app, 3. nothing.
            // The compiled image (if any) shows at once; the data source's
            // replaces it when it has one.
            let renderingMode = viewModel.currentStyle?.renderingMode?.ui ?? .automatic
            imageView.image = UIImage(named: name)?.withRenderingMode(renderingMode)
            let dataSource = viewModel.service.dataSource
            Task { [weak self] in
                guard let data = try? await dataSource.getAsset(assetId: nil, assetName: name),
                      let decoded = await ImageLoader.decodeForDisplay(data: data) else { return }
                await MainActor.run {
                    guard let self, self.lastLoadedImageKey == name else { return }
                    self.imageView.image = decoded.withRenderingMode(renderingMode)
                }
            }

        case .remoteAsset(let remoteAsset):
            let resolvedUrl: String?
            if let url = remoteAsset.url {
                let resolved = viewModel.resolvePropertyToString(url)
                resolvedUrl = resolved.isEmpty ? nil : resolved
            } else {
                resolvedUrl = nil
            }
            // A `url` that is not an absolute URL names a file in the bundle's
            // assets (image.md, Image source): it goes to the data source by name.
            let relativeUrl = resolvedUrl.flatMap { $0.contains("://") || $0.hasPrefix("data:") ? nil : $0 }
            let resolvedName: String?
            if let name = remoteAsset.name {
                resolvedName = viewModel.resolvePropertyToString(name)
            } else {
                resolvedName = relativeUrl
            }
            // Effective URL: explicit absolute url field, or name if it looks like a URL.
            let effectiveUrl = (relativeUrl == nil ? resolvedUrl : nil)
                ?? (resolvedName.flatMap { $0.hasPrefix("http://") || $0.hasPrefix("https://") ? $0 : nil })

            let imageKey = effectiveUrl ?? resolvedName ?? remoteAsset.id
            guard lastLoadedImageKey != imageKey else { return }
            lastLoadedImageKey = imageKey

            // A `photo://` reference (photos.md): the stored photo, or nothing.
            if let id = PhotoStore.photoId(resolvedUrl) ?? PhotoStore.photoId(resolvedName) {
                showStoredPhoto(id: id, appId: viewModel.service.context.persistenceId, key: imageKey)
                return
            }

            // An image already decoded in memory (the card this screen was
            // opened from, say) shows at once; the load below still runs and
            // lets the data source replace it.
            imageView.image = effectiveUrl.flatMap { viewModel.service.imageLoader.cachedImage(urlString: $0) }
            // Prefer the data source: it owns prefetched assets and resolves
            // them by id/name from a cache the host app populates. Only fall
            // back to URL when the asset isn't in the data source — typically
            // because the DSL hard-codes an external URL.
            let dataSource = viewModel.service.dataSource
            let loader = viewModel.service.imageLoader
            let assetId = remoteAsset.id
            Task { [weak self] in
                if let imageData = try? await dataSource.getAsset(assetId: assetId, assetName: resolvedName),
                   let decoded = await ImageLoader.decodeForDisplay(data: imageData) {
                    await MainActor.run { self?.imageView.image = decoded }
                    return
                }
                if let effectiveUrl,
                   let decoded = await loader.loadImage(urlString: effectiveUrl) {
                    await MainActor.run { self?.imageView.image = decoded }
                }
            }

        case .none:
            guard lastLoadedImageKey != nil else { return }
            lastLoadedImageKey = nil
            imageView.image = nil
        }
    }

    /// Shows a stored photo; clears it when the photo is deleted.
    private func showStoredPhoto(id: String, appId: String, key: String?) {
        imageView.image = PhotoStore.cachedImage(appId: appId, id: id)
        photoDeletion = NotificationCenter.default.addObserver(forName: .app8PhotoDeleted, object: nil, queue: .main) { [weak self] note in
            let info = note.userInfo
            guard info == nil || (info?["appId"] as? String == appId && info?["id"] as? String == id) else { return }
            MainActor.assumeIsolated {
                guard let self, self.lastLoadedImageKey == key else { return }
                self.imageView.image = nil
                self.lastLoadedImageKey = nil
            }
        }
        guard imageView.image == nil else { return }
        Task { [weak self] in
            let image = await PhotoStore.loadImage(appId: appId, id: id)
            guard let self, self.lastLoadedImageKey == key else { return }
            self.imageView.image = image
        }
    }

    private func updateChildren(viewModel: CImageViewModel, animated: Bool) {
        let newChildren = viewModel.component.children

        // Remove children that are gone or whose type changed.
        var toRemove: [String] = []
        for (id, tracked) in trackedChildren {
            if let newChild = newChildren.first(where: { $0.id == id }) {
                if typeName(for: newChild.type) != tracked.typeName {
                    toRemove.append(id)
                }
            } else {
                toRemove.append(id)
            }
        }
        for id in toRemove {
            if let tracked = trackedChildren.removeValue(forKey: id) {
                tracked.view.removeFromSuperview()
            }
        }

        for child in newChildren {
            if let tracked = trackedChildren[child.id] {
                if typeName(for: child.type) == tracked.typeName,
                   let updatable = tracked.view as? StreamingUpdatable {
                    let childPath = viewModel.componentPath + "." + child.id
                    updatable.streamingUpdate(
                        component: child, service: viewModel.service,
                        parentVariableStore: viewModel.variableStore,
                        componentPath: childPath, animated: animated
                    )
                }
                continue
            }
            let result = viewModel.service.renderComponent(
                child, superview: contentView,
                parentPath: viewModel.componentPath,
                parentVariableStore: viewModel.variableStore
            )
            trackedChildren[child.id] = (result.view, typeName(for: result.type))
        }
    }

    private func typeName(for ctype: DSL.Model.Component.CType) -> String {
        switch ctype {
        case .key(let key): return key.rawValue
        case .custom(let name): return name
        }
    }
}

// MARK: - StreamingUpdatable

extension CImageView: StreamingUpdatable {

    @discardableResult
    func streamingUpdate(
        component: DSL.Model.Component.`Any`,
        service: ComponentService,
        parentVariableStore: VariableStoreProtocol,
        componentPath: String,
        animated: Bool
    ) -> ComponentViewModelAbstract? {
        guard let entity = component.asEntity(),
              let vm = CImageViewModel(
                  component: entity,
                  service: service,
                  componentPath: componentPath,
                  parentVariableStore: parentVariableStore
              ) else { return nil }

        self.viewModel = vm
        bindStyle(vm.style, animation: vm.animation)
        bindVariables(viewModel: vm)
        configureContent(viewModel: vm, animated: animated)
        return vm
    }
}

// MARK: - ContextMenuHost

extension CImageView: ContextMenuHost {
    var contextMenuViewModel: ComponentViewModelAbstract? { viewModel }
}

// MARK: - Focus

/// An image view that, with a `focus` and `scaleAspectFill`, shows the part
/// of the image the focus keeps in view (image.md, Focus): the layer's
/// `contentsRect` is the visible part, so corners, borders and clipping stay
/// the view's own. Without a focus, or for other content modes, it is a plain
/// `UIImageView`.
final class FocusImageView: UIImageView {

    /// 0…1 of the image, top-left origin; nil: no focus (centred).
    var focus: CGPoint? {
        didSet {
            guard focus != oldValue else { return }
            // Set again: an image shown before the focus is made upright.
            if oldValue == nil, let image { self.image = image }
            applyFocus()
        }
    }

    /// `contentsRect` is in the bitmap's own pixels, so with a focus an image
    /// with an EXIF orientation (a camera JPEG) is drawn upright first.
    override var image: UIImage? {
        get { super.image }
        set {
            super.image = focus == nil ? newValue : newValue.map(Self.upright)
            applyFocus()
        }
    }

    static func upright(_ image: UIImage) -> UIImage {
        guard image.imageOrientation != .up, !image.isSymbolImage else { return image }
        let format = UIGraphicsImageRendererFormat()
        format.scale = image.scale
        return UIGraphicsImageRenderer(size: image.size, format: format)
            .image { _ in image.draw(at: .zero) }
            .withRenderingMode(image.renderingMode)
    }

    override var contentMode: UIView.ContentMode {
        didSet { if contentMode != oldValue { applyFocus() } }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        applyFocus()
    }

    /// The `contentsRect` in use (unit rect), for tests.
    var focusContentsRect: CGRect { layer.contentsRect }

    private func applyFocus() {
        var rect = CGRect(x: 0, y: 0, width: 1, height: 1)
        if let focus, contentMode == .scaleAspectFill, let image, !image.isSymbolImage,
           image.resizingMode == .tile, image.capInsets == .zero,
           let visible = ImageFocus.visibleRect(imageSize: image.size, bounds: bounds.size, focus: focus) {
            rect = visible
        }
        guard layer.contentsRect != rect else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.contentsRect = rect
        CATransaction.commit()
    }
}

