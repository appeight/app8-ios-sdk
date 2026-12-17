import UIKit
import Combine

@MainActor
final class CCollectionView: App8BaseView<CollectionContent>, CViewProtocol {

    // MARK: - CViewProtocol

    weak var materialView: MaterialView?
    let contentView = UIView()

    // MARK: - UI

    /// Cell reuse identifiers registered on `collectionView`.
    private var registeredCellIds: Set<String> = []
    /// Section header reuse identifiers registered on `collectionView`.
    private var registeredHeaderIds: Set<String> = []

    private lazy var collectionView: App8CollectionView = {
        let cv = App8CollectionView(frame: .zero, collectionViewLayout: createLayout())
        cv.backgroundColor = .clear
        cv.delegate = self
        cv.dataSource = self
        cv.onFrameHeightChange = { [weak self] previous, height in
            self?.frameHeightDidChange(from: previous, to: height)
        }
        cv.onSizeChange = { [weak self] in self?.applyPendingPlacements() }
        madeCollectionView = cv
        return cv
    }()
    /// `collectionView` once made: the layout is made inside its initializer, so reading
    /// `collectionView` there would make it again.
    private weak var madeCollectionView: App8CollectionView?

    private lazy var refreshControl: UIRefreshControl = {
        let rc = UIRefreshControl()
        rc.addTarget(self, action: #selector(handleRefresh), for: .valueChanged)
        return rc
    }()

    private var emptyStateView: UIView?
    /// Item identities per section, with `changes`; empty without.
    private var identities: [[String]] = []
    private var changesPosition: Double?
    private var loadingStateView: UIView?
    private var errorStateView: UIView?

    // MARK: - State

    private var viewModel: CCollectionViewModel?
    var layoutModeId: String? { viewModel?.componentPath.split(separator: ".").last.map(String.init) }
    var layoutModeContext: App8LayoutMode? { viewModel?.service.context.layoutMode }
    private var sections: [CCollectionViewModel.Section] = []
    private static let emptyHeaderId = "app8.emptySectionHeader"
    private var cancellables = Set<AnyCancellable>()
    private var isViewHierarchySetup = false
    /// The page this pager itself shows, as last observed from its offset (or
    /// set when it follows the variable). `nil` until the first report. The
    /// pager writes `currentPageVariable` only when this changes, never just
    /// because the variable holds another value: two pagers bound to one
    /// variable with different page counts would otherwise write their own
    /// pages back and forth.
    private var ownPageIndex: Int?
    /// Last offset seen by the page tracker. Compositional layout calls the
    /// visible-items handler on every layout pass; only a real offset change
    /// is a page report.
    private var lastPageTrackingOffset: CGFloat?
    /// Vertical pager: the page a drag started on (a swipe turns at most one page).
    private var dragStartPage: Int?
    /// Page requested by a write to `currentPageVariable` that could not be
    /// applied yet (no layout / width). Applied in `layoutSubviews`.
    private var pendingPageIndex: Int?
    /// True while an animated scroll started by a `currentPageVariable` write
    /// runs: its in-between pages are not written back. It expires after a
    /// second, so a pager never waits forever for an animation end that UIKit
    /// does not report, and a user drag takes over at once.
    private var isScrollingFromVariable = false
    private var variableScrollToken = 0
    private var isSelfSizing = false             // true when scrollEnabled == false
    private var selfSizingHeightConstraint: NSLayoutConstraint?
    private var cellsSelfSizeWidth = false       // true when horizontal + estimatedItemWidth
    /// Items whose cells measured a new size after the layout placed them;
    /// relaid out together on the next main-queue turn (`scheduleRemeasure`).
    private var pendingRemeasure: Set<IndexPath> = []
    /// Layout invalidations this collection asked for (tests: none per frame
    /// while scrolling over measured items).
    private(set) var layoutInvalidationCount = 0
    /// Natural heights of self-sizing grid items, by item identity (template,
    /// data, width; see `gridRowHeight`), not index path: a reused cell or a
    /// row scrolled back into view gets the height measured the first time.
    private var gridNaturalHeights: [String: CGFloat] = [:]
    /// `gridHeightKey` memo by index path, rebuilt when the sections change.
    private var gridHeightKeys: [IndexPath: String] = [:]
    /// Column width each section's cells last measured at; part of the
    /// height key, so a rotation or resize measures again.
    private var gridSectionWidths: [Int: CGFloat] = [:]
    /// A grid row's height became known after the layout was built: rebuild
    /// it (once per main-queue turn) so the row is placed at a fixed height.
    private var gridLayoutRebuildScheduled = false
    /// A cell's deferred remeasure ran while off-window; redo it on the next
    /// `didMoveToWindow` with a window.
    private var remeasureOnWindow = false
    /// Offsets of scrollables nested in this collection's cells (e.g. horizontal shelves
    /// in a vertical list), so they survive cell reuse.
    private var nestedScrollCache = NestedScrollOffsetCache()
    /// Token of the latest offset restore requested by the parent collection; the
    /// deferred re-apply runs only if it is still current. Cleared when the user drags.
    private var pendingRestoreToken: Int?
    private var restoreTokenCounter = 0
    /// Reorder (collections.md, "Reorder"): the drag in progress.
    fileprivate var reorderDrag: ReorderDrag?
    /// collections.md, "The keyboard".
    fileprivate var keyboardFollower: KeyboardFollower?
    fileprivate var reorderGestures: [UILongPressGestureRecognizer] = []
    fileprivate var movedAcrossSections = false

    // MARK: - Setup

    override func setup() {
        super.setup()
        // Views are added in applyStyle for correct z-order after materialView.
    }

    private func setupViewHierarchyIfNeeded() {
        guard !isViewHierarchySetup else { return }
        isViewHierarchySetup = true

        addSubview(contentView)
        contentView.cMakeEqualToSuperview()

        contentView.addSubview(collectionView)
        collectionView.cMakeEqualToSuperview()
    }

    // MARK: - Configuration

    func configure(viewModel: CCollectionViewModel, superview: UIView? = nil, animated: Bool = true) {
        self.viewModel = viewModel
        guard let superview = superview ?? self.superview else { return }
        renderSuperview = superview

        bindLayout(
            viewModel.layout,
            in: superview,
            viewRegistry: viewModel.service.componentRegistry.viewRegistry,
            parentComponentPath: viewModel.parentPath,
            keyboardService: viewModel.service.context.keyboardService,
            animated: animated
        )
        bindStyle(viewModel.style, animation: viewModel.animation)

        registerReusableComponents()
        configureRefreshControl()
        configureLayout()

        bindSections()
        installReorderGestures()
        followKeyboard(viewModel)
        bindCurrentPageVariable()
        bindScrollToItem()
        bindLayoutExpressions()
        bindEmptyState()
        bindLoadingState()
        bindErrorState()
    }

    // MARK: - Style

    override func applyStyle(
        _ style: Content.Style?,
        animated: Bool = true,
        duration: TimeInterval = 0.25,
        options: UIView.AnimationOptions = [.curveEaseInOut],
        useSpring: Bool = false
    ) {
        super.applyStyle(style, animated: animated, duration: duration, options: options, useSpring: useSpring)
        applyBaseStyle(style, animated: animated, duration: duration, options: options, useSpring: useSpring)

        // Set up view hierarchy after materialView is inserted.
        setupViewHierarchyIfNeeded()

        if let bgColorName = style?.backgroundColor, !(viewModel?.service.context.layoutMode.isEnabled == true) {
            collectionView.backgroundColor = viewModel?.resolveColor(bgColorName)
        }
    }

    // MARK: - Features Configuration

    private func registerReusableComponents() {
        guard let viewModel = viewModel else { return }

        collectionView.register(CCollectionCell.self, forCellWithReuseIdentifier: CCollectionCell.reuseId)

        // Cell templates use template IDs as reuse identifiers.
        if let template = viewModel.component.template {
            collectionView.register(CCollectionCell.self, forCellWithReuseIdentifier: template.id)
        }
        if let templateRef = viewModel.component.properties.templateName {
            collectionView.register(CCollectionCell.self, forCellWithReuseIdentifier: templateRef)
        }
        // Each section definition may name its own template.
        for definition in viewModel.component.properties.sectionDefinitions ?? [] {
            if let templateRef = definition.templateName {
                collectionView.register(CCollectionCell.self, forCellWithReuseIdentifier: templateRef)
            }
        }
        if let templates = viewModel.component.templates {
            for (_, templateRef) in templates {
                let reuseId: String
                switch templateRef {
                case .reference(let name):
                    reuseId = name
                case .inline(let component):
                    reuseId = component.id
                }
                collectionView.register(CCollectionCell.self, forCellWithReuseIdentifier: reuseId)
            }
        }

        // Fallback header (no template for a section, or a stale index): UIKit
        // requires every supplementary view to be dequeued.
        collectionView.register(
            UICollectionReusableView.self,
            forSupplementaryViewOfKind: UICollectionView.elementKindSectionHeader,
            withReuseIdentifier: Self.emptyHeaderId
        )

        if let sectionHeader = viewModel.component.defaultSectionHeader {
            collectionView.register(
                CCollectionHeaderView.self,
                forSupplementaryViewOfKind: UICollectionView.elementKindSectionHeader,
                withReuseIdentifier: sectionHeader.templateId ?? sectionHeader.id
            )
        }

        if let sectionHeaders = viewModel.component.sectionHeaders {
            for (_, template) in sectionHeaders {
                collectionView.register(
                    CCollectionHeaderView.self,
                    forSupplementaryViewOfKind: UICollectionView.elementKindSectionHeader,
                    withReuseIdentifier: template.templateId ?? template.id
                )
            }
        }
    }
    
    /// True when an ancestor (through stacks and views) is a vertical DSL
    /// `scrollView`. Walks from the render superview, which is in place when
    /// `configure` runs.
    private var isInsideVerticalScrollView: Bool {
        var view = renderSuperview ?? superview
        while let current = view {
            if let scroll = current as? CScrollViewView {
                return scroll.scrollsVertically
            }
            // In a cell whose height comes from its content (collections.md,
            // "Nested Collections"): it sizes to its content as well.
            if let cell = current as? CCollectionCell { return cell.heightFollowsContent }
            if current is UICollectionView || current is UITableView { return false }
            view = current.superview
        }
        return false
    }

    /// In a cell whose height comes from its content: pins to its top and
    /// bottom give the collection no height there.
    private var isInContentSizedCell: Bool {
        var view = renderSuperview ?? superview
        while let current = view {
            if let cell = current as? CCollectionCell { return cell.heightFollowsContent }
            if current is UICollectionView || current is UITableView || current is CScrollViewView { return false }
            view = current.superview
        }
        return false
    }

    /// `layout.height`, a `top` + `bottom` pair or a height constraint
    /// (in a content-sized cell only `height` and a height constraint).
    private var hasOwnHeight: Bool {
        guard let layout = viewModel?.component.layout else { return false }
        if layout.height != nil { return true }
        let pinsGiveHeight = !isInContentSizedCell
        if pinsGiveHeight, layout.top != nil && layout.bottom != nil { return true }
        let attributes = Set((layout.constraints ?? []).map(\.type))
        return attributes.contains(.height) || (pinsGiveHeight && attributes.contains(.top) && attributes.contains(.bottom))
    }

    /// The superview handed to `configure` (the view may not be added yet).
    private weak var renderSuperview: UIView?

    private func configureRefreshControl() {
        guard viewModel?.component.properties.pullToRefresh == true else { return }
        collectionView.refreshControl = refreshControl
    }

    private func configureLayout() {
        collectionView.setCollectionViewLayout(createLayout(), animated: false)

        if viewModel?.component.properties.inverted == true {
            collectionView.transform = CGAffineTransform(scaleX: 1, y: -1)
        }

        let isHorizontal = resolvedLayout?.type == .horizontal
        // Horizontal collections (carousels, chip rows) show no indicator
        // unless asked; vertical lists show one (collections.md).
        let showIndicator = resolvedLayout?.showsScrollIndicator ?? !isHorizontal
        if isHorizontal {
            collectionView.showsHorizontalScrollIndicator = showIndicator
            collectionView.showsVerticalScrollIndicator = false
        } else {
            collectionView.showsVerticalScrollIndicator = showIndicator
            collectionView.showsHorizontalScrollIndicator = false
        }

        // Horizontal scrolling is handled by orthogonal section behavior, not the
        // collection view itself, so disable its main-axis scrolling — except a
        // full-width paged carousel, which scrolls the collection view natively.
        let props = viewModel?.component.properties
        collectionView.keyboardDismissMode = props?.keyboardDismissMode?.ui ?? .none
        collectionView.applyTouchDelay(props?.touchDelay ?? true)
        if isHorizontal {
            let nativePaging = usesNativeHorizontalPaging
            collectionView.alwaysBounceVertical = false
            collectionView.isScrollEnabled = nativePaging
            collectionView.isPagingEnabled = nativePaging
            // A pager scrolls sideways only; safe-area insets would shift its
            // full-height pages down (e.g. a gallery under the status bar).
            if nativePaging { collectionView.contentInsetAdjustmentBehavior = .never }
            // A vertical drag on a sideways pager belongs to what encloses it
            // (a zoom transition's interactive dismiss, an outer scroll view).
            collectionView.refusesVerticalPans = nativePaging
            // A pager that could move up and down (taller content, a bounce)
            // still takes only drags that start sideways (0.7.27).
            if nativePaging { SidewaysPanGate.install(on: collectionView) }
        } else {
            // A vertical / grid collection inside a vertical scroll view, with no
            // height of its own, lets the outer scroll view scroll: it sizes to
            // its content like `scrollEnabled: false`.
            let scrollEnabled = resolvedLayout?.scrollEnabled
                ?? !(isInsideVerticalScrollView && !hasOwnHeight)
            collectionView.isScrollEnabled = scrollEnabled
            collectionView.keepsTopRestOnInsetChange = scrollEnabled && viewModel?.component.properties.inverted != true
            collectionView.alwaysBounceVertical = scrollEnabled
            collectionView.alwaysBounceHorizontal = false
            // A vertical pager or full-height feed: every page is the
            // collection's own frame, so no automatic safe-area insets (the
            // templates handle the safe area). One page is exactly the frame:
            // UIKit's paging; otherwise scrollViewWillEndDragging snaps.
            if isVerticalFullFrame { collectionView.contentInsetAdjustmentBehavior = .never }
            collectionView.isPagingEnabled = usesNativeVerticalPaging
            if usesVerticalPaging, !usesNativeVerticalPaging { collectionView.decelerationRate = .fast }
            selfSizingHeightConstraint?.isActive = false
            selfSizingHeightConstraint = nil
            isSelfSizing = !scrollEnabled
            if isSelfSizing {
                let hc = heightAnchor.constraint(equalToConstant: 0)
                hc.priority = UILayoutPriority(999)
                hc.isActive = true
                selfSizingHeightConstraint = hc
            }
        }

        // clipsToBounds: explicit control over UICollectionView clipping.
        // Default: true (UIScrollView native behavior). Set to false on collections
        // where cell shadows need to render beyond collection bounds (e.g. carousels with avatars).
        // `interaction.clipsToBounds` (layout.md) reaches the scroll views too: a rail whose
        // cards cast shadows past its edges sets it to false (0.7.27; it clipped them before).
        collectionView.clipsToBounds = viewModel?.component.properties.clipsToBounds ?? interactionClips ?? true
        // Apply only TOP to UICollectionView.contentInset (for scroll offset/collapsing headers)
        // Left/right/bottom are applied to section.contentInsets in layout creation
        // TODO: proper support of contentInsets
        if let insets = resolvedLayout?.contentInsets {
            collectionView.contentInset = UIEdgeInsets(top: insets.top ?? 0, left: 0, bottom: (insets.bottom ?? 0) + collectionView.keyboardRoom, right: 0)
        }
    }

    // MARK: - Layout Creation

    private func createLayout() -> UICollectionViewLayout {
        guard let layoutConfig = resolvedLayout else {
            return createVerticalListLayout()
        }

        switch layoutConfig.type {
        case .vertical, .none:
            return createVerticalListLayout(config: layoutConfig)
        case .horizontal:
            return createHorizontalLayout(config: layoutConfig)
        case .grid:
            return createGridLayout(config: layoutConfig)
        case .flow:
            return createFlowLayout(config: layoutConfig)
        case .masonry:
            return createMasonryLayout(config: layoutConfig)
        }
    }

    // MARK: - Masonry (collections.md, "Masonry")

    /// One compositional section per data section, each a custom group with
    /// the items where `MasonryPlacement` puts them, from their natural
    /// heights (by item identity, as the self-sizing grid; measured off
    /// screen the first time).
    private func createMasonryLayout(config: DSL.Model.Component.Collection.Layout) -> UICollectionViewCompositionalLayout {
        cellsSelfSizeWidth = false
        return SlidingCompositionalLayout { [weak self] sectionIndex, environment in
            let insets = config.contentInsets
            let line = environment.container.effectiveContentSize.width - (insets?.left ?? 0) - (insets?.right ?? 0)
            let section = self?.masonrySection(config: config, sectionIndex: sectionIndex, lineWidth: line)
                ?? NSCollectionLayoutSection(group: .vertical(
                    layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .absolute(1)),
                    subitems: [.init(layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .absolute(1)))]))
            // Top is the collection view's contentInset, as in the other layouts.
            section.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: insets?.left ?? 0, bottom: insets?.bottom ?? 0, trailing: insets?.right ?? 0)
            self?.addSectionHeader(to: section, sectionIndex: sectionIndex)
            return section
        }
    }

    /// `columns`: a number, or an expression worked out now (2 when it gives none).
    func resolvedColumns(_ config: DSL.Model.Component.Collection.Layout) -> Int {
        switch config.columnsValue {
        case .number(let n): return max(1, n)
        case .expression(let e): return max(1, Int(viewModel?.resolvePropertyToFloat(e) ?? 2))
        case nil: return 2
        }
    }

    private func masonrySection(
        config: DSL.Model.Component.Collection.Layout,
        sectionIndex: Int,
        lineWidth: CGFloat
    ) -> NSCollectionLayoutSection? {
        let count = sections[safe: sectionIndex]?.items.count ?? 0
        guard count > 0, lineWidth > 0 else { return nil }
        let estimate = config.estimatedItemHeight ?? 100
        let placed = MasonryPlacement.place(
            count: count,
            lineWidth: lineWidth,
            columns: resolvedColumns(config),
            itemSpacing: config.itemSpacing ?? 0,
            lineSpacing: config.lineSpacing ?? 0,
            byItems: config.balance == .items,
            fillSingle: config.singleItem == .fill,
            scale: max(traitCollection.displayScale, window?.screen.scale ?? 1, 1)
        ) { [weak self] item, width in
            self?.naturalHeight(at: IndexPath(item: item, section: sectionIndex), width: width) ?? estimate
        }
        let frames = placed.frames
        let group = NSCollectionLayoutGroup.custom(
            layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .absolute(max(1, placed.height)))
        ) { _ in frames.map { NSCollectionLayoutGroupCustomItem(frame: $0) } }
        return NSCollectionLayoutSection(group: group)
    }

    /// The item's natural height at `width`: from the height cache (by
    /// identity), else measured now with an off-screen cell.
    private func naturalHeight(at indexPath: IndexPath, width: CGFloat) -> CGFloat? {
        gridSectionWidths[indexPath.section] = width
        guard let key = gridHeightKey(at: indexPath) else { return nil }
        if let known = gridNaturalHeights[key] { return known }
        guard let viewModel,
              let item = sections[safe: indexPath.section]?.items[safe: indexPath.item],
              let template = viewModel.resolveTemplate(for: item) else { return nil }
        // A new cell for each item: a cell configured again for another item
        // binds its text a main-queue hop later, too late for this measure.
        let cell = CCollectionCell(frame: CGRect(x: 0, y: 0, width: width, height: 100))
        cell.isHidden = true
        cell.isUserInteractionEnabled = false
        // Inside the collection view, as a shown cell is: its labels wrap against the same ancestors.
        collectionView.insertSubview(cell, at: 0)
        defer { cell.removeFromSuperview() }
        cell.configure(
            template: template,
            variableStore: viewModel.createCellVariableStore(for: item),
            service: viewModel.service,
            parentPath: viewModel.componentPath + ".sizing[\(template.id)]"
        )
        cell.applyBoundValuesNow()
        let natural = cell.measureNaturalHeight(width: width)
        gridNaturalHeights[key] = natural
        return natural
    }

    /// Whether `section` lays out as masonry (the collection's layout, or its section layout).
    private func isMasonry(section: Int) -> Bool {
        guard let props = viewModel?.component.properties else { return false }
        if props.layout?.type == .masonry { return true }
        guard props.layout?.type == nil || props.layout?.type == .vertical else { return false }
        return (sections[safe: section]?.entry(in: props.sectionLayouts) ?? props.defaultSectionLayout)?.type == .masonry
    }

    /// A shown masonry or tallest-row cell measured `natural` at `width`: a
    /// new height relays the section out (once per main-queue turn).
    private func noteMeasuredHeight(at indexPath: IndexPath, natural: CGFloat, width: CGFloat) {
        guard let key = gridHeightKey(at: indexPath) else { return }
        if let known = gridNaturalHeights[key], abs(known - natural) <= 0.5 { return }
        gridNaturalHeights[key] = natural
        scheduleGridLayoutRebuild()
    }

    // MARK: - Tallest item (collections.md, "Tallest item")

    /// The tallest natural height a horizontal section has shown, by section
    /// id: it grows when a page brings a taller item, never shrinks.
    private var tallestHeights: [String: CGFloat] = [:]

    /// A top-level horizontal list with `itemHeight: "tallest"` and no height
    /// of its own is as tall as its tallest item plus the top and bottom insets.
    private var tallestIntrinsicHeight: CGFloat?

    private func setTallestIntrinsicHeight(_ height: CGFloat) {
        guard tallestIntrinsicHeight.map({ abs($0 - height) > 0.5 }) ?? true else { return }
        tallestIntrinsicHeight = height
        DispatchQueue.main.async { [weak self] in self?.invalidateIntrinsicContentSize() }
    }

    override var intrinsicContentSize: CGSize {
        guard let tallestIntrinsicHeight else { return super.intrinsicContentSize }
        return CGSize(width: UIView.noIntrinsicMetric, height: tallestIntrinsicHeight)
    }

    /// Where a shorter item sits in its cell, for a section with `itemHeight: "tallest"`.
    private func tallestAlignment(section: Int) -> DSL.Model.Component.Collection.Layout.ItemAlignment? {
        guard let props = viewModel?.component.properties else { return nil }
        let config = props.layout?.type == .horizontal ? resolvedLayout : sectionLayout(at: section)
        guard let config, config.type == .horizontal, config.itemHeightTallest else { return nil }
        return config.itemAlignment ?? .top
    }

    /// The section's height for `itemHeight: "tallest"`: every loaded item measured at `width`.
    /// The height of an item in a list that scrolls sideways (collections.md, "Horizontal"):
    /// never above `room`, the height UIKit's scroll view for it has, so that scroll view
    /// cannot move up and down and take a vertical drag from what encloses it. An item
    /// height of 220 × screen.width / 402 is 213.433 on a 390 screen, while the frame of the
    /// same expression is laid out at 213.333: a tenth of a point of vertical scrolling that
    /// kept every vertical drag on the rail (0.7.27). Within a pixel of `room`, `room`;
    /// otherwise rounded down to the pixel.
    nonisolated static func sidewaysItemHeight(_ height: CGFloat, room: CGFloat?, scale: CGFloat) -> CGFloat {
        let s = max(scale, 1)
        if let room, room > 0, abs(height - room) < 1 / s { return room }
        return ((height * s) + 0.001).rounded(.down) / s
    }

    /// The component's `interaction.clipsToBounds`, resolved.
    private var interactionClips: Bool? {
        guard let viewModel, let clips = viewModel.component.interaction?.clipsToBounds else { return nil }
        return viewModel.resolvePropertyToBool(clips)
    }

    private var pixelScale: CGFloat { max(traitCollection.displayScale, window?.screen.scale ?? 1, 1) }

    /// The height a horizontal collection's items scroll in, once it is laid out.
    private func horizontalRoom(_ config: DSL.Model.Component.Collection.Layout) -> CGFloat? {
        // Bounds and the insets set here only (no adjustment pass while the layout is made).
        guard let made = madeCollectionView else { return nil }
        let h = made.bounds.height
        guard h > 0 else { return nil }
        let inset = made.contentInset
        return h - inset.top - inset.bottom - (config.contentInsets?.bottom ?? 0)
    }

    private func tallestHeight(section: Int, width: CGFloat, fallback: CGFloat) -> CGFloat {
        guard let s = sections[safe: section], !s.items.isEmpty else { return fallback }
        var tallest = tallestHeights[s.id] ?? 0
        for item in s.items.indices {
            if let h = naturalHeight(at: IndexPath(item: item, section: section), width: width) { tallest = max(tallest, h) }
        }
        tallestHeights[s.id] = tallest
        return tallest > 0 ? tallest : fallback
    }

    // MARK: - Flow (collections.md, "Flow")

    /// True for `layout.type: "flow"`: cells hug their content, capped at the line width.
    private var isFlow: Bool { resolvedLayout?.type == .flow }

    /// The width of a flow line: the collection's width minus the left and
    /// right insets (nil before the collection has a width).
    private func flowLineWidth() -> CGFloat? {
        let width = collectionView.bounds.width
        guard width > 0 else { return nil }
        let insets = resolvedLayout?.contentInsets
        return max(1, width - (insets?.left ?? 0) - (insets?.right ?? 0))
    }

    /// One compositional section per data section: horizontal groups (the
    /// lines) of `.estimated`-width items; see `FlowCompositionalLayout`.
    private func createFlowLayout(config: DSL.Model.Component.Collection.Layout) -> UICollectionViewCompositionalLayout {
        cellsSelfSizeWidth = false
        let itemSpacing = config.itemSpacing ?? 0
        let lineSpacing = config.lineSpacing ?? itemSpacing
        let estimatedWidth = config.estimatedItemWidth ?? 80
        let heightDimension: NSCollectionLayoutDimension = config.itemHeight.map { .absolute($0) }
            ?? .estimated(config.estimatedItemHeight ?? 36)
        let insets = config.contentInsets
        let layout = FlowCompositionalLayout(sectionProvider: { [weak self] sectionIndex, _ in
            let item = NSCollectionLayoutItem(layoutSize: .init(widthDimension: .estimated(estimatedWidth), heightDimension: heightDimension))
            let group = NSCollectionLayoutGroup.horizontal(
                layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: heightDimension),
                subitems: [item]
            )
            group.interItemSpacing = .fixed(itemSpacing)
            let section = NSCollectionLayoutSection(group: group)
            section.interGroupSpacing = lineSpacing
            // Top is the collection view's contentInset, as in the other layouts.
            section.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: insets?.left ?? 0, bottom: insets?.bottom ?? 0, trailing: insets?.right ?? 0)
            self?.addSectionHeader(to: section, sectionIndex: sectionIndex)
            return section
        })
        layout.lineAlignment = FlowLineAlignment(config.lineAlignment)
        layout.leadingInset = insets?.left ?? 0
        layout.trailingInset = insets?.right ?? 0
        return layout
    }

    private func createVerticalListLayout(config: DSL.Model.Component.Collection.Layout? = nil) -> UICollectionViewCompositionalLayout {
        // Per-section layout is needed when there are overrides or per-section headers.
        if viewModel?.component.properties.defaultSectionLayout != nil ||
           viewModel?.component.properties.sectionLayouts != nil ||
           viewModel?.component.sectionHeaders != nil {
            return createMixedSectionsLayout(outerConfig: config)
        }

        // Swipe actions require list configuration (UIKit native path)
        if viewModel?.component.properties.swipeActions != nil {
            return createSwipeableListLayout(config: config)
        }

        if let config, config.itemHeightFill || config.itemHeight != nil {
            return createFixedHeightVerticalLayout(config: config)
        }

        let estimatedHeight = config?.estimatedItemHeight ?? 44

        let itemSize = NSCollectionLayoutSize(
            widthDimension: .fractionalWidth(1.0),
            heightDimension: .estimated(estimatedHeight)
        )
        let item = NSCollectionLayoutItem(layoutSize: itemSize)

        let groupSize = NSCollectionLayoutSize(
            widthDimension: .fractionalWidth(1.0),
            heightDimension: .estimated(estimatedHeight)
        )
        let group = NSCollectionLayoutGroup.vertical(layoutSize: groupSize, subitems: [item])

        let section = NSCollectionLayoutSection(group: group)
        section.interGroupSpacing = config?.itemSpacing ?? 0

        // Apply left/right/bottom to section insets (top is handled by UICollectionView.contentInset for scroll offset)
        if let insets = config?.contentInsets {
            section.contentInsets = NSDirectionalEdgeInsets(
                top: 0,
                leading: insets.left ?? 0,
                bottom: insets.bottom ?? 0,
                trailing: insets.right ?? 0
            )
        }

        if viewModel?.component.defaultSectionHeader != nil {
            let headerSize = NSCollectionLayoutSize(
                widthDimension: .fractionalWidth(1.0),
                heightDimension: .estimated(44)
            )
            let header = NSCollectionLayoutBoundarySupplementaryItem(
                layoutSize: headerSize,
                elementKind: UICollectionView.elementKindSectionHeader,
                alignment: .top
            )
            header.pinToVisibleBounds = viewModel?.component.properties.stickyHeaders == true
            section.boundarySupplementaryItems = [header]
        }

        return SlidingCompositionalLayout(section: section)
    }

    /// Builds a list-configuration-based vertical layout that supports leading/trailing swipe actions.
    /// Uses UICollectionLayoutListConfiguration which provides the native iOS swipe action animations.
    private func createSwipeableListLayout(config: DSL.Model.Component.Collection.Layout?) -> UICollectionViewCompositionalLayout {
        return SlidingCompositionalLayout { [weak self] _, environment in
            var listConfig = UICollectionLayoutListConfiguration(appearance: .plain)
            // Transparent background + no separators so cells render identically to the
            // custom vertical layout. The DSL handles separators/styling via the cell itself.
            listConfig.backgroundColor = .clear
            listConfig.showsSeparators = false

            listConfig.leadingSwipeActionsConfigurationProvider = { [weak self] indexPath in
                self?.swipeActionsConfiguration(for: indexPath, leading: true)
            }
            listConfig.trailingSwipeActionsConfigurationProvider = { [weak self] indexPath in
                self?.swipeActionsConfiguration(for: indexPath, leading: false)
            }

            let section = NSCollectionLayoutSection.list(using: listConfig, layoutEnvironment: environment)
            section.interGroupSpacing = config?.itemSpacing ?? 0

            if let insets = config?.contentInsets {
                section.contentInsets = NSDirectionalEdgeInsets(
                    top: 0,
                    leading: insets.left ?? 0,
                    bottom: insets.bottom ?? 0,
                    trailing: insets.right ?? 0
                )
            }

            if self?.viewModel?.component.defaultSectionHeader != nil {
                let headerSize = NSCollectionLayoutSize(
                    widthDimension: .fractionalWidth(1.0),
                    heightDimension: .estimated(44)
                )
                let header = NSCollectionLayoutBoundarySupplementaryItem(
                    layoutSize: headerSize,
                    elementKind: UICollectionView.elementKindSectionHeader,
                    alignment: .top
                )
                header.pinToVisibleBounds = self?.viewModel?.component.properties.stickyHeaders == true
                section.boundarySupplementaryItems = [header]
            }

            return section
        }
    }

    /// Build a UISwipeActionsConfiguration from the DSL swipeActions definition.
    private func swipeActionsConfiguration(for indexPath: IndexPath, leading: Bool) -> UISwipeActionsConfiguration? {
        guard let swipeActions = viewModel?.component.properties.swipeActions else { return nil }
        let actions = leading ? swipeActions.leading : swipeActions.trailing
        guard let actions = actions, !actions.isEmpty else { return nil }

        let contextualActions: [UIContextualAction] = actions.map { swipe in
            let style: UIContextualAction.Style = (swipe.style == .destructive) ? .destructive : .normal
            let action = UIContextualAction(style: style, title: swipe.title) { [weak self] _, _, completion in
                guard let self = self else { completion(true); return }
                let oldSections = self.sections
                if let dslAction = swipe.action {
                    self.viewModel?.handleSwipeAction(at: indexPath, action: dslAction)
                }
                // Reactive chain is synchronous up to currentSections, so check if the
                // swipe caused deletions and drive a native animated delete immediately.
                // This aligns the data source update with UIKit's swipe-commit animation,
                // instead of waiting for the async bindSections tick.
                if let newSections = self.viewModel?.currentSections,
                   let deletions = self.computeDeletions(from: oldSections, to: newSections),
                   !deletions.isEmpty {
                    self.sections = newSections
                    self.collectionView.performBatchUpdates {
                        self.collectionView.deleteItems(at: deletions)
                    }
                }
                completion(true)
            }
            if let color = viewModel?.swipeActionColor(at: indexPath, swipe.backgroundColor) {
                action.backgroundColor = color
            }
            if let symbolName = swipe.systemImage {
                action.image = UIImage(systemName: symbolName)
            }
            return action
        }

        let config = UISwipeActionsConfiguration(actions: contextualActions)
        config.performsFirstActionWithFullSwipe = swipeActions.allowFullSwipe ?? true
        return config
    }

    /// A top-level horizontal collection of full-width pages (`pagingStyle:
    /// paging`, no item width): a photo-gallery pager. It scrolls the collection
    /// view itself with `isPagingEnabled`, like UIKit's own pagers, instead of
    /// an orthogonal section — whose private scroll view rounds any offset set
    /// from outside its own pan to a page and loads cells only for that page,
    /// so a host-driven drag (Mac pointer drag, programmatic scroll) broke.
    private var usesNativeHorizontalPaging: Bool {
        guard let config = resolvedLayout, config.type == .horizontal else { return false }
        return config.pagingStyle == .paging
            && config.itemWidth == nil
            && config.estimatedItemWidth == nil
            && !config.itemWidthAuto
            && (config.rows ?? 1) <= 1
    }

    /// A plain vertical list: no per-section layouts, section headers or swipe actions.
    private var isPlainVertical: Bool {
        guard let component = viewModel?.component else { return false }
        let type = component.properties.layout?.type
        guard type == .vertical || type == nil else { return false }
        return component.properties.defaultSectionLayout == nil
            && component.properties.sectionLayouts == nil
            && component.sectionHeaders == nil
            && component.properties.swipeActions == nil
    }

    /// A vertical feed: `pagingStyle: paging` on a plain vertical list. It
    /// pages by the item height plus spacing.
    private var usesVerticalPaging: Bool {
        isPlainVertical && resolvedLayout?.pagingStyle == .paging
    }

    /// Pages or `itemHeight: "fill"` items: the page is the collection's frame.
    private var isVerticalFullFrame: Bool {
        isPlainVertical && (usesVerticalPaging || resolvedLayout?.itemHeightFill == true)
    }

    /// One page is exactly the frame (fill, no spacing, no insets): UIKit's own paging.
    private var usesNativeVerticalPaging: Bool {
        guard usesVerticalPaging, let config = resolvedLayout else { return false }
        let insets = config.contentInsets
        return config.itemHeightFill && (config.itemSpacing ?? 0) == 0
            && (insets?.top ?? 0) == 0 && (insets?.bottom ?? 0) == 0
    }

    /// Vertical page length: the item height (the frame minus the vertical
    /// insets for "fill") plus spacing; the frame for self-sizing items.
    private var verticalPageLength: CGFloat {
        let bounds = collectionView.bounds.height
        // Not laid out yet: no pages (a page length of 1 pt would turn the
        // first offsets into page numbers and write them to the variable).
        guard bounds > 0 else { return 0 }
        guard let config = resolvedLayout else { return bounds }
        let spacing = config.itemSpacing ?? 0
        if config.itemHeightFill {
            let insets = config.contentInsets
            return max(1, bounds - (insets?.top ?? 0) - (insets?.bottom ?? 0)) + spacing
        }
        if let height = config.itemHeight { return height + spacing }
        return bounds
    }

    /// The page at a vertical content offset.
    private func verticalPage(at offsetY: CGFloat) -> Int {
        let length = verticalPageLength
        guard length > 0, offsetY.isFinite else { return 0 }
        return max(0, Int(((offsetY + collectionView.contentInset.top) / length).rounded()))
    }

    /// A vertical list with `itemHeight` (a number, or "fill": the collection's
    /// frame minus the vertical insets, re-measured when it resizes).
    private func createFixedHeightVerticalLayout(config: DSL.Model.Component.Collection.Layout) -> UICollectionViewCompositionalLayout {
        let spacing = config.itemSpacing ?? 0
        let insets = config.contentInsets
        let top = insets?.top ?? 0
        let bottom = insets?.bottom ?? 0
        let full = isVerticalFullFrame
        // Top and bottom insets are the collection view's contentInset
        // (configureLayout); the section keeps only the sides, except a list
        // that is not full-frame, which keeps its bottom inset as before.
        let sectionInsets = NSDirectionalEdgeInsets(top: 0, leading: insets?.left ?? 0, bottom: full ? 0 : bottom, trailing: insets?.right ?? 0)
        let fixed = config.itemHeightFill ? nil : config.itemHeight
        let header = viewModel?.component.defaultSectionHeader != nil
        let sticky = viewModel?.component.properties.stickyHeaders == true
        let layoutConfig = UICollectionViewCompositionalLayoutConfiguration()
        if full { layoutConfig.contentInsetsReference = .none }
        return SlidingCompositionalLayout(sectionProvider: { _, environment in
            let height = fixed ?? max(1, environment.container.contentSize.height - top - bottom)
            let size = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1.0), heightDimension: .absolute(height))
            let item = NSCollectionLayoutItem(layoutSize: size)
            let group = NSCollectionLayoutGroup.vertical(layoutSize: size, subitems: [item])
            let section = NSCollectionLayoutSection(group: group)
            section.interGroupSpacing = spacing
            section.contentInsets = sectionInsets
            if full { section.contentInsetsReference = .none }
            if header {
                let headerItem = NSCollectionLayoutBoundarySupplementaryItem(
                    layoutSize: NSCollectionLayoutSize(widthDimension: .fractionalWidth(1.0), heightDimension: .estimated(44)),
                    elementKind: UICollectionView.elementKindSectionHeader,
                    alignment: .top
                )
                headerItem.pinToVisibleBounds = sticky
                section.boundarySupplementaryItems = [headerItem]
            }
            return section
        }, configuration: layoutConfig)
    }

    private func createHorizontalLayout(config: DSL.Model.Component.Collection.Layout) -> UICollectionViewCompositionalLayout {
        if config.itemHeightTallest {
            // As tall as the tallest loaded item (collections.md, "Tallest item"): rebuilt from the measured heights.
            cellsSelfSizeWidth = config.itemWidth == nil && (config.itemWidthAuto || config.estimatedItemWidth != nil)
            let layoutConfiguration = UICollectionViewCompositionalLayoutConfiguration()
            layoutConfiguration.scrollDirection = .horizontal
            return UICollectionViewCompositionalLayout(sectionProvider: { [weak self] sectionIndex, environment in
                guard let self else { return nil }
                let insets = config.contentInsets
                let line = environment.container.effectiveContentSize.width - (insets?.left ?? 0) - (insets?.right ?? 0)
                let width = config.itemWidth ?? (self.cellsSelfSizeWidth ? (config.estimatedItemWidth ?? 80) : line)
                let room = environment.container.effectiveContentSize.height - (insets?.bottom ?? 0)
                let height = Self.sidewaysItemHeight(self.tallestHeight(section: sectionIndex, width: width, fallback: config.estimatedItemHeight ?? 100),
                                                     room: room, scale: self.pixelScale)
                self.setTallestIntrinsicHeight(height + (insets?.top ?? 0) + (insets?.bottom ?? 0))
                let widthDimension: NSCollectionLayoutDimension = config.itemWidth.map { .absolute($0) }
                    ?? (self.cellsSelfSizeWidth ? .estimated(config.estimatedItemWidth ?? 80) : .absolute(line))
                let item = NSCollectionLayoutItem(layoutSize: .init(widthDimension: widthDimension, heightDimension: .absolute(height)))
                let group = NSCollectionLayoutGroup.horizontal(layoutSize: .init(widthDimension: widthDimension, heightDimension: .absolute(height)), subitems: [item])
                let section = NSCollectionLayoutSection(group: group)
                section.interGroupSpacing = config.itemSpacing ?? 0
                section.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: insets?.left ?? 0, bottom: insets?.bottom ?? 0, trailing: insets?.right ?? 0)
                return section
            }, configuration: layoutConfiguration)
        }
        // Not above the height it scrolls in (sidewaysItemHeight): a native pager scrolls the
        // collection view itself and keeps its height.
        let itemHeight = usesNativeHorizontalPaging ? (config.itemHeight ?? 100)
            : Self.sidewaysItemHeight(config.itemHeight ?? 100, room: horizontalRoom(config), scale: pixelScale)

        // Item width: absolute (fixed), estimated (self-sizing from data), or full width
        let widthDimension: NSCollectionLayoutDimension
        if let itemWidth = config.itemWidth {
            widthDimension = .absolute(itemWidth)
            cellsSelfSizeWidth = false
        } else if config.itemWidthAuto || config.estimatedItemWidth != nil {
            // `"auto"` (or the older form: no itemWidth, an estimate): cells hug their content.
            widthDimension = .estimated(config.estimatedItemWidth ?? 80)
            cellsSelfSizeWidth = true
        } else {
            widthDimension = .fractionalWidth(1.0)
            cellsSelfSizeWidth = false
        }

        let itemSize = NSCollectionLayoutSize(
            widthDimension: widthDimension,
            heightDimension: .absolute(itemHeight)
        )
        let item = NSCollectionLayoutItem(layoutSize: itemSize)

        let groupSize = NSCollectionLayoutSize(
            widthDimension: widthDimension,
            heightDimension: .absolute(itemHeight)
        )
        let group = NSCollectionLayoutGroup.horizontal(layoutSize: groupSize, subitems: [item])

        let section = NSCollectionLayoutSection(group: group)
        let nativePaging = usesNativeHorizontalPaging
        section.orthogonalScrollingBehavior = nativePaging ? .none : orthogonalBehavior(for: config)
        section.interGroupSpacing = config.itemSpacing ?? 0

        // Apply left/right/bottom to section insets (top handled by UICollectionView.contentInset)
        if let insets = config.contentInsets {
            section.contentInsets = NSDirectionalEdgeInsets(
                top: 0,
                leading: insets.left ?? 0,
                bottom: insets.bottom ?? 0,
                trailing: insets.right ?? 0
            )
        }

        if config.currentPageVariable != nil, !nativePaging {
            section.visibleItemsInvalidationHandler = { [weak self] items, offset, environment in
                self?.handlePageChange(position: offset.x, pageLength: environment.container.effectiveContentSize.width)
            }
        }

        if !nativePaging, config.itemHeightFill {
            // `itemHeight: "fill"`: items as tall as the collection's frame minus
            // vertical insets, re-measured when the collection resizes.
            let spacing = section.interGroupSpacing
            let insets = section.contentInsets
            let behavior = section.orthogonalScrollingBehavior
            let handler = section.visibleItemsInvalidationHandler
            let topInset = config.contentInsets?.top ?? 0
            return SlidingCompositionalLayout { _, environment in
                let available = environment.container.contentSize.height - topInset - insets.bottom
                let height = max(1, available)
                let size = NSCollectionLayoutSize(widthDimension: widthDimension, heightDimension: .absolute(height))
                let fillItem = NSCollectionLayoutItem(layoutSize: size)
                let fillGroup = NSCollectionLayoutGroup.horizontal(layoutSize: size, subitems: [fillItem])
                let fillSection = NSCollectionLayoutSection(group: fillGroup)
                fillSection.orthogonalScrollingBehavior = behavior
                fillSection.interGroupSpacing = spacing
                fillSection.contentInsets = insets
                fillSection.visibleItemsInvalidationHandler = handler
                return fillSection
            }
        }

        guard nativePaging else { return SlidingCompositionalLayout(section: section) }
        let layoutConfig = UICollectionViewCompositionalLayoutConfiguration()
        layoutConfig.scrollDirection = .horizontal
        // Pages fill the collection's bounds, not its safe area.
        layoutConfig.contentInsetsReference = .none
        section.contentInsetsReference = .none
        // Pages are as tall as the collection (`itemHeight` until measured), re-laid
        // out when its height changes — e.g. a gallery in a stretchy header.
        let spacing = section.interGroupSpacing
        let sectionInsets = section.contentInsets
        return SlidingCompositionalLayout(sectionProvider: { _, environment in
            let containerHeight = environment.container.contentSize.height
            let height = containerHeight > 0 ? max(1, containerHeight - sectionInsets.bottom) : itemHeight
            let size = NSCollectionLayoutSize(widthDimension: widthDimension, heightDimension: .absolute(height))
            let pageItem = NSCollectionLayoutItem(layoutSize: size)
            let pageGroup = NSCollectionLayoutGroup.horizontal(layoutSize: size, subitems: [pageItem])
            let pageSection = NSCollectionLayoutSection(group: pageGroup)
            pageSection.interGroupSpacing = spacing
            pageSection.contentInsets = sectionInsets
            pageSection.contentInsetsReference = .none
            return pageSection
        }, configuration: layoutConfig)
    }

    // MARK: - currentPageVariable (two-way)

    /// A write to `currentPageVariable` from elsewhere scrolls to that page:
    /// animated while visible, without animation while off screen.
    private func bindCurrentPageVariable() {
        guard let viewModel,
              let config = resolvedLayout,
              config.type == .horizontal || usesVerticalPaging,
              let varName = config.currentPageVariable else { return }
        if let initial = Self.pageIndex(viewModel.variableStore.getValue(name: varName)), initial > 0 {
            pendingPageIndex = initial
            // The items may already be laid out (bound synchronously before
            // this): apply the page on the next layout pass.
            setNeedsLayout()
        }
        viewModel.variableStore.anyVariableChanged
            .filter { $0 == varName }
            .compactMap { [weak viewModel] _ in Self.pageIndex(viewModel?.variableStore.getValue(name: varName)) }
            .sink { [weak self] page in
                // Already there (or this pager's own write coming back).
                guard let self, page != self.ownPageIndex else { return }
                self.pendingPageIndex = page
                self.applyPendingPage(animated: self.window != nil)
            }
            .store(in: &cancellables)
    }

    private static func pageIndex(_ value: Any?) -> Int? {
        switch value {
        case let i as Int: return i
        case let d as Double where d.isFinite: return Int(d.rounded())
        case let n as NSNumber: return n.intValue
        case let s as String: return Int(s)
        default: return nil
        }
    }

    private func applyPendingPage(animated: Bool) {
        guard let page = pendingPageIndex,
              collectionView.bounds.width > 0,
              collectionView.numberOfSections > 0 else { return }
        // A vertical pager pages by its frame's height: none yet (a popup
        // whose card is still being sized), keep the page for later.
        if usesVerticalPaging, collectionView.bounds.height <= 0 || verticalPageLength <= 0 { return }
        // A vertical pager needs its content laid out to know where page N is.
        if usesVerticalPaging, collectionView.contentSize.height <= 0 {
            collectionView.layoutIfNeeded()
            guard collectionView.collectionViewLayout.collectionViewContentSize.height > 0 else { return }
        }
        let count = collectionView.numberOfItems(inSection: 0)
        guard count > 0 else { return }
        // A pager with fewer pages than the variable asks for goes to its last
        // page and stays quiet: the page it shows is a follow, not a change of
        // its own, so it is not written back.
        let clamped = max(0, min(page, count - 1))
        pendingPageIndex = nil
        let alreadyThere = ownPageIndex == clamped
        ownPageIndex = clamped
        guard !alreadyThere else { return }
        if animated {
            isScrollingFromVariable = true
            variableScrollToken += 1
            let token = variableScrollToken
            // Orthogonal sections report no scroll-animation end; time it out.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
                guard let self, self.variableScrollToken == token else { return }
                self.isScrollingFromVariable = false
            }
        }
        if usesVerticalPaging {
            let top = collectionView.contentInset.top
            let contentHeight = max(collectionView.contentSize.height, collectionView.collectionViewLayout.collectionViewContentSize.height)
            let maxY = contentHeight + collectionView.contentInset.bottom - collectionView.bounds.height
            let y = max(-top, min(CGFloat(clamped) * verticalPageLength - top, maxY))
            let target = CGPoint(x: collectionView.contentOffset.x, y: y)
            if animated {
                // Not `setContentOffset(_:animated:)`: in a popup whose card
                // lays out again while it runs, UIKit dropped that scroll and
                // the pager stayed on its old page.
                collectionView.layer.removeAllAnimations()
                UIView.animate(withDuration: 0.3, delay: 0, options: [.curveEaseInOut, .allowUserInteraction, .beginFromCurrentState]) {
                    self.collectionView.contentOffset = target
                }
            } else {
                collectionView.setContentOffset(target, animated: false)
            }
        } else if usesNativeHorizontalPaging {
            let width = collectionView.bounds.width
            var x = CGFloat(clamped) * width
            // Never past the content's end, so the scroll can finish.
            let maxX = collectionView.contentSize.width - width
            if maxX >= 0 { x = min(x, maxX) }
            let target = CGPoint(x: max(0, x), y: collectionView.contentOffset.y)
            if animated {
                // As the vertical pager: UIKit dropped `setContentOffset(_:animated:)`
                // in a list in a cell that laid out again while it ran.
                collectionView.layer.removeAllAnimations()
                UIView.animate(withDuration: 0.3, delay: 0, options: [.curveEaseInOut, .allowUserInteraction, .beginFromCurrentState]) {
                    self.collectionView.contentOffset = target
                }
            } else {
                collectionView.setContentOffset(target, animated: false)
            }
        } else {
            collectionView.layoutIfNeeded()
            collectionView.scrollToItem(at: IndexPath(item: clamped, section: 0), at: .centeredHorizontally, animated: animated)
        }
    }

    // MARK: - scrollToItem (collections.md, "Scroll to an Item")

    /// What `scrollToItem` names last: `item:<identity>` or `section:<key>`.
    private var scrollItemTarget: String?
    /// A placement not made yet (no layout, or the item is not in the data yet).
    private var scrollItemPending: (id: String, animated: Bool)?
    /// The first placement was made: later ones may animate.
    private var scrollItemPlaced = false

    private func resolveScrollItemId() -> String? {
        guard let viewModel, let spec = viewModel.component.properties.scrollToItem,
              let raw = spec.section ?? spec.id else { return nil }
        let value: Any = raw.contains("{{") ? viewModel.resolveProperty(raw) : raw
        return CCollectionViewModel.identityText(value).map { (spec.section != nil ? "section:" : "item:") + $0 }
    }

    /// The frame `scrollToItem` places: the item's, or the section's header
    /// (its first item without one).
    private func scrollItemFrame(_ target: String) -> CGRect? {
        guard let viewModel else { return nil }
        if target.hasPrefix("item:") {
            guard let indexPath = viewModel.indexPath(ofItem: String(target.dropFirst(5)), in: sections),
                  indexPath.section < collectionView.numberOfSections,
                  indexPath.item < collectionView.numberOfItems(inSection: indexPath.section) else { return nil }
            collectionView.layoutIfNeeded()
            return collectionView.layoutAttributesForItem(at: indexPath)?.frame
        }
        let key = String(target.dropFirst(8))
        // A group key worked out as text ("1.0") names the same section as the number 1.
        let same = { (a: String) in a == key || (Double(a).map { n in Double(key) == n } ?? false) }
        guard let s = sections.firstIndex(where: { same($0.key) || same($0.id) }), s < collectionView.numberOfSections else { return nil }
        collectionView.layoutIfNeeded()
        let first = IndexPath(item: 0, section: s)
        if let header = collectionView.layoutAttributesForSupplementaryElement(ofKind: UICollectionView.elementKindSectionHeader, at: first),
           header.frame.height > 0 { return header.frame }
        guard collectionView.numberOfItems(inSection: s) > 0 else { return nil }
        return collectionView.layoutAttributesForItem(at: first)?.frame
    }

    private func bindScrollToItem() {
        guard let viewModel, let spec = viewModel.component.properties.scrollToItem, spec.id != nil || spec.section != nil else { return }
        scrollItemTarget = resolveScrollItemId()
        if let id = scrollItemTarget {
            scrollItemPending = (id, false)
            setNeedsLayout()
        }
        viewModel.variableStore.anyVariableChanged
            .sink { [weak self] _ in
                guard let self else { return }
                let id = self.resolveScrollItemId()
                guard id != self.scrollItemTarget else { return }
                self.scrollItemTarget = id
                guard let id else { self.scrollItemPending = nil; return }
                // A finger on the list wins: the change does not move it.
                if self.scrollItemPlaced, self.isUserScrolling(self.scrollItemScroller()) { self.scrollItemPending = nil; return }
                self.scrollItemPending = (id, self.scrollItemPlaced && spec.animated && self.window != nil)
                self.applyPendingScrollToItem()
            }
            .store(in: &cancellables)
        // Data that comes later: place the item once it is there.
        viewModel.sections
            .receiveOnMain()
            .sink { [weak self] _ in
                guard let self, self.scrollItemPending != nil else { return }
                DispatchQueue.main.async { [weak self] in self?.applyPendingScrollToItem() }
            }
            .store(in: &cancellables)
    }

    private func isUserScrolling(_ scroller: UIScrollView?) -> Bool {
        guard let scroller else { return false }
        return scroller.isTracking || scroller.isDragging || scroller.isDecelerating
    }

    /// The scroll view that moves along the collection's axis: the
    /// collection view, or for a horizontal list laid out as an orthogonal
    /// section the scroll view UIKit embeds for it.
    private func scrollItemScroller(near frame: CGRect? = nil) -> UIScrollView? {
        guard resolvedLayout?.type == .horizontal, !usesNativeHorizontalPaging else { return collectionView }
        let embedded = collectionView.subviews.compactMap { $0 as? UIScrollView }.filter { $0 !== collectionView }
        guard let frame else { return embedded.first }
        return embedded.first { $0.frame.minY - 0.5 <= frame.midY && frame.midY <= $0.frame.maxY + 0.5 } ?? embedded.first
    }

    private func applyPendingScrollToItem() {
        guard let pending = scrollItemPending, let viewModel,
              let spec = viewModel.component.properties.scrollToItem,
              collectionView.bounds.width > 0, collectionView.bounds.height > 0,
              let itemFrame = scrollItemFrame(pending.id),
              let scroller = scrollItemScroller(near: itemFrame) else { return }
        let horizontal = resolvedLayout?.type == .horizontal
        let insets = resolvedLayout?.contentInsets
        let extra = spec.offset.flatMap { value -> CGFloat? in
            if let number = Double(value) { return CGFloat(number) }
            return viewModel.resolvePropertyToFloat(value)
        } ?? 0
        let offset: CGFloat
        if scroller === collectionView {
            let adjusted = collectionView.adjustedContentInset
            let content = collectionView.collectionViewLayout.collectionViewContentSize
            let (before, after) = horizontal ? (adjusted.left, adjusted.right) : (adjusted.top, adjusted.bottom)
            let length = horizontal ? scroller.bounds.width : scroller.bounds.height
            offset = Self.scrollToItemOffset(
                start: horizontal ? itemFrame.minX : itemFrame.minY,
                end: horizontal ? itemFrame.maxX : itemFrame.maxY,
                current: horizontal ? scroller.contentOffset.x : scroller.contentOffset.y,
                view: length, before: before, after: after,
                lowest: -before, highest: (horizontal ? content.width : content.height) + after - length,
                position: spec.position, extra: extra, clamp: spec.clamp)
        } else {
            // Orthogonal section: UIKit's embedded scroll view sits inside the
            // section's insets (its frame) and takes the item frames of the
            // collection; a point x of the content shows at
            // frame.minX + x - contentOffset.x. Worked out in the collection's
            // own width, with the section insets kept at the ends.
            let shift = scroller.frame.minX
            let left = insets?.left ?? 0, right = insets?.right ?? 0
            let lowest = -scroller.contentInset.left - shift
            let highest = scroller.contentSize.width + scroller.contentInset.right - scroller.bounds.width - shift
            offset = shift + Self.scrollToItemOffset(
                start: itemFrame.minX, end: itemFrame.maxX,
                current: scroller.contentOffset.x - shift, view: collectionView.bounds.width, before: left, after: right,
                lowest: lowest, highest: highest, position: spec.position, extra: extra, clamp: spec.clamp)
        }
        scrollItemPending = nil
        scrollItemPlaced = true
        if scroller !== collectionView { OrthogonalOverscroll.hold(scroller, at: offset) }
        let target = horizontal ? CGPoint(x: offset, y: scroller.contentOffset.y) : CGPoint(x: scroller.contentOffset.x, y: offset)
        guard abs(horizontal ? target.x - scroller.contentOffset.x : target.y - scroller.contentOffset.y) > 0.25 else { return }
        if pending.animated, scroller !== collectionView {
            // UIKit's embedded scroll view of an orthogonal section does not
            // run an animated setContentOffset: animate the offset itself.
            UIView.animate(withDuration: 0.3, delay: 0, options: [.curveEaseInOut, .allowUserInteraction, .beginFromCurrentState]) {
                scroller.contentOffset = target
                scroller.layoutIfNeeded()
            }
        } else {
            scroller.setContentOffset(target, animated: pending.animated)
        }
    }

    /// Where a scroll view rests to show an item from `start` to `end` (along
    /// its axis, in content coordinates) at `position`. `before` / `after`:
    /// the insets kept at the two ends (`start` rests the item at `before`,
    /// `center` centres it between them). `extra` (the spec's `offset`) is
    /// added to that place; then clamped to `lowest`...`highest`.
    static func scrollToItemOffset(start: CGFloat, end: CGFloat, current: CGFloat, view: CGFloat,
                                   before: CGFloat, after: CGFloat, lowest: CGFloat, highest: CGFloat,
                                   position: DSL.Model.Component.Collection.ScrollToItem.Position,
                                   extra: CGFloat = 0, clamp: Bool = true) -> CGFloat {
        let hold: (CGFloat) -> CGFloat = { clamp ? min(max($0, lowest), max(lowest, highest)) : $0 }
        let atStart = start - before
        let atEnd = end + after - view
        let wanted: CGFloat
        switch position {
        case .center: wanted = (start + end) / 2 - before - (view - before - after) / 2
        case .start: wanted = atStart
        case .end: wanted = atEnd
        case .visible:
            if atStart >= current - 0.5, atEnd <= current + 0.5 { return hold(current) }
            else if atStart < current { wanted = atStart }
            else { wanted = atEnd }
        }
        return hold(wanted + extra)
    }

    /// Self-sizing (`scrollEnabled: false`): the height follows the content
    /// size whenever it changes — new data, a variable change, a width change
    /// (e.g. a grid that was laid out while hidden).
    private var contentSizeObservation: NSKeyValueObservation?

    private func observeContentSizeIfNeeded() {
        guard contentSizeObservation == nil else { return }
        contentSizeObservation = collectionView.observe(\.contentSize, options: [.new]) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.syncSelfSizingHeight() }
        }
    }

    private func syncSelfSizingHeight() {
        guard isSelfSizing, let constraint = selfSizingHeightConstraint else { return }
        // Data that empties takes the list to no height (0.7.27; before, it
        // kept its last height). An empty content size with items in the data
        // is a layout still to come.
        let empty = sections.allSatisfy { $0.items.isEmpty } && collectionView.contentSize.height <= 0
        let actual = empty ? 0 : collectionView.contentSize.height + collectionView.contentInset.top + collectionView.contentInset.bottom
        guard actual > 0 || empty, abs(actual - constraint.constant) > 0.5 else { return }
        constraint.constant = actual
        superview?.setNeedsLayout()
        remeasureEnclosingCell()
    }

    /// A self-sizing collection inside a collection or table cell: the cell
    /// was measured before this height was known, so ask the enclosing list
    /// to measure its cells again (the cell grows with the content).
    private func remeasureEnclosingCell() {
        var view = superview
        var inCell = false
        var cell: UICollectionViewCell?
        while let current = view {
            if current is UICollectionViewCell || current is UITableViewCell { inCell = true }
            if cell == nil, let found = current as? UICollectionViewCell { cell = found }
            if inCell, let outer = current as? CCollectionView {
                if let cell { outer.remeasure(cell) }
                return
            }
            if inCell, let table = current as? UITableView {
                DispatchQueue.main.async { [weak table] in
                    UIView.performWithoutAnimation { table?.performBatchUpdates(nil) }
                }
                return
            }
            view = current.superview
        }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        keyboardFollower?.scrollerMoves(toWindow: window)
        guard window != nil, remeasureOnWindow else { return }
        remeasureOnWindow = false
        // Only the cells on screen measured before their text bound.
        scheduleRemeasure(collectionView.indexPathsForVisibleItems)
    }

    /// Rows in the list when `loadMoreIfShort` last looked.
    private var rowsAtShortCheck: Int?

    /// A list that `currentPageVariable` or `scrollToItem` places: the
    /// placement is asked for again (applied once the list has its size).
    private func placesFromVariables() -> Bool {
        guard let viewModel else { return false }
        var places = false
        if let config = resolvedLayout, config.type == .horizontal || usesVerticalPaging,
           let name = config.currentPageVariable,
           let page = Self.pageIndex(viewModel.variableStore.getValue(name: name)) {
            places = true
            ownPageIndex = nil
            pendingPageIndex = page
        }
        if viewModel.component.properties.scrollToItem != nil, let id = resolveScrollItemId() {
            places = true
            scrollItemTarget = id
            scrollItemPending = (id, false)
        }
        if places { setNeedsLayout() }
        return places
    }

    /// A page or item asked for before the list had its size (a list in a
    /// cell or header, 0.7.27): placed once it has one.
    private func applyPendingPlacements() {
        if pendingPageIndex != nil {
            collectionView.layoutIfNeeded()
            applyPendingPage(animated: false)
        }
        if scrollItemPending != nil { applyPendingScrollToItem() }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        loadMoreIfShort()
        applyOrthogonalScrollIndicators()
        if isSelfSizing {
            observeContentSizeIfNeeded()
        }
        if pendingPageIndex != nil {
            collectionView.layoutIfNeeded()
            applyPendingPage(animated: false)
        }
        if scrollItemPending != nil { applyPendingScrollToItem() }
        recordRestingPageIfNeeded()
    }

    /// `itemHeight: "fill"` items are as tall as the collection's frame. A
    /// vertical compositional layout is not invalidated when only the height
    /// of its collection view changes, so items measured before the frame got
    /// its final height (a safe area or a sibling above that settles after
    /// the first layout) kept the old height: a pager whose frame shrank by
    /// 25 pt rested 25 pt short on page 2, 50 pt on page 3 and so on, because
    /// the scroll view pages by its frame. Measure the items again and keep
    /// the page that was showing. Called from the collection view's layout
    /// pass, before it lays out for the new height.
    private func frameHeightDidChange(from previous: CGFloat, to height: CGFloat) {
        guard isPlainVertical, height > 0, let config = resolvedLayout, config.itemHeightFill else { return }
        // The first height: nothing was measured against another one unless
        // the layout already has content.
        guard previous > 0 || collectionView.collectionViewLayout.collectionViewContentSize.height > 0 else { return }
        collectionView.collectionViewLayout.invalidateLayout()
        guard usesVerticalPaging, previous > 0, collectionView.numberOfSections > 0 else { return }
        let insets = (config.contentInsets?.top ?? 0) + (config.contentInsets?.bottom ?? 0)
        let previousLength = max(1, previous - insets) + (config.itemSpacing ?? 0)
        // The user's finger or a deceleration owns the offset: moving it now
        // would be undone by the gesture or cut the animation short. Realign
        // when the scroll ends (`realignPageAfterScrollIfNeeded`).
        if collectionView.isDragging {
            // The release picks its page with the frame it finds then.
            pageRealign = PageRealign(restLength: nil)
            return
        }
        if collectionView.isDecelerating {
            // The resting offset was chosen with the page length of the frame
            // at release: the first one, if the frame changes more than once.
            pageRealign = PageRealign(restLength: pageRealign?.restLength ?? previousLength)
            return
        }
        alignToPage(measuredWith: previousLength)
    }

    /// A frame change waiting for the scroll to end. `restLength`: the page
    /// length the scroll's resting offset is a multiple of; `nil` when it
    /// rests on a page of the current frame (or will, once released).
    private struct PageRealign { var restLength: CGFloat? }
    private var pageRealign: PageRealign?

    /// Puts the page that shows at an offset expressed in pages of `length`
    /// flush in the current frame.
    private func alignToPage(measuredWith length: CGFloat) {
        guard usesVerticalPaging, length > 0, collectionView.numberOfSections > 0 else { return }
        let current = verticalPageLength
        guard current > 0 else { return }
        let top = collectionView.contentInset.top
        let page = ((collectionView.contentOffset.y + top) / length).rounded()
        let last = CGFloat(max(0, collectionView.numberOfItems(inSection: 0) - 1))
        let y = max(0, min(page, last)) * current - top
        if abs(collectionView.contentOffset.y - y) > 0.01 {
            collectionView.contentOffset.y = y
        }
    }

    /// The scroll came to rest: apply the realign a frame change left behind
    /// while a drag or a deceleration was in flight.
    private func realignPageAfterScrollIfNeeded() {
        guard let realign = pageRealign, !collectionView.isDragging, !collectionView.isDecelerating else { return }
        pageRealign = nil
        // Items first: the frame change only invalidated the layout.
        collectionView.layoutIfNeeded()
        alignToPage(measuredWith: realign.restLength ?? verticalPageLength)
    }

    /// Horizontal sections scroll in scroll views UIKit embeds for orthogonal
    /// sections, which show a horizontal indicator by default. A horizontal
    /// collection, or a horizontal section of a mixed one, shows it only with
    /// `showsScrollIndicator: true` (its own layout's, or the collection's).
    private var orthogonalIndicatorsScheduled = false

    private func applyOrthogonalScrollIndicators() {
        let props = viewModel?.component.properties
        for case let scroller as UIScrollView in collectionView.subviews where scroller !== collectionView {
            var shows = props?.layout?.type == .horizontal ? (props?.layout?.showsScrollIndicator ?? false) : false
            if let cell = scroller.subviews.lazy.compactMap({ $0 as? UICollectionViewCell }).first,
               let section = collectionView.indexPath(for: cell)?.section,
               let viewModel, section < viewModel.currentSections.count {
                if let sectionLayout = viewModel.currentSections[section].entry(in: props?.sectionLayouts) ?? props?.defaultSectionLayout,
                   sectionLayout.type == .horizontal {
                    shows = sectionLayout.showsScrollIndicator ?? false
                }
            }
            if scroller.showsHorizontalScrollIndicator != shows { scroller.showsHorizontalScrollIndicator = shows }
            // UIKit's scroll view of a horizontal section clips like the collection view.
            if scroller.clipsToBounds != collectionView.clipsToBounds { scroller.clipsToBounds = collectionView.clipsToBounds }
            // A vertical drag that starts on a horizontal section goes to the list (0.7.27).
            SidewaysPanGate.install(on: scroller)
            if scroller.showsVerticalScrollIndicator { scroller.showsVerticalScrollIndicator = false }
        }
    }

    /// Once the pager has pages and a width, the page it rests on is its own
    /// page, so the first scroll the user makes is a change from there.
    private func recordRestingPageIfNeeded() {
        guard ownPageIndex == nil, pendingPageIndex == nil,
              resolvedLayout?.currentPageVariable != nil,
              collectionView.bounds.width > 0,
              collectionView.numberOfSections > 0,
              collectionView.numberOfItems(inSection: 0) > 0 else { return }
        ownPageIndex = usesVerticalPaging
            ? verticalPage(at: collectionView.contentOffset.y)
            : Int((collectionView.contentOffset.x / collectionView.bounds.width).rounded())
    }

    /// Handles page change detection for paging collections: `position` is
    /// the offset along the paging axis (from the first page), `pageLength`
    /// the distance between pages.
    private func handlePageChange(position: CGFloat, pageLength: CGFloat) {
        guard let config = resolvedLayout,
              let varName = config.currentPageVariable,
              pageLength > 0 else { return }

        guard position.isFinite, position != lastPageTrackingOffset else { return }
        lastPageTrackingOffset = position
        guard !isScrollingFromVariable else { return }
        let currentPage = max(0, Int((position / pageLength).rounded()))
        // The first report only records where the pager is.
        guard let previous = ownPageIndex else {
            ownPageIndex = currentPage
            return
        }
        guard currentPage != previous else { return }
        ownPageIndex = currentPage
        guard let store = viewModel?.variableStore,
              Self.pageIndex(store.getValue(name: varName)) != currentPage else { return }
        try? store.setValue(name: varName, value: currentPage)
    }

    private func orthogonalBehavior(for config: DSL.Model.Component.Collection.Layout?) -> UICollectionLayoutSectionOrthogonalScrollingBehavior {
        // New pagingStyle takes priority
        if let style = config?.pagingStyle {
            switch style {
            case .continuous: return .continuous
            case .paging: return .groupPaging
            case .pagingCentered: return .groupPagingCentered
            }
        }
        // Fallback to legacy snapToItem
        return config?.snapToItem == true ? .groupPaging : .continuous
    }

    private func createGridLayout(config: DSL.Model.Component.Collection.Layout) -> UICollectionViewCompositionalLayout {
        let columns = config.columns ?? 2
        if columns > 1, config.aspectRatio == nil, config.itemHeight == nil {
            // Self-sizing grid rows: rebuilt from the measured heights on every pass.
            return SlidingCompositionalLayout { [weak self] sectionIndex, _ in
                let section = self?.selfSizingGridSection(config: config, sectionIndex: sectionIndex)
                    ?? NSCollectionLayoutSection(group: .vertical(
                        layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .estimated(44)),
                        subitems: [.init(layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .estimated(44)))]))
                if let insets = config.contentInsets {
                    section.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: insets.left ?? 0, bottom: insets.bottom ?? 0, trailing: insets.right ?? 0)
                }
                // Section headers (groupBy / sectionDefinitions) above each section's rows.
                self?.addSectionHeader(to: section, sectionIndex: sectionIndex)
                return section
            }
        }

        let itemSize: NSCollectionLayoutSize
        if let aspectRatio = config.aspectRatio {
            itemSize = NSCollectionLayoutSize(
                widthDimension: .fractionalWidth(1.0 / CGFloat(columns)),
                heightDimension: .fractionalWidth(1.0 / CGFloat(columns) / aspectRatio)
            )
        } else if let height = config.itemHeight {
            itemSize = NSCollectionLayoutSize(
                widthDimension: .fractionalWidth(1.0 / CGFloat(columns)),
                heightDimension: .absolute(height)
            )
        } else {
            itemSize = NSCollectionLayoutSize(
                widthDimension: .fractionalWidth(1.0 / CGFloat(columns)),
                heightDimension: .estimated(config.estimatedItemHeight ?? 100)
            )
        }

        let item = NSCollectionLayoutItem(layoutSize: itemSize)

        let groupSize = NSCollectionLayoutSize(
            widthDimension: .fractionalWidth(1.0),
            heightDimension: itemSize.heightDimension
        )
        // `count` sizes the items to fill the row with the spacing BETWEEN them
        // only, so the outer columns sit flush with the collection's edges
        // (per-item half-spacing insets left them inset by itemSpacing / 2).
        let group = NSCollectionLayoutGroup.horizontal(layoutSize: groupSize, repeatingSubitem: item, count: columns)
        group.interItemSpacing = .fixed(config.itemSpacing ?? 0)

        let section = NSCollectionLayoutSection(group: group)
        section.interGroupSpacing = config.lineSpacing ?? 0

        // Apply left/right/bottom to section insets (top handled by UICollectionView.contentInset)
        if let insets = config.contentInsets {
            section.contentInsets = NSDirectionalEdgeInsets(
                top: 0,
                leading: insets.left ?? 0,
                bottom: insets.bottom ?? 0,
                trailing: insets.right ?? 0
            )
        }

        // Section headers (groupBy / sectionDefinitions): one section per data
        // section, each with its header above its rows.
        if viewModel?.component.defaultSectionHeader != nil || viewModel?.component.sectionHeaders != nil {
            let spacing = section.interGroupSpacing
            let insets = section.contentInsets
            return SlidingCompositionalLayout { [weak self] sectionIndex, _ in
                let headed = NSCollectionLayoutSection(group: group)
                headed.interGroupSpacing = spacing
                headed.contentInsets = insets
                self?.addSectionHeader(to: headed, sectionIndex: sectionIndex)
                return headed
            }
        }
        return SlidingCompositionalLayout(section: section)
    }

    /// The layout of a section in a mixed collection: `sectionLayouts[key]`, else `defaultSectionLayout`.
    func sectionLayout(at index: Int) -> DSL.Model.Component.Collection.Layout? {
        guard let viewModel else { return nil }
        let properties = viewModel.component.properties
        return resolve(viewModel.currentSections[safe: index]?.entry(in: properties.sectionLayouts) ?? properties.defaultSectionLayout)
    }

    // MARK: - Layout expressions (0.7.27)

    /// The collection's layout with its expressions worked out now.
    var resolvedLayout: DSL.Model.Component.Collection.Layout? { resolve(viewModel?.component.properties.layout) }

    /// `contentInsets` sides, `itemWidth` and `itemHeight` given as
    /// expressions, as numbers now (0 for a side, no size, when one gives no number).
    func resolve(_ layout: DSL.Model.Component.Collection.Layout?) -> DSL.Model.Component.Collection.Layout? {
        guard var layout, layout.hasExpressions, let viewModel else { return layout }
        func number(_ e: String) -> CGFloat? { viewModel.resolvePropertyToFloat(e).map { CGFloat($0) } }
        if var insets = layout.contentInsets, !insets.expressions.isEmpty {
            if let e = insets.expressions["top"] { insets.top = number(e) ?? 0 }
            if let e = insets.expressions["left"] { insets.left = number(e) ?? 0 }
            if let e = insets.expressions["bottom"] { insets.bottom = number(e) ?? 0 }
            if let e = insets.expressions["right"] { insets.right = number(e) ?? 0 }
            insets.expressions = [:]
            layout.contentInsets = insets
        }
        if let e = layout.itemWidthValue?.expression { layout.itemWidthValue = number(e).map { .points($0) } }
        if let e = layout.itemHeightValue?.expression { layout.itemHeightValue = number(e).map { .points($0) } }
        return layout
    }

    /// What the layout expressions give now, to notice a change.
    private var layoutExpressionValues: String {
        guard let props = viewModel?.component.properties else { return "" }
        let all = [props.layout, props.defaultSectionLayout] + (props.sectionLayouts.map { Array($0.values) } ?? [])
        return all.compactMap { $0 }.filter(\.hasExpressions).map { layout -> String in
            let r = resolve(layout)
            let i = r?.contentInsets
            return "\(i?.top ?? -1),\(i?.left ?? -1),\(i?.bottom ?? -1),\(i?.right ?? -1),\(r?.itemWidth ?? -1),\(r?.itemHeight ?? -1)"
        }.joined(separator: ";")
    }

    private var lastLayoutExpressionValues: String?

    /// A change of the values the layout expressions give lays the list out again.
    private func bindLayoutExpressions() {
        guard let viewModel else { return }
        let props = viewModel.component.properties
        let any = ([props.layout, props.defaultSectionLayout] + (props.sectionLayouts.map { Array($0.values) } ?? [])).contains { $0?.hasExpressions == true }
        guard any else { return }
        lastLayoutExpressionValues = layoutExpressionValues
        viewModel.variableStore.anyVariableChanged
            .receiveOnMain()
            .sink { [weak self] _ in
                guard let self else { return }
                let now = self.layoutExpressionValues
                guard now != self.lastLayoutExpressionValues else { return }
                self.lastLayoutExpressionValues = now
                self.configureLayout()
            }
            .store(in: &cancellables)
    }

    /// Whether the section's cells take the width of their content: the collection's own horizontal
    /// layout, or a horizontal section with `itemWidth: "auto"`.
    /// Whether a cell's height comes from its content: no fixed item height,
    /// not a page or a `fill` item, and the section is not a horizontal row.
    private func cellHeightFollowsContent(inSection section: Int) -> Bool {
        guard let viewModel, !isVerticalFullFrame else { return false }
        let layout = viewModel.component.properties.layout
        if layout?.type == .horizontal { return false }
        let own = sectionLayout(at: section)
        if own?.type == .horizontal { return false }
        return (own?.itemHeight ?? layout?.itemHeight) == nil
    }

    private func cellsSelfSizeWidth(inSection section: Int) -> Bool {
        if cellsSelfSizeWidth { return true }
        guard let layout = sectionLayout(at: section) else { return false }
        return layout.type == .horizontal && layout.itemWidthAuto
    }

    private func createMixedSectionsLayout(
        outerConfig: DSL.Model.Component.Collection.Layout?
    ) -> UICollectionViewCompositionalLayout {
        let layout = SlidingCompositionalLayout { [weak self] sectionIndex, environment in
            guard let self = self else {
                return self?.buildVerticalSection(config: nil) ?? NSCollectionLayoutSection(
                    group: .vertical(
                        layoutSize: .init(widthDimension: .fractionalWidth(1.0), heightDimension: .estimated(44)),
                        subitems: [.init(layoutSize: .init(widthDimension: .fractionalWidth(1.0), heightDimension: .estimated(44)))]
                    )
                )
            }

            let effectiveLayout = self.sectionLayout(at: sectionIndex)

            let section: NSCollectionLayoutSection
            var gridOuterSpacing: CGFloat = 0
            switch effectiveLayout?.type {
            case .horizontal:
                section = self.buildHorizontalSection(config: effectiveLayout!, sectionIndex: sectionIndex)
            case .grid:
                section = self.buildGridSection(config: effectiveLayout!, sectionIndex: sectionIndex)
                gridOuterSpacing = (effectiveLayout?.itemSpacing ?? 0) / 2
            case .masonry:
                let insets = effectiveLayout?.contentInsets
                let line = environment.container.effectiveContentSize.width - (insets?.left ?? 0) - (insets?.right ?? 0)
                section = self.masonrySection(config: effectiveLayout!, sectionIndex: sectionIndex, lineWidth: line)
                    ?? NSCollectionLayoutSection(group: .vertical(
                        layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .absolute(1)),
                        subitems: [.init(layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .absolute(1)))]))
            default:
                if effectiveLayout?.itemHeight == nil,
                   let rows = self.selfSizingRowsSection(
                       columns: 1,
                       estimated: effectiveLayout?.estimatedItemHeight ?? 44,
                       interItemSpacing: 0,
                       lineSpacing: effectiveLayout?.itemSpacing ?? 0,
                       sectionIndex: sectionIndex
                   ) {
                    section = rows
                } else {
                    section = self.buildVerticalSection(config: effectiveLayout)
                }
            }

            // Apply inter-section spacing from outer layout's itemSpacing
            self.applySectionInsets(to: section, config: effectiveLayout, outerConfig: outerConfig, sectionIndex: sectionIndex)
            self.addSectionHeader(to: section, sectionIndex: sectionIndex, gridOuterSpacing: gridOuterSpacing)
            if let background = effectiveLayout?.background {
                self.addSectionBackground(background, to: section)
            }

            return section
        }
        layout.register(SectionBackgroundView.self, forDecorationViewOfKind: SectionBackgroundView.kind)
        return layout
    }

    /// A card behind the section's items. `contentInsets` stay outside it, `padding` is inside.
    /// The layout moves its top edge below the section header, whose height is only known there.
    private func addSectionBackground(_ background: DSL.Model.Component.Collection.SectionBackground, to section: NSCollectionLayoutSection) {
        let outer = section.contentInsets
        let padding = background.padding?.nsDirectionalEdgeInsets ?? .zero
        let decoration = NSCollectionLayoutDecorationItem.background(elementKind: SectionBackgroundView.kind)
        decoration.contentInsets = outer
        section.decorationItems = [decoration]
        // The header keeps to the card's edges, not to the items'.
        if let header = section.boundarySupplementaryItems.first {
            section.supplementariesFollowContentInsets = false
            header.contentInsets.leading += outer.leading
            header.contentInsets.trailing += outer.trailing
        }
        section.contentInsets = NSDirectionalEdgeInsets(
            top: outer.top + padding.top, leading: outer.leading + padding.leading,
            bottom: outer.bottom + padding.bottom, trailing: outer.trailing + padding.trailing
        )
    }

    // MARK: - Section Builders

    private func buildHorizontalSection(
        config: DSL.Model.Component.Collection.Layout,
        sectionIndex: Int
    ) -> NSCollectionLayoutSection {
        // Determine item size: template dimensions take priority, then config values, then defaults
        var itemWidth: CGFloat?
        var itemHeight: CGFloat?
        let hugs = config.itemWidthAuto

        // Priority 1: Get template dimensions (if available)
        if let viewModel = viewModel,
           sectionIndex < viewModel.currentSections.count,
           let firstItem = viewModel.currentSections[sectionIndex].items.first,
           let template = viewModel.resolveTemplate(for: firstItem),
           let templateLayout = template.extractContent()?.layout {
            if let templateWidth = templateLayout.width,
               case .fixed(let w) = templateWidth {
                itemWidth = CGFloat(w)
            }
            if let templateHeight = templateLayout.height,
               case .fixed(let h) = templateHeight {
                itemHeight = CGFloat(h)
            }
        }

        // Priority 2: Fall back to sectionLayout config
        itemWidth = itemWidth ?? config.itemWidth
        itemHeight = itemHeight ?? config.itemHeight

        // Priority 3: Use defaults
        let width: NSCollectionLayoutDimension
        if hugs {
            width = .estimated(config.estimatedItemWidth ?? 80)
        } else if itemWidth == nil, config.itemWidthFill {
            width = .fractionalWidth(1.0)
        } else {
            width = .absolute(itemWidth ?? 120)
        }
        var resolvedHeight = itemHeight ?? 160
        if itemHeight == nil, config.itemHeightTallest {
            // As tall as the tallest loaded item (collections.md, "Tallest item").
            let line = collectionView.bounds.width - (config.contentInsets?.left ?? 0) - (config.contentInsets?.right ?? 0)
            let measureWidth = itemWidth ?? (config.itemWidthFill ? line : config.estimatedItemWidth ?? 120)
            resolvedHeight = tallestHeight(section: sectionIndex, width: measureWidth, fallback: config.estimatedItemHeight ?? 160)
        }

        // A horizontal section scrolls in a scroll view as tall as its group: down to the pixel,
        // so its content cannot end a fraction above it (sidewaysItemHeight).
        resolvedHeight = Self.sidewaysItemHeight(resolvedHeight, room: nil, scale: pixelScale)
        let item = NSCollectionLayoutItem(layoutSize: .init(widthDimension: width, heightDimension: .absolute(resolvedHeight)))

        let rows = config.rows ?? 1
        let lineSpacing = config.lineSpacing ?? config.itemSpacing ?? 0

        let group: NSCollectionLayoutGroup
        if rows > 1 {
            // Multi-row: vertical group of N items, scrolled horizontally
            let groupHeight = resolvedHeight * CGFloat(rows) + lineSpacing * CGFloat(rows - 1)
            group = NSCollectionLayoutGroup.vertical(
                layoutSize: .init(widthDimension: width, heightDimension: .absolute(groupHeight)),
                repeatingSubitem: item, count: rows
            )
            group.interItemSpacing = .fixed(lineSpacing)
        } else {
            group = NSCollectionLayoutGroup.horizontal(
                layoutSize: .init(widthDimension: width, heightDimension: .absolute(resolvedHeight)), subitems: [item]
            )
        }

        let section = NSCollectionLayoutSection(group: group)
        section.orthogonalScrollingBehavior = orthogonalBehavior(for: config)
        section.interGroupSpacing = config.itemSpacing ?? 0

        return section
    }

    private func buildGridSection(
        config: DSL.Model.Component.Collection.Layout,
        sectionIndex: Int
    ) -> NSCollectionLayoutSection {
        let columns = config.columns ?? 2
        if columns > 1, config.aspectRatio == nil, config.itemHeight == nil,
           let section = selfSizingGridSection(config: config, sectionIndex: sectionIndex) {
            return section
        }

        let heightDimension: NSCollectionLayoutDimension
        if let aspectRatio = config.aspectRatio {
            heightDimension = .fractionalWidth(1.0 / CGFloat(columns) / aspectRatio)
        } else if let height = config.itemHeight {
            heightDimension = .absolute(height)
        } else {
            heightDimension = .estimated(config.estimatedItemHeight ?? 100)
        }

        let itemSize = NSCollectionLayoutSize(
            widthDimension: .fractionalWidth(1.0 / CGFloat(columns)),
            heightDimension: heightDimension
        )
        let item = NSCollectionLayoutItem(layoutSize: itemSize)
        let spacing = (config.itemSpacing ?? 0) / 2
        item.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: spacing, bottom: 0, trailing: spacing)

        let groupSize = NSCollectionLayoutSize(
            widthDimension: .fractionalWidth(1.0),
            heightDimension: heightDimension
        )
        let group = NSCollectionLayoutGroup.horizontal(layoutSize: groupSize, repeatingSubitem: item, count: columns)

        let section = NSCollectionLayoutSection(group: group)
        section.interGroupSpacing = config.lineSpacing ?? 0

        return section
    }

    /// A self-sizing grid section (collections.md, "Self-sizing grid rows")
    /// as one vertical group of rows: a row whose items have all been
    /// measured has a fixed (`.absolute`) height, the rest `.estimated`.
    ///
    /// The compositional layout does not keep the heights cells self-size
    /// to: an item scrolled out of view drops back to `estimatedItemHeight`
    /// whenever the layout is invalidated. Every row scrolled back into view
    /// then resized above the viewport, UIKit shifted the offset to
    /// compensate (content moving faster than the finger, a jump after
    /// deceleration) and the content size changed while bouncing at the end.
    /// Rows built from the engine's own height cache never move.
    private func selfSizingGridSection(
        config: DSL.Model.Component.Collection.Layout,
        sectionIndex: Int
    ) -> NSCollectionLayoutSection? {
        selfSizingRowsSection(
            columns: config.columns ?? 2,
            estimated: config.estimatedItemHeight ?? 100,
            interItemSpacing: config.itemSpacing ?? 0,
            lineSpacing: config.lineSpacing ?? 0,
            sectionIndex: sectionIndex
        )
    }

    /// Rows of `columns` items (a vertical section: rows of one), each row
    /// `.absolute` once all its items have a cached natural height.
    private func selfSizingRowsSection(
        columns: Int,
        estimated: CGFloat,
        interItemSpacing: CGFloat,
        lineSpacing: CGFloat,
        sectionIndex: Int
    ) -> NSCollectionLayoutSection? {
        let count = sections[safe: sectionIndex]?.items.count ?? 0
        guard count > 0 else { return nil }
        let rows = (count + columns - 1) / columns
        var rowGroups: [NSCollectionLayoutItem] = []
        var total: CGFloat = 0
        rowGroups.reserveCapacity(rows)
        for row in 0..<rows {
            let known = knownGridRowHeight(section: sectionIndex, row: row, columns: columns, count: count)
            let dimension: NSCollectionLayoutDimension = known.map { .absolute($0) } ?? .estimated(estimated)
            total += known ?? estimated
            let item = NSCollectionLayoutItem(layoutSize: .init(widthDimension: .fractionalWidth(1.0 / CGFloat(columns)), heightDimension: dimension))
            let group = NSCollectionLayoutGroup.horizontal(
                layoutSize: .init(widthDimension: .fractionalWidth(1.0), heightDimension: dimension),
                repeatingSubitem: item,
                count: columns
            )
            group.interItemSpacing = .fixed(interItemSpacing)
            rowGroups.append(group)
        }
        total += CGFloat(max(0, rows - 1)) * lineSpacing
        let column = NSCollectionLayoutGroup.vertical(
            layoutSize: .init(widthDimension: .fractionalWidth(1.0), heightDimension: .estimated(total)),
            subitems: rowGroups
        )
        column.interItemSpacing = .fixed(lineSpacing)
        let section = NSCollectionLayoutSection(group: column)
        section.interGroupSpacing = lineSpacing
        return section
    }

    /// The row's height when every item in it has a cached natural height.
    private func knownGridRowHeight(section: Int, row: Int, columns: Int, count: Int) -> CGFloat? {
        var height: CGFloat = 0
        for item in (row * columns)..<min(row * columns + columns, count) {
            guard let key = gridHeightKey(at: IndexPath(item: item, section: section)),
                  let natural = gridNaturalHeights[key] else { return nil }
            height = max(height, natural)
        }
        return height
    }

    private func buildVerticalSection(
        config: DSL.Model.Component.Collection.Layout?
    ) -> NSCollectionLayoutSection {
        let heightDimension: NSCollectionLayoutDimension
        if let itemHeight = config?.itemHeight {
            heightDimension = .absolute(itemHeight)
        } else {
            heightDimension = .estimated(config?.estimatedItemHeight ?? 44)
        }

        let itemSize = NSCollectionLayoutSize(
            widthDimension: .fractionalWidth(1.0),
            heightDimension: heightDimension
        )
        let item = NSCollectionLayoutItem(layoutSize: itemSize)

        let groupSize = NSCollectionLayoutSize(
            widthDimension: .fractionalWidth(1.0),
            heightDimension: heightDimension
        )
        let group = NSCollectionLayoutGroup.vertical(layoutSize: groupSize, subitems: [item])

        let section = NSCollectionLayoutSection(group: group)
        section.interGroupSpacing = config?.itemSpacing ?? 0

        return section
    }

    private func addSectionHeader(to section: NSCollectionLayoutSection, sectionIndex: Int = -1, gridOuterSpacing: CGFloat = 0) {
        // Global default header applies to all sections
        let hasGlobalHeader = viewModel?.component.defaultSectionHeader != nil
        // Per-section header only applies if this section's key has a matching template
        let hasPerSectionHeader = viewModel?.currentSections[safe: sectionIndex]?.entry(in: viewModel?.component.sectionHeaders) != nil
        guard hasGlobalHeader || hasPerSectionHeader else { return }

        let headerSize = NSCollectionLayoutSize(
            widthDimension: .fractionalWidth(1.0),
            heightDimension: .estimated(44)
        )
        let header = NSCollectionLayoutBoundarySupplementaryItem(
            layoutSize: headerSize,
            elementKind: UICollectionView.elementKindSectionHeader,
            alignment: .top
        )
        // Re-apply the spacing that was removed from section insets to keep the header
        // aligned with the section content edge (not the wider grid content area)
        if gridOuterSpacing > 0 {
            header.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: gridOuterSpacing, bottom: 0, trailing: gridOuterSpacing)
        }
        header.pinToVisibleBounds = viewModel?.component.properties.stickyHeaders == true
        section.boundarySupplementaryItems = [header]
    }

    private func applySectionInsets(
        to section: NSCollectionLayoutSection,
        config: DSL.Model.Component.Collection.Layout?,
        outerConfig: DSL.Model.Component.Collection.Layout?,
        sectionIndex: Int
    ) {
        var sectionInsets = config?.contentInsets?.nsDirectionalEdgeInsets ?? .zero

        // For grid layouts, the item spacing is split evenly across each item's leading/trailing
        // insets, which adds unwanted outer padding on the first and last columns.
        // Compensate by reducing section insets so items align with the content edge.
        if config?.type == .grid {
            let outerSpacing = (config?.itemSpacing ?? 0) / 2
            sectionInsets.leading = max(0, sectionInsets.leading - outerSpacing)
            sectionInsets.trailing = max(0, sectionInsets.trailing - outerSpacing)
        }

        // Add inter-section spacing from outer layout's itemSpacing
        // Apply as bottom padding so space appears between sections,
        // not between a section header and its items
        let interSectionSpacing = outerConfig?.itemSpacing ?? 0
        sectionInsets.bottom += interSectionSpacing

        section.contentInsets = sectionInsets
    }

    // MARK: - Bindings

    private func bindSections() {
        // UIKit's batch updates take 0.3 s; the layer's clock is the only way to change that.
        if let duration = viewModel?.component.properties.changes?.duration, duration > 0 {
            collectionView.layer.speed = Float(0.3 / duration)
        }
        viewModel?.sections
            .receiveOnMain()
            .sink { [weak self] newSections in
                guard let self else { return }
                // Different items → saved nested offsets no longer belong to them.
                if Self.itemScrollKeys(self.sections) != Self.itemScrollKeys(newSections) {
                    self.nestedScrollCache.reset()
                }
                self.gridHeightKeys.removeAll()
                // Heights are keyed by item content: they stay valid across
                // emissions. Only drop entries no item can use anymore.
                if self.gridNaturalHeights.count > 4 * max(64, newSections.reduce(0) { $0 + $1.items.count }) {
                    self.gridNaturalHeights.removeAll()
                }
                if self.viewModel?.component.properties.changes != nil {
                    self.animateChanges(to: newSections)
                    return
                }
                guard !self.sectionsStructurallyEqual(self.sections, newSections) else {
                    // Same shape, new item data (e.g. a cart line's quantity):
                    // push it into the live cells instead of a full reload.
                    self.sections = newSections
                    self.refreshVisibleItemData()
                    return
                }
                let oldSections = self.sections
                self.sections = newSections

                // Self-sizing: set estimated height before reloadData so the collection view
                // gets a non-zero frame on the first layout pass (needed to compute contentSize).
                if self.isSelfSizing {
                    let layoutConfig = self.resolvedLayout
                    let itemCount = newSections.reduce(0) { $0 + $1.items.count }
                    let estimatedItemHeight: CGFloat = layoutConfig?.itemHeight ?? layoutConfig?.estimatedItemHeight ?? 44
                    let isGrid = layoutConfig?.type == .grid || layoutConfig?.type == .masonry
                    let isFlow = layoutConfig?.type == .flow
                    // A grid stacks rows of `columns` items, separated by `lineSpacing`;
                    // a flow as many lines as its estimated item widths fill.
                    let rows: Int
                    if isGrid {
                        rows = Int(ceil(Double(itemCount) / Double(max(1, layoutConfig?.columns ?? 2))))
                    } else if isFlow {
                        let line = self.flowLineWidth() ?? (self.window?.bounds.width ?? UIScreen.main.bounds.width)
                        let perItem = (layoutConfig?.estimatedItemWidth ?? 80) + (layoutConfig?.itemSpacing ?? 0)
                        let perLine = max(1, Int(((line + (layoutConfig?.itemSpacing ?? 0)) / max(1, perItem)).rounded(.down)))
                        rows = itemCount == 0 ? 0 : (itemCount + perLine - 1) / perLine
                    } else {
                        rows = itemCount
                    }
                    let spacing: CGFloat = isGrid ? (layoutConfig?.lineSpacing ?? 0)
                        : isFlow ? (layoutConfig?.lineSpacing ?? layoutConfig?.itemSpacing ?? 0)
                        : (layoutConfig?.itemSpacing ?? 0)
                    let insetsHeight: CGFloat = (layoutConfig?.contentInsets?.top ?? 0) + (layoutConfig?.contentInsets?.bottom ?? 0)
                    let itemsHeight: CGFloat = CGFloat(rows) * estimatedItemHeight
                    let gapsHeight: CGFloat = CGFloat(max(0, rows - 1)) * spacing
                    let estimatedHeight: CGFloat = itemsHeight + gapsHeight + insetsHeight
                    self.selfSizingHeightConstraint?.constant = estimatedHeight
                    self.superview?.setNeedsLayout()
                    self.remeasureEnclosingCell()
                }

                // When swipe actions are defined, try to animate deletions via performBatchUpdates
                // instead of hard reload. This makes swipe-to-delete look native (the cell slides out
                // smoothly as UIKit's swipe commit animation completes).
                let hasSwipeActions = self.viewModel?.component.properties.swipeActions != nil
                if hasSwipeActions, let deletions = self.computeDeletions(from: oldSections, to: newSections), !deletions.isEmpty {
                    self.collectionView.performBatchUpdates {
                        self.collectionView.deleteItems(at: deletions)
                    }
                } else {
                    self.collectionView.reloadData()
                }

                // Fewer items: keep the offset inside the shorter content.
                let oldCount = oldSections.reduce(0) { $0 + $1.items.count }
                let newCount = newSections.reduce(0) { $0 + $1.items.count }
                if newCount < oldCount, self.collectionView.window != nil {
                    self.collectionView.layoutIfNeeded()
                    self.collectionView.clampOffsetToContent()
                }

                self.loadMoreIfShort()

                // A page requested before the items arrived (gallery opened at page N).
                if self.pendingPageIndex != nil {
                    DispatchQueue.main.async { [weak self] in
                        self?.collectionView.layoutIfNeeded()
                        self?.applyPendingPage(animated: false)
                    }
                } else {
                    DispatchQueue.main.async { [weak self] in self?.recordRestingPageIfNeeded() }
                }

                // HACK: Force layout invalidation for self-sizing horizontal cells.
                // UICollectionViewCompositionalLayout with .estimated() group dimensions
                // intermittently fails to call preferredLayoutAttributesFitting on cells,
                // leaving them stuck at the estimated width. This happens on both simulator
                // and device, especially after tab switches. Root cause unknown — likely a
                // UIKit timing issue with orthogonal scrolling sections.
                //
                // Two invalidations as a band-aid: the first runs on the next runloop tick
                // (handles the common case); the second runs 50ms later as a safety net for
                // cells that missed the first pass. The 50ms delay is arbitrary and may cause
                // a brief visual snap on slow devices. A proper fix would require understanding
                // why UIKit skips cell measurement after invalidation in certain timing windows.
                if self.cellsSelfSizeWidth {
                    DispatchQueue.main.async { [weak self] in
                        self?.collectionView.collectionViewLayout.invalidateLayout()
                    }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
                        self?.collectionView.collectionViewLayout.invalidateLayout()
                    }
                }

                // Refine height from actual contentSize after cells lay out.
                if self.isSelfSizing {
                    DispatchQueue.main.async { [weak self] in
                        self?.collectionView.layoutIfNeeded()
                        self?.syncSelfSizingHeight()
                    }
                }
            }
            .store(in: &cancellables)
    }

    /// Fingerprint an item for the diff in `computeDeletions`. Prefers the item's `id`
    /// field (stable identity) and falls back to full value stringification.
    /// The "id:" / "val:" prefix prevents accidental collisions between the two paths.
    private static func itemFingerprint(_ item: CCollectionViewModel.ItemWrapper) -> String {
        if let dict = item.data.value as? [String: Any], let id = dict["id"] {
            return "id:" + String(describing: id)
        }
        return "val:" + String(describing: item.data.value)
    }

    /// Stable identity of an item for nested-scroll memory: section key + the item's `id`
    /// when it has one, else its index path.
    static func itemScrollKey(_ item: CCollectionViewModel.ItemWrapper, sectionKey: String, indexPath: IndexPath) -> String {
        if let dict = item.data.value as? [String: Any], let id = dict["id"] {
            return sectionKey + "/id:" + String(describing: id)
        }
        return sectionKey + "/#\(indexPath.section).\(indexPath.item)"
    }

    static func itemScrollKeys(_ sections: [CCollectionViewModel.Section]) -> [String] {
        sections.enumerated().flatMap { sIdx, section in
            section.items.enumerated().map { iIdx, item in
                itemScrollKey(item, sectionKey: section.id, indexPath: IndexPath(item: iIdx, section: sIdx))
            }
        }
    }

    /// Restore the offsets of scrollables nested in `cell` for the item it now shows.
    private func restoreNestedScrollState(in cell: CCollectionCell, itemKey: String) {
        cell.scrollStateItemKey = itemKey
        cell.scrollStateGeneration = nestedScrollCache.generation
        for nested in NestedScrollOffsetCache.restorables(in: cell.contentView) {
            guard let nestedId = nested.nestedScrollStateId else { continue }
            nested.restoreNestedScrollOffset(nestedScrollCache.offset(itemKey: itemKey, nestedId: nestedId))
        }
    }

    /// Capture the offsets of scrollables nested in `cell` before it is reused.
    private func saveNestedScrollState(from cell: CCollectionCell) {
        guard let itemKey = cell.scrollStateItemKey else { return }
        for nested in NestedScrollOffsetCache.restorables(in: cell.contentView) {
            guard let nestedId = nested.nestedScrollStateId,
                  let offset = nested.nestedScrollOffset else { continue }
            nestedScrollCache.save(offset, itemKey: itemKey, nestedId: nestedId, generation: cell.scrollStateGeneration)
        }
    }

    /// The surface that actually scrolls: a horizontal shelf scrolls inside the
    /// compositional layout's orthogonal section scroller, not the collection view.
    private var primaryScrollView: UIScrollView? {
        let isHorizontal = resolvedLayout?.type == .horizontal
        guard isHorizontal, !usesNativeHorizontalPaging else { return collectionView }
        // UIKit embeds one scroll view per orthogonal section as a direct subview.
        return collectionView.subviews.lazy.compactMap { $0 as? UIScrollView }.first
    }

    private func applyRestoredOffset(_ offset: CGPoint?) {
        guard let scrollView = primaryScrollView else { return }
        scrollView.app8SetClampedContentOffset(offset ?? scrollView.app8RestOffset)
    }

    /// Compute deleted index paths between old and new sections for the delete-only case.
    /// Returns nil if the change is NOT a pure deletion (insertion, reorder, or section change).
    /// Used to drive native delete animations via performBatchUpdates when swipe actions are active.
    private func computeDeletions(
        from old: [CCollectionViewModel.Section],
        to new: [CCollectionViewModel.Section]
    ) -> [IndexPath]? {
        guard old.count == new.count else { return nil }
        var deletions: [IndexPath] = []
        for (sIdx, (oldSection, newSection)) in zip(old, new).enumerated() {
            guard oldSection.id == newSection.id else { return nil }
            // Only handle shrinking sections
            guard oldSection.items.count >= newSection.items.count else { return nil }

            // Fingerprint items: prefer the `id` field when present (stable across content edits),
            // fall back to stringifying the entire value.
            let oldIds = oldSection.items.map { Self.itemFingerprint($0) }
            let newIds = newSection.items.map { Self.itemFingerprint($0) }

            // Walk both arrays; new must be a subsequence of old.
            var oi = 0, ni = 0
            while oi < oldIds.count && ni < newIds.count {
                if oldIds[oi] == newIds[ni] {
                    oi += 1; ni += 1
                } else {
                    deletions.append(IndexPath(item: oi, section: sIdx))
                    oi += 1
                }
            }
            // Any remaining old items are deletions at the tail
            while oi < oldIds.count {
                deletions.append(IndexPath(item: oi, section: sIdx))
                oi += 1
            }
            // If we didn't consume all new items, it's a reorder/replace → fall back to reload
            guard ni == newIds.count else { return nil }
        }
        return deletions
    }

    // MARK: - Animated changes

    /// Position in the list, or identity where changes animate.
    private func cacheKey(at indexPath: IndexPath) -> String {
        if let identity = identities[safe: indexPath.section]?[safe: indexPath.item] {
            return "\(sections[indexPath.section].id)/\(identity)"
        }
        return "\(indexPath.section)-\(indexPath.item)"
    }

    /// `changes` (collections.md, "Animated Changes"): items keep their cell by identity, so rows
    /// enter, leave and move; replaced sections slide sideways when `position` changed.
    private func animateChanges(to newSections: [CCollectionViewModel.Section]) {
        guard let viewModel else { return }
        let newIdentities = newSections.map(viewModel.identities(of:))
        let oldSections = sections, oldIdentities = identities
        let position = viewModel.changesPosition, oldPosition = changesPosition
        changesPosition = position

        func apply() {
            sections = newSections
            identities = newIdentities
        }
        func settle() {
            viewModel.keepCachedViewModels(Set(sections.indices.flatMap { section in
                sections[section].items.indices.map { cacheKey(at: IndexPath(item: $0, section: section)) }
            }))
        }
        let changes = CollectionChanges(
            from: zip(oldSections, oldIdentities).map { ($0.id, $1) },
            to: zip(newSections, newIdentities).map { ($0.id, $1) }
        )
        let hadItems = oldSections.contains { !$0.items.isEmpty }
        guard let changes, hadItems, collectionView.window != nil, !UIAccessibility.isReduceMotionEnabled || changes.isEmpty else {
            apply()
            collectionView.reloadData()
            settle()
            loadMoreIfShort()
            if isSelfSizing {
                DispatchQueue.main.async { [weak self] in
                    self?.collectionView.layoutIfNeeded()
                    self?.syncSelfSizingHeight()
                }
            }
            return
        }
        if !changes.isEmpty {
            let layout = collectionView.collectionViewLayout as? SlidingCompositionalLayout
            if changes.replacesSections, let position, let oldPosition, position != oldPosition {
                layout?.slideDirection = position > oldPosition ? 1 : -1
            }
            collectionView.performBatchUpdates({
                apply()
                collectionView.deleteSections(changes.removedSections)
                collectionView.insertSections(changes.addedSections)
                collectionView.deleteItems(at: changes.removed)
                collectionView.insertItems(at: changes.added)
                for move in changes.moved { collectionView.moveItem(at: move.from, to: move.to) }
            }, completion: { _ in settle() })
            // The update took its start and end positions above; later ones do not slide.
            layout?.slideDirection = 0
        } else {
            apply()
        }
        refreshVisibleItemData()
        loadMoreIfShort()
        if isSelfSizing {
            DispatchQueue.main.async { [weak self] in
                self?.collectionView.layoutIfNeeded()
                self?.syncSelfSizingHeight()
            }
        }
    }

    /// Re-binds `item` in every visible cell to its current data. Off-screen
    /// cached cells pick theirs up on reuse (`cellForItemAt`).
    private func refreshVisibleItemData() {
        guard let viewModel else { return }
        for indexPath in collectionView.indexPathsForVisibleItems {
            guard let item = sections[safe: indexPath.section]?.items[safe: indexPath.item],
                  let cellVM = viewModel.getCachedViewModel(cacheKey(at: indexPath)) else { continue }
            viewModel.updateItemVariable(in: cellVM, with: item)
        }
    }

    /// Compare sections by structure (count, keys, item counts) to avoid redundant reloadData().
    /// Does NOT compare item data — only structural identity.
    private func sectionsStructurallyEqual(
        _ old: [CCollectionViewModel.Section],
        _ new: [CCollectionViewModel.Section]
    ) -> Bool {
        guard old.count == new.count else { return false }
        for (oldSection, newSection) in zip(old, new) {
            if oldSection.id != newSection.id { return false }
            if oldSection.items.count != newSection.items.count { return false }
        }
        return true
    }

    private func bindEmptyState() {
        viewModel?.isEmpty
            .receiveOnMain()
            .sink { [weak self] isEmpty in
                self?.updateEmptyState(isEmpty: isEmpty)
            }
            .store(in: &cancellables)
    }

    private func updateEmptyState(isEmpty: Bool) {
        if isEmpty, let emptyTemplate = viewModel?.component.emptyState {
            if emptyStateView == nil, let viewModel = viewModel {
                let result = viewModel.service.renderComponent(
                    emptyTemplate,
                    superview: contentView,
                    parentPath: viewModel.componentPath,
                    parentVariableStore: viewModel.variableStore
                )
                emptyStateView = result.view
            }
            emptyStateView?.isHidden = false
            collectionView.isHidden = true
        } else {
            emptyStateView?.isHidden = true
            collectionView.isHidden = false
        }
    }

    private func bindLoadingState() {
        viewModel?.isLoading
            .receiveOnMain()
            .sink { [weak self] isLoading in
                self?.updateLoadingState(isLoading: isLoading)
            }
            .store(in: &cancellables)
    }

    private func updateLoadingState(isLoading: Bool) {
        if isLoading, let loadingTemplate = viewModel?.component.loadingState {
            if loadingStateView == nil, let viewModel = viewModel {
                let result = viewModel.service.renderComponent(
                    loadingTemplate,
                    superview: contentView,
                    parentPath: viewModel.componentPath + ".loading",
                    parentVariableStore: viewModel.variableStore
                )
                loadingStateView = result.view
            }
            loadingStateView?.isHidden = false
            collectionView.isHidden = true
            emptyStateView?.isHidden = true
            errorStateView?.isHidden = true
        } else {
            loadingStateView?.isHidden = true
        }
    }

    private func bindErrorState() {
        viewModel?.error
            .receiveOnMain()
            .sink { [weak self] error in
                self?.updateErrorState(error: error)
            }
            .store(in: &cancellables)
    }

    private func updateErrorState(error: Error?) {
        if error != nil, let errorTemplate = viewModel?.component.errorState {
            if errorStateView == nil, let viewModel = viewModel {
                let result = viewModel.service.renderComponent(
                    errorTemplate,
                    superview: contentView,
                    parentPath: viewModel.componentPath + ".error",
                    parentVariableStore: viewModel.variableStore
                )
                errorStateView = result.view
            }
            errorStateView?.isHidden = false
            collectionView.isHidden = true
            emptyStateView?.isHidden = true
            loadingStateView?.isHidden = true
        } else {
            errorStateView?.isHidden = true
        }
    }

    // MARK: - Actions

    @objc private func handleRefresh() {
        guard let viewModel else { return refreshControl.endRefreshing() }
        viewModel.handleRefresh { [weak self] in self?.refreshControl.endRefreshing() }
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}

