import UIKit

@MainActor
final class CCollectionCell: UICollectionViewCell {

    static let reuseId = "CCollectionCell"

    private weak var renderedView: UIView?
    private weak var currentViewModel: ComponentViewModelAbstract?

    /// The root variable store of the view's internal VM tree.
    /// Used for fast reparenting: swapping the parent store triggers reactive
    /// updates in all child views (labels via propertiesWithVariables, images/icons
    /// via variablesChanged subscriptions) without recreating any VMs.
    private var rootViewVariableStore: ScopedVariableStore?

    /// Whether this cell should self-size its width (horizontal collections with estimatedItemWidth)
    var selfSizesWidth = false
    /// The cell's height comes from its content (a vertical, grid, flow or
    /// masonry collection without a fixed item height): a collection inside
    /// with no height of its own sizes to its content, as in a vertical scroll
    /// view (collections.md, "Nested Collections"). Set before `configure`.
    var heightFollowsContent = false

    /// A page of a full-page list: the safe area it has at rest. Set before
    /// `configure`; nil in every other cell.
    var pageInsets: UIEdgeInsets? {
        didSet {
            guard oldValue != pageInsets, let insets = pageInsets ?? (oldValue == nil ? nil : .zero) else { return }
            pageSafeArea.insets = insets
        }
    }
    /// The page's safe area as a layout guide of the content view.
    private(set) lazy var pageSafeArea = PageSafeArea(in: contentView)

    /// `flow` collections: the cell hugs its content's width and height,
    /// its width capped at the line width (collections.md, "Flow").
    struct FlowSizing {
        /// The line's width (nil before the collection has a width).
        let lineWidth: () -> CGFloat?
        /// `itemHeight`: the height is fixed, only the width self-sizes.
        let fixedHeight: CGFloat?
    }
    var flowSizing: FlowSizing?

    /// Self-sizing rows (grid sections, and vertical sections of a mixed
    /// layout as rows of one): given this cell's index path and natural
    /// height, the height of its row (the tallest natural height among the
    /// row's items), and the collection caches the height by item identity.
    /// Nil elsewhere. The compositional layout's horizontal
    /// `.estimated` group already makes the row as tall as its tallest item but
    /// leaves the shorter items at their own height; this stretches them.
    /// Arguments: index path, natural height, width.
    var gridRowHeight: ((IndexPath, CGFloat, CGFloat) -> CGFloat)?
    /// A section as tall as its tallest item (`itemHeight: "tallest"`, 0.7.27):
    /// where the item sits in the taller cell; nil: it fills the cell.
    var rowAlignment: DSL.Model.Component.Collection.Layout.ItemAlignment? {
        didSet {
            // Rendered into the other host: render again on the next configure.
            guard oldValue != rowAlignment, let view = renderedView, view.superview !== renderHost else { return }
            view.removeFromSuperview()
            renderedView = nil
            rootViewVariableStore = nil
        }
    }
    /// The item's natural height in such a section (measured by the collection).
    var rowItemHeight: CGFloat? {
        didSet {
            guard oldValue != rowItemHeight else { return }
            if let rowItemHeight, let rowHeightConstraint {
                rowHeightConstraint.constant = rowItemHeight
                rowHeightConstraint.priority = .init(999)
            }
        }
    }
    private var rowHeightConstraint: NSLayoutConstraint?
    /// The box a top, centre or bottom aligned item is rendered into (in the content view).
    private lazy var alignedHost: UIView = {
        let box = UIView()
        box.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(box)
        return box
    }()
    /// Where the template is rendered.
    private var renderHost: UIView {
        switch rowAlignment {
        case .top?, .center?, .bottom?: return alignedHost
        default: return contentView
        }
    }
    private var pinConstraints: [NSLayoutConstraint] = []