// MARK: - UICollectionViewDataSource

extension CCollectionView: UICollectionViewDataSource {

    func numberOfSections(in collectionView: UICollectionView) -> Int {
        sections.count
    }

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        sections[safe: section]?.items.count ?? 0
    }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        // UIKit may call this with a stale IndexPath if `sections` changed
        // out of sync with reloadData.
        guard let item = sections[safe: indexPath.section]?.items[safe: indexPath.item] else {
            return collectionView.dequeueReusableCell(withReuseIdentifier: CCollectionCell.reuseId, for: indexPath)
        }

        guard let template = viewModel?.resolveTemplate(for: item),
              let viewModel = viewModel else {
            return collectionView.dequeueReusableCell(withReuseIdentifier: CCollectionCell.reuseId, for: indexPath)
        }

        // Templates resolved by name (section templates, registry references)
        // carry their root component's id, which need not match the name
        // registered up front. Register any unseen id before dequeueing;
        // UIKit throws on an unregistered reuse identifier.
        if !registeredCellIds.contains(template.id) {
            collectionView.register(CCollectionCell.self, forCellWithReuseIdentifier: template.id)
            registeredCellIds.insert(template.id)
        }

        guard let cell = collectionView.dequeueReusableCell(
            withReuseIdentifier: template.id,
            for: indexPath
        ) as? CCollectionCell else {
            viewModel.service.context.logger.error("CCollectionView: dequeued cell for template '\(template.id)' is not a CCollectionCell — returning empty placeholder")
            return collectionView.dequeueReusableCell(withReuseIdentifier: CCollectionCell.reuseId, for: indexPath)
        }
        cell.selfSizesWidth = cellsSelfSizeWidth(inSection: indexPath.section)
        cell.heightFollowsContent = cellHeightFollowsContent(inSection: indexPath.section)
        cell.flowSizing = isFlow
            ? CCollectionCell.FlowSizing(
                lineWidth: { [weak self] in self?.flowLineWidth() },
                fixedHeight: resolvedLayout?.itemHeight
            )
            : nil
        cell.rowAlignment = tallestAlignment(section: indexPath.section)
        cell.rowItemHeight = cell.rowAlignment == nil ? nil : gridHeightKey(at: indexPath).flatMap { gridNaturalHeights[$0] }
        cell.gridRowHeight = selfSizingGridColumns(inSection: indexPath.section) != nil
            ? { [weak self] indexPath, natural, width in self?.gridRowHeight(at: indexPath, natural: natural, width: width) ?? natural }
            : nil

        let cacheKey = cacheKey(at: indexPath)
        // By identity where items move: an entering and a leaving cell never share a path.
        let parentPath = viewModel.componentPath + (identities.isEmpty ? ".cell[\(item.index)]" : ".cell[\(cacheKey)]")

        // Check for cached ViewModel
        if let cachedVM = viewModel.getCachedViewModel(cacheKey) {
            viewModel.updateItemVariable(in: cachedVM, with: item)
            cell.configure(
                reusingViewModel: cachedVM,
                template: template,
                service: viewModel.service,
                parentPath: parentPath
            )
        } else {
            let cellStore = viewModel.createCellVariableStore(for: item)
            cell.configure(
                template: template,
                variableStore: cellStore,
                service: viewModel.service,
                parentPath: parentPath,
                onViewModelCreated: { vm in
                    viewModel.cacheViewModel(vm, key: cacheKey)
                }
            )
        }

        // Bound text / visibility normally lands a main-queue hop later, after
        // UIKit measured the cell: apply it now, so the first measure is final.
        cell.applyBoundValuesNow()

        if viewModel.component.properties.inverted == true {
            cell.contentView.transform = CGAffineTransform(scaleX: 1, y: -1)
        }

        restoreNestedScrollState(
            in: cell,
            itemKey: Self.itemScrollKey(item, sectionKey: sections[indexPath.section].id, indexPath: indexPath)
        )

        // Text and isHidden bind on a later main-queue hop, after UIKit has
        // measured the cell: measure again then, and relayout if it changed.
        DispatchQueue.main.async { [weak self, weak cell] in
            guard let self, let cell else { return }
            // Off-window (a tab not selected yet, a screen rendered before it
            // is shown): measure once the collection is on a window again,
            // else the cell keeps the size it had before its text bound.
            guard cell.window != nil else {
                self.remeasureOnWindow = true
                return
            }
            // Masonry places items at fixed frames from their measured heights: check the shown cell.
            if self.isMasonry(section: indexPath.section) { return self.remeasure(cell) }
            guard cell.needsRemeasure() else { return }
            self.remeasure(cell)
        }

        return cell
    }

    // MARK: - Self-sizing grid rows

    /// Columns of a self-sizing grid section (a `grid` layout without
    /// `itemHeight` or `aspectRatio`, more than one column); nil otherwise.
    private func selfSizingGridColumns(inSection section: Int) -> Int? {
        guard let props = viewModel?.component.properties else { return nil }
        let config: DSL.Model.Component.Collection.Layout?
        switch props.layout?.type {
        case .grid:
            config = props.layout
        case .vertical, .none:
            // createMixedSectionsLayout: sectionLayouts[key] → defaultSectionLayout.
            config = sections[safe: section]?.entry(in: props.sectionLayouts) ?? props.defaultSectionLayout
        case .horizontal, .flow, .masonry:
            config = nil
        }
        if props.layout?.type == nil || props.layout?.type == .vertical, usesMixedSectionsLayout,
           config?.type == nil || config?.type == .vertical, config?.itemHeightValue == nil {
            // A self-sizing vertical section of a mixed layout: rows of one.
            return 1
        }
        guard let config, config.type == .grid, config.itemHeightValue == nil, config.aspectRatio == nil else { return nil }
        let columns = config.columns ?? 2
        return columns > 1 ? columns : nil
    }

    /// `createVerticalListLayout` builds one section per data section.
    private var usesMixedSectionsLayout: Bool {
        guard let viewModel else { return false }
        return viewModel.component.properties.defaultSectionLayout != nil
            || viewModel.component.properties.sectionLayouts != nil
            || viewModel.component.sectionHeaders != nil
    }

    /// The height of the grid row holding `indexPath`: the tallest natural
    /// height among its items (collections.md, "Self-sizing grid rows").
    ///
    /// The row's other items are measured right here (cached, else with an
    /// off-screen sizing cell), so the row is final on its first layout pass.
    /// The compositional layout forgets the self-sized heights of off-screen
    /// items whenever its layout is invalidated wholesale and falls back to
    /// `estimatedItemHeight`; relaying out each new row used to do exactly
    /// that, so every row scrolled back into view resized above the viewport
    /// and UIKit moved the offset under the finger. Only a height that
    /// changes after its first measure (the item's content changed) relays
    /// out, and only that row's items.
    private func gridRowHeight(at indexPath: IndexPath, natural: CGFloat, width: CGFloat) -> CGFloat {
        guard let columns = selfSizingGridColumns(inSection: indexPath.section) else { return natural }
        // Heights hold for one column width (a rotation or resize remeasures).
        gridSectionWidths[indexPath.section] = width
        guard let key = gridHeightKey(at: indexPath) else { return natural }
        let count = sections[safe: indexPath.section]?.items.count ?? 0
        let row = indexPath.item / columns
        let wasKnown = knownGridRowHeight(section: indexPath.section, row: row, columns: columns, count: count)
        gridNaturalHeights[key] = natural
        var rowHeight = natural
        for item in (row * columns)..<min(row * columns + columns, count) where item != indexPath.item {
            if let siblingKey = gridHeightKey(at: IndexPath(item: item, section: indexPath.section)),
               let height = gridNaturalHeights[siblingKey] {
                rowHeight = max(rowHeight, height)
            }
        }
        // The row's items come into view together. Once all of them have
        // measured (or the content changed), place the row at its fixed
        // height. A row already placed at this height needs nothing.
        let isKnown = knownGridRowHeight(section: indexPath.section, row: row, columns: columns, count: count)
        if let isKnown, wasKnown.map({ abs($0 - isKnown) > 0.5 }) ?? true {
            scheduleGridLayoutRebuild()
        }
        return rowHeight
    }

    /// One wholesale relayout per main-queue turn. Harmless to the rows
    /// already measured: they come back at their cached heights.
    private func scheduleGridLayoutRebuild() {
        guard !gridLayoutRebuildScheduled else { return }
        gridLayoutRebuildScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.gridLayoutRebuildScheduled = false
            self.layoutInvalidationCount += 1
            self.collectionView.collectionViewLayout.invalidateLayout()
        }
    }

    /// Identity of the item at `indexPath` for the height cache: section,
    /// template, the item's data and the column width.
    private func gridHeightKey(at indexPath: IndexPath) -> String? {
        guard let width = gridSectionWidths[indexPath.section] else { return nil }
        let base: String
        if let memo = gridHeightKeys[indexPath] {
            base = memo
        } else {
            guard let section = sections[safe: indexPath.section],
                  let item = section.items[safe: indexPath.item] else { return nil }
            let template = viewModel?.resolveTemplate(for: item)?.id ?? ""
            base = section.id + "|" + template + "|" + Self.contentFingerprint(item.data)
            gridHeightKeys[indexPath] = base
        }
        return base + "|" + String(Int((width * 2).rounded()))
    }


    /// The item's data, order-independent (dictionary order is not stable).
    private static func contentFingerprint(_ value: AnyCodableValue) -> String {
        if JSONSerialization.isValidJSONObject(value.value),
           let data = try? JSONSerialization.data(withJSONObject: value.value, options: [.sortedKeys, .fragmentsAllowed]),
           let string = String(data: data, encoding: .utf8) {
            return string
        }
        return String(describing: value.value)
    }

    /// `cell`'s content changed size after it was laid out: measure it again.
    /// Self-sizing rows are placed from the height cache, so update the cache
    /// (which relays out that row); other cells relayout on their own.
    func remeasure(_ cell: UICollectionViewCell) {
        guard let indexPath = collectionView.indexPath(for: cell) else { return }
        if let cell = cell as? CCollectionCell, selfSizingGridColumns(inSection: indexPath.section) != nil {
            let width = cell.bounds.width
            _ = gridRowHeight(at: indexPath, natural: cell.measureNaturalHeight(width: width), width: width)
        } else if let cell = cell as? CCollectionCell, isMasonry(section: indexPath.section) {
            let width = cell.bounds.width
            noteMeasuredHeight(at: indexPath, natural: cell.measureNaturalHeight(width: width), width: width)
        } else {
            scheduleRemeasure([indexPath])
        }
    }

    /// Relayout `indexPaths` on the next main-queue turn, together, without
    /// invalidating the rest of the layout (a wholesale invalidation drops
    /// every off-screen self-sized height back to the estimate).
    func scheduleRemeasure(_ indexPaths: [IndexPath]) {
        guard !indexPaths.isEmpty else { return }
        let wasEmpty = pendingRemeasure.isEmpty
        pendingRemeasure.formUnion(indexPaths)
        guard wasEmpty else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let counts = (0..<self.collectionView.numberOfSections).map { self.collectionView.numberOfItems(inSection: $0) }
            let valid = self.pendingRemeasure.filter { $0.section < counts.count && $0.item < counts[$0.section] }
            self.pendingRemeasure.removeAll()
            guard !valid.isEmpty else { return }
            self.layoutInvalidationCount += 1
            let context = UICollectionViewLayoutInvalidationContext()
            context.invalidateItems(at: Array(valid))
            self.collectionView.collectionViewLayout.invalidateLayout(with: context)
        }
    }

    func collectionView(
        _ collectionView: UICollectionView,
        viewForSupplementaryElementOfKind kind: String,
        at indexPath: IndexPath
    ) -> UICollectionReusableView {
        let empty = { collectionView.dequeueReusableSupplementaryView(ofKind: kind, withReuseIdentifier: Self.emptyHeaderId, for: indexPath) }
        guard kind == UICollectionView.elementKindSectionHeader,
              let viewModel = viewModel,
              indexPath.section < sections.count else {
            return empty()
        }

        let section = sections[indexPath.section]
        let sectionKey = section.key
        let headerTemplate = section.entry(in: viewModel.component.sectionHeaders)
                          ?? viewModel.component.defaultSectionHeader

        guard let headerTemplate else { return empty() }

        // A screen update can bring header templates the setup never saw;
        // UIKit throws on an unregistered reuse identifier (see cells).
        let headerId = headerTemplate.templateId ?? headerTemplate.id
        if !registeredHeaderIds.contains(headerId) {
            collectionView.register(CCollectionHeaderView.self,
                                    forSupplementaryViewOfKind: UICollectionView.elementKindSectionHeader,
                                    withReuseIdentifier: headerId)
            registeredHeaderIds.insert(headerId)
        }

        guard let header = collectionView.dequeueReusableSupplementaryView(
            ofKind: kind,
            withReuseIdentifier: headerId,
            for: indexPath
        ) as? CCollectionHeaderView else {
            viewModel.service.context.logger.error("CCollectionView: dequeued header for template '\(headerTemplate.templateId ?? headerTemplate.id)' is not a CCollectionHeaderView — returning empty placeholder")
            return empty()
        }

        // "section" is defined as a dictionary so {{section.key}} works via member access.
        let sectionStore = ScopedVariableStore(parent: viewModel.variableStore)
        do {
            let sectionData: [String: Any] = [
                "key": section.key,
                "items": section.items.map { $0.data.value ?? NSNull() },
                "$index": indexPath.section
            ]
            try sectionStore.defineVariable(
                name: "section",
                definition: VariableDefinition(type: .object, initialValue: sectionData)
            )
        } catch {
            viewModel.service.context.logger.error("Failed to inject section variables: \(error)")
        }

        header.configure(
            template: headerTemplate,
            variableStore: sectionStore,
            service: viewModel.service,
            parentPath: viewModel.componentPath + ".header[\(indexPath.section)]"
        )

        return header
    }
}

// MARK: - UICollectionViewDelegate

extension CCollectionView: UICollectionViewDelegate {

    func collectionView(_ collectionView: UICollectionView, shouldHighlightItemAt indexPath: IndexPath) -> Bool {
        !((collectionView as? App8CollectionView)?.touchStoppedMovingAncestor ?? false)
    }

    func collectionView(_ collectionView: UICollectionView, shouldSelectItemAt indexPath: IndexPath) -> Bool {
        !((collectionView as? App8CollectionView)?.touchStoppedMovingAncestor ?? false)
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        viewModel?.handleSelection(at: indexPath)
    }

    func collectionView(
        _ collectionView: UICollectionView,
        didEndDisplaying cell: UICollectionViewCell,
        forItemAt indexPath: IndexPath
    ) {
        NativeVisibility.invalidate()
        guard let cell = cell as? CCollectionCell else { return }
        saveNestedScrollState(from: cell)
    }

    func collectionView(
        _ collectionView: UICollectionView,
        willDisplay cell: UICollectionViewCell,
        forItemAt indexPath: IndexPath
    ) {
        // A `native` component in the cell may now be on screen.
        NativeVisibility.invalidate()
        // `repeat` loops in a cell scrolled (back) into view run again (animations.md).
        RepeatLoopRestart.restart(in: cell.contentView)
        // A horizontal section's embedded scroller may be new (once per run loop).
        if !orthogonalIndicatorsScheduled {
            orthogonalIndicatorsScheduled = true
            DispatchQueue.main.async { [weak self] in
                self?.orthogonalIndicatorsScheduled = false
                self?.applyOrthogonalScrollIndicators()
            }
        }
    }