    /// Identity of the outer item this cell was last configured for, used to save
    /// nested scroll offsets under the right key when the cell ends display.
    var scrollStateItemKey: String?
    /// `NestedScrollOffsetCache.generation` at configure time.
    var scrollStateGeneration = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        // Allow shadows from MaterialView to render beyond cell bounds.
        // Child clipping is handled by contentView.layer.masksToBounds (via cornerStyle).
        clipsToBounds = false
        contentView.clipsToBounds = false
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
    }

    override func prepareForReuse() {
        super.prepareForReuse()
    }

    override func preferredLayoutAttributesFitting(
        _ layoutAttributes: UICollectionViewLayoutAttributes
    ) -> UICollectionViewLayoutAttributes {
        if flowSizing != nil {
            let size = flowNaturalSize(proposed: layoutAttributes.size)
            reportedSize = size
            layoutAttributes.frame.size = size
            return layoutAttributes
        }
        // Lay out at the width the layout grants (vertical lists and grids),
        // so multi-line labels wrap at their final width before measuring.
        if !selfSizesWidth, abs(bounds.width - layoutAttributes.size.width) > 0.5 {
            bounds.size.width = layoutAttributes.size.width
        }
        setNeedsLayout()
        layoutIfNeeded()
        contentView.settleWrappingLabels()

        let size = fittingSize(width: layoutAttributes.size.width, height: layoutAttributes.size.height)

        var frame = layoutAttributes.frame
        if selfSizesWidth { frame.size.width = pixelCeil(size.width) }
        // Up to the device pixel, as widths: whole points made every
        // self-sized row up to a point taller than its content.
        // A row whose content has no height (a nested list emptied) is one
        // device pixel: the layout drops a height of 0 and keeps its estimate.
        frame.size.height = max(pixelCeil(size.height), 1 / max(traitCollection.displayScale, 1))
        // The natural size: `needsRemeasure` compares against it, not the row height.
        reportedSize = frame.size
        if let gridRowHeight {
            frame.size.height = gridRowHeight(layoutAttributes.indexPath, frame.size.height, frame.size.width)
        }
        layoutAttributes.frame = frame

        return layoutAttributes
    }

    /// Up to the next device pixel: a whole point would push every later item of a strip further along.
    private func pixelCeil(_ value: CGFloat) -> CGFloat {
        let scale = max(traitCollection.displayScale, 1)
        return (value * scale - 0.01).rounded(.up) / scale
    }

    /// The content's natural size at `width`.
    ///
    /// Height is measured from a compressed target (the smallest height the
    /// constraints allow), not from the frame the layout proposes. A template
    /// whose footer hangs off a `>=` gap (`top >= cardInfo.bottom + 14`, the
    /// pattern collections.md gives for equal-height grid rows) is ambiguous in
    /// height; fitted against the proposed frame (the `estimatedItemHeight`, or
    /// the row height it was stretched to) the solver lands on that frame, so
    /// cards kept the estimate's empty space and rows could only ever grow.
    /// In a self-sizing grid the row then takes its tallest item's height
    /// (`gridRowHeight`).
    ///
    /// Self-sizing-width cells (horizontal strips, fixed height) keep the
    /// proposed height: their width may depend on it.
    private func fittingSize(width: CGFloat, height: CGFloat) -> CGSize {
        let targetHeight = selfSizesWidth ? height : UIView.layoutFittingCompressedSize.height
        return contentView.systemLayoutSizeFitting(
            CGSize(width: width, height: targetHeight),
            withHorizontalFittingPriority: selfSizesWidth ? .fittingSizeLevel : .required,
            verticalFittingPriority: .fittingSizeLevel
        )
    }

    /// A flow item's size: its content's fitting width (capped at the line
    /// width, then measured for its height there) and height.
    private func flowNaturalSize(proposed: CGSize) -> CGSize {
        guard let flowSizing else { return proposed }
        let line = flowSizing.lineWidth() ?? .greatestFiniteMagnitude
        // Lay out at the line width first, so a wrapping label settles its
        // wrap against the line, not against the estimated item width.
        let layoutWidth = line < .greatestFiniteMagnitude / 2 ? line : max(bounds.width, proposed.width)
        let original = bounds
        defer {
            // Back to the frame the layout gave it (a live cell measured for
            // `needsRemeasure` must not stay at the line width).
            if bounds != original {
                bounds = original
                setNeedsLayout()
                layoutIfNeeded()
            }
        }
        if abs(bounds.width - layoutWidth) > 0.5 { bounds.size.width = layoutWidth }
        if let fixed = flowSizing.fixedHeight, abs(bounds.height - fixed) > 0.5 { bounds.size.height = fixed }
        setNeedsLayout()
        layoutIfNeeded()
        contentView.settleWrappingLabels()
        let fixed = flowSizing.fixedHeight
        var size = contentView.systemLayoutSizeFitting(
            CGSize(width: 0, height: fixed ?? 0),
            withHorizontalFittingPriority: .fittingSizeLevel,
            verticalFittingPriority: fixed == nil ? .fittingSizeLevel : .required
        )
        if size.width > line {
            size = contentView.systemLayoutSizeFitting(
                CGSize(width: line, height: fixed ?? 0),
                withHorizontalFittingPriority: .required,
                verticalFittingPriority: fixed == nil ? .fittingSizeLevel : .required
            )
            size.width = line
        }
        if let fixed { size.height = fixed }
        return CGSize(width: ceil(size.width), height: pixelCeil(size.height))
    }

    /// Natural height at `width` of an off-screen (sizing) cell.
    func measureNaturalHeight(width: CGFloat) -> CGFloat {
        if bounds.width != width { frame.size.width = width }
        // Multi-line labels settle their wrap width over a few passes (they
        // publish their unwrapped width, then commit to the granted one).
        setNeedsLayout()
        layoutIfNeeded()
        contentView.settleWrappingLabels()
        return pixelCeil(fittingSize(width: width, height: bounds.height).height)
    }

    /// Apply the current item's bound values (text, visibility, dimensions)
    /// now rather than on the next main-queue hop, so a measurement right
    /// after `configure` sees the item it shows.
    func applyBoundValuesNow() {
        refreshRenderedViewForNewItem()
    }

    /// The natural size this cell last measured (nil: never measured).
    private var reportedSize: CGSize?

    /// Whether the content's fitting size now differs from the size last
    /// reported (its expressions bound after the measurement).
    func needsRemeasure() -> Bool {
        guard let reported = reportedSize else { return false }
        if flowSizing != nil {
            let size = flowNaturalSize(proposed: reported)
            return abs(size.width - reported.width) > 0.5 || abs(size.height - reported.height) > 0.5
        }
        layoutIfNeeded()
        contentView.settleWrappingLabels()
        let size = fittingSize(width: reported.width, height: reported.height)
        return abs(pixelCeil(size.height) - reported.height) > 0.25 || (selfSizesWidth && abs(pixelCeil(size.width) - reported.width) > 0.5)
    }

    // MARK: - Configure (reuse path — cached VM exists)

    /// The cached VM is always a CellVariableStoreWrapper whose variableStore is the cellStore.
    func configure(
        reusingViewModel viewModel: ComponentViewModelAbstract,
        template: DSL.Model.Component.`Any`,
        service: ComponentService,
        parentPath: String
    ) {
        // Fast path: reparent existing VM tree to the cached cellStore;
        // all views update via their existing variable-store subscriptions.
        if let rootStore = rootViewVariableStore, renderedView != nil {
            rootStore.reparent(to: viewModel.variableStore)
            refreshRenderedViewForNewItem()
            currentViewModel = viewModel
            return
        }

        // Slow path: build VM tree via streamingUpdate (first time for this cell)
        if renderedView != nil, let updatable = renderedView as? StreamingUpdatable {
            let componentPath = parentPath + "." + template.id
            let vm = updatable.streamingUpdate(
                component: template,
                service: service,
                parentVariableStore: viewModel.variableStore,
                componentPath: componentPath,
                animated: false
            )
            if let vm = vm {
                rootViewVariableStore = vm.variableStore
                currentViewModel = viewModel
                return
            }
        }

        // Fallback: no existing view — full render
        renderedView?.removeFromSuperview()
        rootViewVariableStore = nil

        let result = service.renderComponent(
            template,
            superview: renderHost,
            parentPath: parentPath,
            parentVariableStore: viewModel.variableStore
        )
        renderedView = result.view
        currentViewModel = viewModel
        if let vm = result.viewModel {
            rootViewVariableStore = vm.variableStore
        }
        setupConstraints()
    }

    // MARK: - Configure (new path — no cached VM)

    func configure(
        template: DSL.Model.Component.`Any`,
        variableStore: ScopedVariableStore,
        service: ComponentService,
        parentPath: String,
        onViewModelCreated: ((ComponentViewModelAbstract) -> Void)? = nil
    ) {
        // Fast path: reparent existing VM tree to the new cellStore
        if let rootStore = rootViewVariableStore, renderedView != nil {
            rootStore.reparent(to: variableStore)
            refreshRenderedViewForNewItem()
            let wrapper = CellVariableStoreWrapper(store: variableStore, path: "")
            currentViewModel = wrapper
            onViewModelCreated?(wrapper)
            return
        }

        // Slow path: build VM tree via streamingUpdate
        if let updatable = renderedView as? StreamingUpdatable {
            let componentPath = parentPath + "." + template.id
            let vm = updatable.streamingUpdate(
                component: template,
                service: service,
                parentVariableStore: variableStore,
                componentPath: componentPath,
                animated: false
            )
            if let vm = vm {
                rootViewVariableStore = vm.variableStore
                let wrapper = CellVariableStoreWrapper(store: variableStore, path: "")
                currentViewModel = wrapper
                onViewModelCreated?(wrapper)
                return
            }
        }

        // Fallback: full render (no existing view)
        renderedView?.removeFromSuperview()
        rootViewVariableStore = nil

        let result = service.renderComponent(
            template,
            superview: renderHost,
            parentPath: parentPath,
            parentVariableStore: variableStore
        )

        renderedView = result.view
        if let vm = result.viewModel {
            rootViewVariableStore = vm.variableStore
        }
        setupConstraints()

        let wrapper = CellVariableStoreWrapper(store: variableStore, path: "")
        currentViewModel = wrapper
        onViewModelCreated?(wrapper)
    }

    /// After a reparent, views re-resolve their expressions on a later main-queue
    /// hop (`variablesChanged.receive(on: .main)`). The collection measures the cell
    /// (`preferredLayoutAttributesFitting`) before that hop, so size-affecting
    /// expressions (`layout.height`/`width`, `isHidden`) would still hold the
    /// previous item's values and the cell would keep its old height. Apply those
    /// synchronously, now, so the cell is measured with the new item.
    private func refreshRenderedViewForNewItem() {
        guard let view = renderedView else { return }
        Self.refreshForReuse(view)
        setNeedsLayout()
    }

    static func refreshForReuse(_ view: UIView) {
        (view as? ReuseRefreshable)?.refreshForReusedItem()
        CommonComponentProps.refreshHiddenForReuse(view)
        for subview in view.subviews { refreshForReuse(subview) }
    }

    private func setupConstraints() {
        guard let view = renderedView else { return }
        view.translatesAutoresizingMaskIntoConstraints = false

        let bottomConstraint = view.bottomAnchor.constraint(equalTo: contentView.bottomAnchor)
        bottomConstraint.priority = .defaultHigh

        let trailingConstraint = view.trailingAnchor.constraint(equalTo: contentView.trailingAnchor)

        if selfSizesWidth {
            // Let content determine width: low-priority trailing lets the rendered view be wider
            // than the initial estimated cell frame while labels/icons keep their intrinsic sizes.
            // propagateContentHugging(…) pins every subview's hugging + compression to .required
            // so labels never wrap and icons never clip during initial layout at the estimated
            // width. The internal stack trailing constraints are lowered to 999 so the hugging
            // at 1000 wins the conflict cleanly, allowing the chip to grow past the estimated
            // cell frame. `preferredLayoutAttributesFitting` then reports the natural size and
            // the compositional layout's .estimated() group resizes to match.
            trailingConstraint.priority = .defaultLow
            propagateContentHugging(in: view)
        }

        NSLayoutConstraint.deactivate(pinConstraints)
        // The rendered view fills its host: the content view, or the aligned
        // box of a section as tall as its tallest item.
        let host = view.superview ?? contentView
        pinConstraints = [view.topAnchor.constraint(equalTo: host.topAnchor),
                          view.leadingAnchor.constraint(equalTo: host.leadingAnchor),
                          host === contentView ? trailingConstraint : view.trailingAnchor.constraint(equalTo: host.trailingAnchor),
                          host === contentView ? bottomConstraint : view.bottomAnchor.constraint(equalTo: host.bottomAnchor)]
        rowHeightConstraint = nil
        if host === alignedHost {
            // The item keeps its natural height inside the taller cell.
            let height = host.heightAnchor.constraint(equalToConstant: rowItemHeight ?? 0)
            height.priority = rowItemHeight == nil ? .fittingSizeLevel : .init(999)
            rowHeightConstraint = height
            pinConstraints += [host.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
                               host.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
                               host.topAnchor.constraint(greaterThanOrEqualTo: contentView.topAnchor),
                               host.bottomAnchor.constraint(lessThanOrEqualTo: contentView.bottomAnchor), height]
            switch rowAlignment {
            case .center?: pinConstraints.append(host.centerYAnchor.constraint(equalTo: contentView.centerYAnchor))
            case .bottom?: pinConstraints.append(host.bottomAnchor.constraint(equalTo: contentView.bottomAnchor))
            default: pinConstraints.append(host.topAnchor.constraint(equalTo: contentView.topAnchor))
            }
        }
        NSLayoutConstraint.activate(pinConstraints)
        setNeedsLayout()
        layoutIfNeeded()
    }

    /// Walks the view hierarchy and forces every view's compression resistance to .required
    /// (1000) and its content hugging to 998, and lowers any .required trailing constraints created by
    /// `cMakeEqualToSuperview` to 999. This gives labels/icons rigid intrinsic sizing that beats
    /// the lowered internal trailing constraints, letting the chip size to its natural content
    /// width even when the cell frame is initially at the estimated width.
    private func propagateContentHugging(in view: UIView) {
        // Hugging yields to the trailing constraints: when two labels share a
        // pill (one per state), the wider one decides and the other stretches.
        view.setContentHuggingPriority(UILayoutPriority(998), for: .horizontal)
        view.setContentCompressionResistancePriority(.required, for: .horizontal)

        for constraint in view.constraints {
            if constraint.firstAttribute == .trailing || constraint.secondAttribute == .trailing {
                if constraint.priority == .required {
                    constraint.priority = UILayoutPriority(999)
                }
            }
        }

        for subview in view.subviews {
            propagateContentHugging(in: subview)
        }
    }
}