    func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
        isScrollingFromVariable = false
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        // The user took over from a variable-driven scroll.
        isScrollingFromVariable = false
        dragStartPage = usesVerticalPaging ? verticalPage(at: scrollView.contentOffset.y) : nil
        // A deceleration towards a page of an earlier frame was caught: the
        // release picks a page of the current one.
        if pageRealign != nil { pageRealign = PageRealign(restLength: nil) }
        // The user took over; don't snap back to a restored offset.
        pendingRestoreToken = nil
    }

    /// Vertical pager whose page is not the frame (spacing, insets, a fixed
    /// item height): snap to a page, never more than one from where the drag
    /// started; a flick turns one page in its direction.
    func scrollViewWillEndDragging(_ scrollView: UIScrollView, withVelocity velocity: CGPoint, targetContentOffset: UnsafeMutablePointer<CGPoint>) {
        guard usesVerticalPaging, !usesNativeVerticalPaging, collectionView.numberOfSections > 0 else { return }
        let length = verticalPageLength
        let count = collectionView.numberOfItems(inSection: 0)
        guard length > 0, count > 0 else { return }
        let start = dragStartPage ?? verticalPage(at: scrollView.contentOffset.y)
        let flicked = abs(velocity.y) > 0.3 ? start + (velocity.y > 0 ? 1 : -1) : verticalPage(at: scrollView.contentOffset.y)
        let page = max(0, min(count - 1, max(start - 1, min(start + 1, flicked))))
        let top = scrollView.contentInset.top
        let maxY = scrollView.contentSize.height + scrollView.contentInset.bottom - scrollView.bounds.height
        targetContentOffset.pointee.y = max(-top, min(CGFloat(page) * length - top, maxY))
        dragStartPage = nil
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate { realignPageAfterScrollIfNeeded() }
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        realignPageAfterScrollIfNeeded()
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        // Native pager: the page index comes from the collection view's own offset.
        if usesNativeHorizontalPaging {
            handlePageChange(position: scrollView.contentOffset.x, pageLength: scrollView.bounds.width)
        } else if usesVerticalPaging {
            handlePageChange(position: scrollView.contentOffset.y + scrollView.contentInset.top, pageLength: verticalPageLength)
        }
        // Offset is adjusted for contentInset so it reads 0 at the rest position.
        if let outputVar = viewModel?.component.properties.scrollOffsetVariable {
            let isHorizontal = resolvedLayout?.type == .horizontal
            let rawOffset = isHorizontal ? scrollView.contentOffset.x : scrollView.contentOffset.y
            // The adjusted inset: a list under the status bar rests at minus
            // the safe area as well as its own inset (0.7.27; before, the
            // value read minus the top safe area at rest).
            let inset = isHorizontal ? scrollView.adjustedContentInset.left : scrollView.adjustedContentInset.top
            let offset = rawOffset + inset
            try? viewModel?.variableStore.setValue(name: outputVar, value: offset)
        }

        loadMoreIfNearEnd()
    }

    /// A query's page that does not fill the list leaves nothing to scroll, so the next one is
    /// asked for when the rows are in. Once for each number of rows: a failed page is not asked for again and again.
    private func loadMoreIfShort() {
        guard viewModel?.isFedByQuery == true, resolvedLayout?.type != .horizontal else { return }
        let count = (0..<collectionView.numberOfSections).reduce(0) { $0 + collectionView.numberOfItems(inSection: $1) }
        guard count != rowsAtShortCheck else { return }
        rowsAtShortCheck = count
        guard count > 0 else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.window != nil, self.bounds.height > 0 else { self?.rowsAtShortCheck = nil; return }
            self.collectionView.layoutIfNeeded()
            self.loadMoreIfNearEnd()
        }
    }

    private func loadMoreIfNearEnd() {
        let scrollView: UIScrollView = collectionView
        guard let pagination = viewModel?.component.properties.pagination,
              pagination.isOn else { return }

        let threshold = pagination.screens.map { CGFloat($0) * scrollView.bounds.height }
            ?? CGFloat(pagination.threshold ?? 5) * 44 // rough estimate
        let contentHeight = scrollView.contentSize.height
        let scrollPosition = scrollView.contentOffset.y + scrollView.bounds.height

        if scrollPosition > contentHeight - threshold {
            viewModel?.handleLoadMore()
        }
    }
}

// MARK: - NestedScrollStateRestorable

extension CCollectionView: NestedScrollStateRestorable {

    var nestedScrollStateId: String? { layoutModeId }

    var nestedScrollOffset: CGPoint? { primaryScrollView?.contentOffset }

    func restoreNestedScrollOffset(_ offset: CGPoint?) {
        // A list placed by a variable (a page, `scrollToItem`) is placed by it
        // again: a saved offset (or the rest position when none) would undo
        // it (0.7.27; before, a list in a cell opened at its start).
        if placesFromVariables() { return }
        // Apply now (same-shape data: the layout is already valid), then once more
        // after the reparent-triggered sections delivery, which `bindSections`
        // receives on a later main-queue turn and may reload / resize the content.
        restoreTokenCounter += 1
        let token = restoreTokenCounter
        pendingRestoreToken = token
        applyRestoredOffset(offset)
        DispatchQueue.main.async { [weak self] in
            guard let self, self.pendingRestoreToken == token else { return }
            self.pendingRestoreToken = nil
            self.collectionView.layoutIfNeeded()
            self.applyRestoredOffset(offset)
        }
    }
}

// MARK: - App8CollectionView

/// A collection view that, as a horizontal pager, does not begin its pan for a
/// mostly vertical drag, so an enclosing gesture (zoom dismiss) can take it.
final class App8CollectionView: UICollectionView {
    var refusesVerticalPans = false