// MARK: - ReuseRefreshable

/// A view whose size or visibility comes from expressions, refreshed synchronously
/// when a collection cell is reused for another item (see `CCollectionCell`).
@MainActor
protocol ReuseRefreshable: AnyObject {
    func refreshForReusedItem()
}

// MARK: - CellVariableStoreWrapper

/// Lightweight VM wrapper around a cellStore for caching.
/// The cellStore has "item" defined, so updateItemVariable works directly on it.
/// The cellStore's parent is the collection's variableStore — never a descendant of the view's internal stores.
@MainActor
final class CellVariableStoreWrapper: ComponentViewModelAbstract {
    let variableStore: ScopedVariableStore
    let componentPath: String

    init(store: ScopedVariableStore, path: String) {
        self.variableStore = store
        self.componentPath = path
    }
}

// MARK: - CCollectionHeaderView

@MainActor
final class CCollectionHeaderView: UICollectionReusableView {

    static let reuseId = "CCollectionHeaderView"

    private var renderedView: UIView?

    override func prepareForReuse() {
        super.prepareForReuse()
    }

    func configure(
        template: DSL.Model.Component.`Any`,
        variableStore: ScopedVariableStore,
        service: ComponentService,
        parentPath: String
    ) {
        renderedView?.removeFromSuperview()

        let result = service.renderComponent(
            template,
            superview: self,
            parentPath: parentPath,
            parentVariableStore: variableStore
        )

        renderedView = result.view
        renderedView?.translatesAutoresizingMaskIntoConstraints = false

        if let view = renderedView {
            let bottomConstraint = view.bottomAnchor.constraint(equalTo: bottomAnchor)
            bottomConstraint.priority = .defaultHigh

            NSLayoutConstraint.activate([
                view.topAnchor.constraint(equalTo: topAnchor),
                view.leadingAnchor.constraint(equalTo: leadingAnchor),
                view.trailingAnchor.constraint(equalTo: trailingAnchor),
                bottomConstraint
            ])
        }

        setNeedsLayout()
        layoutIfNeeded()
    }
}