    /// `touchDelay: false`: a drag that starts on a control still scrolls.
    var cancelsControlTouches = false
    override func touchesShouldCancel(in view: UIView) -> Bool {
        cancelsControlTouches || super.touchesShouldCancel(in: view)
    }
    /// The part of the list the keyboard covers while a field in it has the
    /// focus (collections.md, "The keyboard"): added to the bottom inset.
    var keyboardRoom: CGFloat = 0 {
        didSet {
            let delta = keyboardRoom - oldValue
            guard abs(delta) > 0.01 else { return }
            contentInset.bottom += delta
            verticalScrollIndicatorInsets.bottom += delta
        }
    }

    // MARK: Touches that stop a moving parent

    /// The current touch began while an enclosing scroll view was still
    /// moving (decelerating, or bouncing back from a pull). That touch stops
    /// the parent, like any touch on a moving scroll view, and must not also
    /// select an item: a pull on a screen, released and touched again while
    /// it bounced back, opened the item under the finger.
    private(set) var touchStoppedMovingAncestor = false
    private var lastTouchTimestamp: TimeInterval = -1

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        // Hit-testing runs at touch-down, before the parent's pan stops it;
        // the cell's own touchesBegan may come later (delaysContentTouches).
        if hit != nil, let event, event.type == .touches, event.timestamp != lastTouchTimestamp {
            lastTouchTimestamp = event.timestamp
            touchStoppedMovingAncestor = Self.hasMovingAncestor(self)
        }
        return hit
    }

    /// An enclosing scroll view that is decelerating or out of its bounds
    /// (rubber-banding after a pull).
    static func hasMovingAncestor(_ view: UIView) -> Bool {
        var current = view.superview
        while let v = current {
            if let sv = v as? UIScrollView, sv.isDecelerating || isRubberBanding(sv) { return true }
            current = v.superview
        }
        return false
    }

    static func isRubberBanding(_ sv: UIScrollView) -> Bool {
        let inset = sv.adjustedContentInset
        let minY = -inset.top, minX = -inset.left
        let maxY = max(minY, sv.contentSize.height + inset.bottom - sv.bounds.height)
        let maxX = max(minX, sv.contentSize.width + inset.right - sv.bounds.width)
        let o = sv.contentOffset
        return o.y < minY - 1 || o.y > maxY + 1 || o.x < minX - 1 || o.x > maxX + 1
    }

    /// A vertical list that should stay at its top rest position when its
    /// adjusted inset changes while nobody scrolled it: a tab's screen is laid
    /// out off-window (no safe area, offset 0) or with its navigation bar still
    /// hidden, and only then gets the status bar + bar (+ large title) inset.
    /// UIKit keeps the old offset, so the first ~100pt (the screen's header)
    /// sat under the bar until the user nudged the list.
    var keepsTopRestOnInsetChange = false
    /// Adjusted top inset, and its safe-area part, last seen.
    private var lastAdjustedTop: CGFloat = 0
    private var lastSystemTop: CGFloat = 0

    /// Called in the layout pass when the frame's height is not the one of
    /// the previous pass (0 on the first one), before the layout runs.
    var onFrameHeightChange: ((_ previous: CGFloat, _ height: CGFloat) -> Void)?
    private var lastLayoutHeight: CGFloat = 0

    /// Tests only: stands in for a touch, which a unit test cannot produce.
    var scrollGestureForTesting: (dragging: Bool, decelerating: Bool)?
    override var isDragging: Bool { scrollGestureForTesting?.dragging ?? super.isDragging }
    override var isDecelerating: Bool { scrollGestureForTesting?.decelerating ?? super.isDecelerating }

    /// Called after a layout pass in which the frame's size changed: a list
    /// in a cell gets its size from the cell's layout, after its own pass.
    var onSizeChange: (() -> Void)?
    private var lastLayoutSize: CGSize = .zero

    override func layoutSubviews() {
        defer {
            // A horizontal section's own scroll view (UIKit's) takes the same delay.
            if !delaysContentTouches {
                for case let embedded as UIScrollView in subviews where embedded.delaysContentTouches { embedded.delaysContentTouches = false }
            }
            // A rail held past its range (scrollToItem clamp false): UIKit's layout reset it.
            if OrthogonalOverscroll.holding {
                for case let embedded as UIScrollView in subviews { OrthogonalOverscroll.reapply(embedded) }
            }
            if bounds.size != lastLayoutSize {
                lastLayoutSize = bounds.size
                if bounds.width > 0, bounds.height > 0, let onSizeChange {
                    DispatchQueue.main.async(execute: onSizeChange)
                }
            }
        }
        let height = bounds.height
        if abs(height - lastLayoutHeight) > 0.01 {
            let previous = lastLayoutHeight
            lastLayoutHeight = height
            onFrameHeightChange?(previous, height)
        }
        super.layoutSubviews()
    }

    override func adjustedContentInsetDidChange() {
        super.adjustedContentInsetDidChange()
        let newTop = adjustedContentInset.top
        // Only a safe-area change (bars, status bar): a DSL `contentInsets.top`
        // change keeps the offset it always had.
        let systemTop = newTop - contentInset.top
        defer { lastAdjustedTop = newTop; lastSystemTop = systemTop }
        guard keepsTopRestOnInsetChange, abs(systemTop - lastSystemTop) > 0.5,
              !isTracking, !isDragging, !isDecelerating,
              abs(contentOffset.y + lastAdjustedTop) < 0.5 else { return }
        contentOffset.y = -newTop
    }

    /// Bring the offset back inside the content after it shrank (items
    /// removed while scrolled down): otherwise the list shows an empty
    /// stretch past its end, or nothing at all, until the user scrolls.
    func clampOffsetToContent() {
        guard keepsTopRestOnInsetChange, !isTracking, !isDragging, !isDecelerating else { return }
        let inset = adjustedContentInset
        let maxY = max(-inset.top, contentSize.height + inset.bottom - bounds.height)
        if contentOffset.y > maxY + 0.5 {
            contentOffset.y = maxY
        }
    }

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer === panGestureRecognizer {
            if refusesVerticalPans {
                let v = panGestureRecognizer.velocity(in: self)
                if contentSize.height <= bounds.height + 1, abs(v.y) > abs(v.x) { return false }
            }
            // A pan from the leading screen edge is the back / dismiss gesture,
            // over a pager or a rail alike (navigation.md, "Swipe back").
            if BackSwipeEdge.claims(panGestureRecognizer, in: self) { return false }
        }
        return super.gestureRecognizerShouldBegin(gestureRecognizer)
    }

    static let edgeWidth: CGFloat = BackSwipeEdge.width
}


// MARK: - The keyboard (collections.md, "The keyboard")

extension CCollectionView {
    /// A vertical list that scrolls itself takes a focused field in its cells
    /// or headers above the keyboard, as a scroll view does. One sized to its
    /// content in a scroll view leaves it to that scroll view.
    fileprivate func followKeyboard(_ viewModel: CCollectionViewModel) {
        guard keyboardFollower == nil else { return }
        keyboardFollower = KeyboardFollower(
            scrollView: collectionView, content: collectionView, context: viewModel.service.context,
            isActive: { [weak self] in
                guard let self, let props = self.viewModel?.component.properties else { return false }
                return props.layout?.type != .horizontal && self.collectionView.isScrollEnabled && !self.isSelfSizing
            },
            room: { [weak self] in self?.collectionView.keyboardRoom ?? 0 },
            setRoom: { [weak self] in self?.collectionView.keyboardRoom = $0 },
            placement: { [weak self] in self?.viewModel?.component.properties.keyboardScroll ?? KeyboardScroll() })
    }
}

// MARK: - Reorder (collections.md, "Reorder")

/// A drag of one item: where it started, where it stands, the lifted cell.
struct ReorderDrag {
    let from: IndexPath
    var at: IndexPath
    weak var cell: UICollectionViewCell?
    var autoscroll: CADisplayLink?
    var location: CGPoint = .zero
}

extension CCollectionView: UIGestureRecognizerDelegate {

    /// A long press on an item, and a press on its handle that starts at once.
    fileprivate func installReorderGestures() {
        guard viewModel?.component.properties.reorder != nil, reorderGestures.isEmpty else { return }
        let press = UILongPressGestureRecognizer(target: self, action: #selector(handleReorderGesture(_:)))
        press.minimumPressDuration = 0.4
        press.delegate = self
        let handle = UILongPressGestureRecognizer(target: self, action: #selector(handleReorderGesture(_:)))
        handle.minimumPressDuration = 0
        handle.delegate = self
        handle.name = "app8.reorder.handle"
        collectionView.addGestureRecognizer(press)
        collectionView.addGestureRecognizer(handle)
        reorderGestures = [press, handle]
    }

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard reorderGestures.contains(where: { $0 === gestureRecognizer }) else {
            return super.gestureRecognizerShouldBegin(gestureRecognizer)
        }
        guard viewModel?.reorderEnabled == true, reorderDrag == nil else { return false }
        let point = gestureRecognizer.location(in: collectionView)
        guard let indexPath = collectionView.indexPathForItem(at: point) else { return false }
        if gestureRecognizer.name == "app8.reorder.handle" {
            return touchIsOnHandle(point, at: indexPath)
        }
        return true
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        false
    }

    /// The point lies on the item's `handle` component (by id).
    private func touchIsOnHandle(_ point: CGPoint, at indexPath: IndexPath) -> Bool {
        guard let id = viewModel?.component.properties.reorder?.handle, !id.isEmpty,
              let cell = collectionView.cellForItem(at: indexPath) else { return false }
        let local = collectionView.convert(point, to: cell)
        var hit = cell.hitTest(local, with: nil)
        while let view = hit, view !== cell {
            if view.accessibilityIdentifier == id { return true }
            hit = view.superview
        }
        return false
    }

    @objc fileprivate func handleReorderGesture(_ gesture: UILongPressGestureRecognizer) {
        let point = gesture.location(in: collectionView)
        switch gesture.state {
        case .began:
            guard let indexPath = collectionView.indexPathForItem(at: point),
                  collectionView.beginInteractiveMovementForItem(at: indexPath) else {
                gesture.state = .cancelled
                return
            }
            let cell = collectionView.cellForItem(at: indexPath)
            reorderDrag = ReorderDrag(from: indexPath, at: indexPath, cell: cell, location: point)
            lift(cell, true)
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            let link = CADisplayLink(target: self, selector: #selector(reorderAutoscroll))
            link.add(to: .main, forMode: .common)
            reorderDrag?.autoscroll = link
            collectionView.updateInteractiveMovementTargetPosition(point)
        case .changed:
            reorderDrag?.location = point
            collectionView.updateInteractiveMovementTargetPosition(point)
        case .ended:
            finishReorder(commit: true)
        default:
            finishReorder(commit: false)
        }
    }

    private func finishReorder(commit: Bool) {
        guard let drag = reorderDrag else { return }
        drag.autoscroll?.invalidate()
        if commit { collectionView.endInteractiveMovement() } else { collectionView.cancelInteractiveMovement() }
        lift(drag.cell, false)
        reorderDrag = nil
        // A move across sections: once UIKit has put the cells down, each gets
        // the view model of the item now at its place (they are cached by place).
        if movedAcrossSections {
            movedAcrossSections = false
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                guard let self, self.reorderDrag == nil else { return }
                self.viewModel?.clearViewModelCache()
                UIView.performWithoutAnimation { self.collectionView.reloadData() }
            }
        }
    }

    /// The lifted item: 1.03 times its size, with a shadow.
    private func lift(_ cell: UICollectionViewCell?, _ up: Bool) {
        guard let cell else { return }
        UIView.animate(withDuration: 0.2, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
            cell.transform = up ? CGAffineTransform(scaleX: 1.03, y: 1.03) : .identity
            cell.layer.shadowColor = UIColor.black.cgColor
            cell.layer.shadowOpacity = up ? 0.18 : 0
            cell.layer.shadowRadius = up ? 12 : 0
            cell.layer.shadowOffset = CGSize(width: 0, height: up ? 6 : 0)
        }
        cell.layer.zPosition = up ? 1 : 0
    }

    /// Near the collection's edges the list scrolls under the finger, faster the closer it is.
    @objc private func reorderAutoscroll() {
        guard let drag = reorderDrag else { return }
        let horizontal = viewModel?.component.properties.layout?.type == .horizontal
        let visible = CGRect(origin: collectionView.contentOffset, size: collectionView.bounds.size)
        let edge: CGFloat = 60
        let p = drag.location
        var step: CGFloat = 0
        if horizontal {
            if p.x < visible.minX + edge { step = -(edge - (p.x - visible.minX)) / 4 }
            if p.x > visible.maxX - edge { step = (edge - (visible.maxX - p.x)) / 4 }
        } else {
            if p.y < visible.minY + edge { step = -(edge - (p.y - visible.minY)) / 4 }
            if p.y > visible.maxY - edge { step = (edge - (visible.maxY - p.y)) / 4 }
        }
        guard step != 0 else { return }
        let inset = collectionView.adjustedContentInset
        var offset = collectionView.contentOffset
        if horizontal {
            offset.x = min(max(-inset.left, offset.x + step), max(-inset.left, collectionView.contentSize.width + inset.right - visible.width))
        } else {
            offset.y = min(max(-inset.top, offset.y + step), max(-inset.top, collectionView.contentSize.height + inset.bottom - visible.height))
        }
        guard offset != collectionView.contentOffset else { return }
        let moved = CGPoint(x: offset.x - collectionView.contentOffset.x, y: offset.y - collectionView.contentOffset.y)
        collectionView.contentOffset = offset
        reorderDrag?.location = CGPoint(x: p.x + moved.x, y: p.y + moved.y)
        collectionView.updateInteractiveMovementTargetPosition(reorderDrag!.location)
    }

    func collectionView(_ collectionView: UICollectionView, canMoveItemAt indexPath: IndexPath) -> Bool {
        viewModel?.reorderEnabled == true
    }

    func collectionView(_ collectionView: UICollectionView, moveItemAt sourceIndexPath: IndexPath, to destinationIndexPath: IndexPath) {
        if sourceIndexPath.section != destinationIndexPath.section || sections.count > 1 {
            // Across sections (collections.md, "Across sections"): the view model
            // sends the new sections; every cell binds to its place again.
            guard sections.indices.contains(sourceIndexPath.section), sections.indices.contains(destinationIndexPath.section),
                  sections[sourceIndexPath.section].items.indices.contains(sourceIndexPath.item) else { return }
            var source = sections[sourceIndexPath.section].items
            let moved = source.remove(at: sourceIndexPath.item)
            var target = sourceIndexPath.section == destinationIndexPath.section ? source : sections[destinationIndexPath.section].items
            target.insert(moved, at: min(destinationIndexPath.item, target.count))
            let s = sections
            sections[sourceIndexPath.section] = CCollectionViewModel.Section(key: s[sourceIndexPath.section].key, items: sourceIndexPath.section == destinationIndexPath.section ? target : source, definition: s[sourceIndexPath.section].definition)
            sections[destinationIndexPath.section] = CCollectionViewModel.Section(key: s[destinationIndexPath.section].key, items: target, definition: s[destinationIndexPath.section].definition)
            if identities.indices.contains(sourceIndexPath.section), identities.indices.contains(destinationIndexPath.section),
               identities[sourceIndexPath.section].indices.contains(sourceIndexPath.item) {
                let id = identities[sourceIndexPath.section].remove(at: sourceIndexPath.item)
                identities[destinationIndexPath.section].insert(id, at: min(destinationIndexPath.item, identities[destinationIndexPath.section].count))
            }
            let (from, to) = (sourceIndexPath, destinationIndexPath)
            movedAcrossSections = true
            let alive = viewModel?.serviceLiveness()
            DispatchQueue.main.async { [weak self] in
                guard alive?() == true else { return }
                self?.viewModel?.commitReorder(from: from, to: to)
                // UIKit has moved the cells with their view models, which are cached
                // by place: every cell gets a fresh one for the item now at its place.
                DispatchQueue.main.async {
                    self?.viewModel?.clearViewModelCache()
                    UIView.performWithoutAnimation { self?.collectionView.reloadData() }
                }
            }
            return
        }
        guard sourceIndexPath.section == destinationIndexPath.section,
              sections.indices.contains(sourceIndexPath.section) else { return }
        // UIKit has moved the cell: the sections follow before anything reloads.
        let s = sourceIndexPath.section
        var items = sections[s].items
        guard items.indices.contains(sourceIndexPath.item), items.indices.contains(destinationIndexPath.item) else { return }
        let moved = items.remove(at: sourceIndexPath.item)
        items.insert(moved, at: destinationIndexPath.item)
        sections[s] = CCollectionViewModel.Section(key: sections[s].key, items: items, definition: sections[s].definition)
        // With `changes`, view models are keyed by item identity: the identities move too.
        if identities.indices.contains(s), identities[s].indices.contains(sourceIndexPath.item), identities[s].indices.contains(destinationIndexPath.item) {
            let id = identities[s].remove(at: sourceIndexPath.item)
            identities[s].insert(id, at: destinationIndexPath.item)
        }
        let (from, to) = (sourceIndexPath.item, destinationIndexPath.item)
        let alive = viewModel?.serviceLiveness()
        DispatchQueue.main.async { [weak self] in
            // The screen's service may be gone one turn later.
            guard alive?() == true else { return }
            self?.viewModel?.commitReorder(from: from, to: to)
            // Item view models are cached by index: the moved cells still hold
            // their old places' models. Bind every cell to its place again.
            DispatchQueue.main.async { UIView.performWithoutAnimation { self?.collectionView.reloadData() } }
        }
    }

    /// Items stay in their section; each new place gives a light tap.
    func collectionView(_ collectionView: UICollectionView, targetIndexPathForMoveOfItemFromOriginalIndexPath originalIndexPath: IndexPath,
                        atCurrentIndexPath currentIndexPath: IndexPath, toProposedIndexPath proposedIndexPath: IndexPath) -> IndexPath {
        // Across sections only with `acrossSections`, and only into a section that accepts the item.
        var target = proposedIndexPath.section == originalIndexPath.section ? proposedIndexPath : currentIndexPath
        if proposedIndexPath.section != originalIndexPath.section, viewModel?.component.properties.reorder?.acrossSections == true,
           sections.indices.contains(originalIndexPath.section), sections[originalIndexPath.section].items.indices.contains(originalIndexPath.item),
           viewModel?.reorderAccepts(sections[originalIndexPath.section].items[originalIndexPath.item].data.value, intoSection: proposedIndexPath.section) == true {
            target = proposedIndexPath
        }
        if reorderDrag != nil, target != reorderDrag?.at {
            reorderDrag?.at = target
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        }
        return target
    }
}

/// `scrollToItem` `clamp: false` on a horizontal section: UIKit's own scroll
/// view of the section keeps its offset within its content (and sets its
/// insets on each layout), so the room is made with its content inset, set
/// again after each layout of the collection, and given back when a finger
/// takes it (it then bounces back, as a plain scroll view does).
@MainActor
enum OrthogonalOverscroll {
    private struct Hold { weak var scroller: UIScrollView?; var base: UIEdgeInsets; var inset: UIEdgeInsets; var x: CGFloat }
    private static var holds: [ObjectIdentifier: Hold] = [:]
    private static var watched: Set<ObjectIdentifier> = []
    static var holding: Bool { !holds.isEmpty }

    static func hold(_ scroller: UIScrollView, at x: CGFloat) {
        let key = ObjectIdentifier(scroller)
        holds = holds.filter { $0.value.scroller != nil }
        let base = holds[key]?.base ?? scroller.contentInset
        let low = -base.left, high = scroller.contentSize.width + base.right - scroller.bounds.width
        guard x < low - 0.25 || x > max(low, high) + 0.25 else {
            release(scroller)
            return
        }
        var inset = base
        if x < low { inset.left = -x }
        if x > high { inset.right = base.right + (x - max(low, high)) }
        holds[key] = Hold(scroller: scroller, base: base, inset: inset, x: x)
        scroller.contentInset = inset
        if !watched.contains(key) {
            watched.insert(key)
            scroller.panGestureRecognizer.addTarget(Releaser.shared, action: #selector(Releaser.pan(_:)))
        }
    }

    static func reapply(_ scroller: UIScrollView) {
        guard let hold = holds[ObjectIdentifier(scroller)], hold.scroller === scroller, !scroller.isTracking else { return }
        if scroller.contentInset != hold.inset { scroller.contentInset = hold.inset }
        if abs(scroller.contentOffset.x - hold.x) > 0.25, !scroller.isDecelerating {
            scroller.contentOffset = CGPoint(x: hold.x, y: scroller.contentOffset.y)
        }
    }

    static func release(_ scroller: UIScrollView) {
        guard let hold = holds.removeValue(forKey: ObjectIdentifier(scroller)) else { return }
        scroller.contentInset = hold.base
    }

    @MainActor final class Releaser: NSObject {
        static let shared = Releaser()
        @objc func pan(_ g: UIPanGestureRecognizer) {
            guard g.state == .began, let scroller = g.view as? UIScrollView else { return }
            OrthogonalOverscroll.release(scroller)
        }
    }
}
