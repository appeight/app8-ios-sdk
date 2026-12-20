import UIKit

// MARK: - Component Definition

extension DSL.Model.Component {

    struct Collection {
        typealias C = CollectionContent
        typealias Entity = ConcreteEntity<C>
    }
}

// MARK: - Properties

extension DSL.Model.Component.Collection {

    /// Animated changes (collections.md): present means data changes animate by item identity.
    struct Changes: Decodable, Sendable {
        let itemId: String?     // Item key that identifies it. Default "id"
        let position: String?   // Expression: where the shown content sits among its siblings (a tab index)
        let duration: Double?   // Seconds. Default: UIKit's
    }

    struct SectionDefinition: Decodable, Sendable {
        let key: String               // May be an expression: "items-{{tab}}"
        let data: String              // Expression: "{{settingsItems}}"
        let templateName: String?     // Optional single template reference
        let groupBy: String?          // Splits the data into a section per group, as `properties.groupBy`
        let templateKey: String?      // Optional heterogeneous key path e.g. "item.type"
        /// Reorder across sections (collections.md, "Across sections", 0.7.27):
        /// an expression over the dragged `item`; false refuses it here.
        var accepts: String? = nil
    }

    struct Properties: Decodable, Sendable {
        // Data source — mutually exclusive; precedence: sectionDefinitions > data
        let data: String?                          // Dynamic: "{{users}}"
        let query: String?                         // Query variable (a name, or an expression giving one), operations.md
        let sectionDefinitions: [SectionDefinition]?  // Multi-source sections, each bound to a different variable

        // Layout
        /// `var`: also read from `content.layout` when it carries a collection
        /// `type` (see `CollectionContent.init(from:)`).
        var layout: Layout?

        // Templates
        let templateName: String?   // Single template reference: "userCard"
        let templateKey: String?    // Heterogeneous: "item.type"

        // Selection
        let selection: Selection?

        // Sections
        let groupBy: String?        // Dynamic grouping of a single data source by expression
        let stickyHeaders: Bool?

        // Clipping
        let clipsToBounds: Bool?        // Controls clipsToBounds on the UICollectionView. Default: true when stickyHeaders, false otherwise.

        // Features
        let pullToRefresh: Bool?
        let pagination: Pagination?
        let changes: Changes?
        let inverted: Bool?

        // Section-level layout (for orthogonal scrolling within sections)
        var defaultSectionLayout: Layout?   // Fallback layout applied to all sections
        var sectionLayouts: [String: Layout]?  // Per-section overrides keyed by SectionDefinition.key

        // Scroll tracking
        let scrollOffsetVariable: String?  // Variable name to write scroll offset to

        // Swipe actions (vertical layouts only)
        let swipeActions: SwipeActions?

        /// Keeps an item in view (collections.md, "Scroll to an Item"). Since 0.7.27.
        let scrollToItem: ScrollToItem?

        /// Items the user drags into a new order (collections.md, "Reorder"). Since 0.7.27.
        let reorder: Reorder?

        /// How an on-screen keyboard is dismissed while the list scrolls (as on a scroll view). Since 0.7.27.
        let keyboardDismissMode: DSL.Model.Component.ScrollView.Properties.KeyboardDismissMode?
        /// `false`: touches reach the items at once, and a drag that starts on a button still scrolls. Since 0.7.27.
        let touchDelay: Bool?
        /// Where a focused field comes to rest above the keyboard (collections.md, "The keyboard"). Since 0.7.27.
        let keyboardScroll: KeyboardScroll?
    }

    /// `reorder`: `enabled` (boolean or expression, default true), `handle`
    /// (the id of a component in the item that starts a drag at once; a long
    /// press on the item always does), `onReorder` (actions with
    /// `reorder.items`, `reorder.from`, `reorder.to`, `reorder.id` in scope).
    struct Reorder: Decodable, Sendable {
        let enabled: String?
        let handle: String?
        let onReorder: [DSL.Model.Action]
        /// Items move between sections too (0.7.27).
        let acrossSections: Bool
        /// Whether a section takes the dragged `item` (with `section` in scope),
        /// for every section; a definition's own `accepts` comes first.
        let accepts: String?

        private enum CodingKeys: String, CodingKey { case enabled, handle, onReorder, acrossSections, accepts }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            enabled = try c.decodeScalarOrExpressionIfPresent(forKey: .enabled)
            handle = try? c.decodeIfPresent(String.self, forKey: .handle)
            acrossSections = (try? c.decodeIfPresent(Bool.self, forKey: .acrossSections)) == true
            accepts = try? c.decodeScalarOrExpressionIfPresent(forKey: .accepts)
            onReorder = (try c.decodeIfPresent(DSL.Model.ActionList.self, forKey: .onReorder))?.actions ?? []
        }
    }

    /// `scrollToItem`: `id` (expression) matched with the items' identity,
    /// `position` and `animated`. Lenient: a mistyped field is its default,
    /// a value that is not an object is no `scrollToItem`.
    struct ScrollToItem: Decodable, Sendable {
        enum Position: String, Sendable { case center, start, end, visible }
        let id: String?
        /// A section's key instead of `id`: the section's header (its first
        /// item without one) is put at `position`.
        let section: String?
        let position: Position
        let animated: Bool
        /// Points added to the resting place `position` gives, before it is
        /// held within the list's range: a number or an expression (0.7.27).
        let offset: String?
        /// `false`: the resting place may lie past the list's range, as
        /// `setContentOffset` allows (0.7.27). Default true.
        let clamp: Bool

        init(id: String?, section: String? = nil, position: Position = .center, animated: Bool = true, offset: String? = nil, clamp: Bool = true) {
            self.id = id
            self.section = section
            self.position = position
            self.animated = animated
            self.offset = offset
            self.clamp = clamp
        }

        private enum CodingKeys: String, CodingKey { case id, section, position, animated, offset, clamp }

        init(from decoder: Decoder) throws {
            guard let c = try? decoder.container(keyedBy: CodingKeys.self) else {
                self.init(id: nil)
                return
            }
            let id: String?
            if let s = try? c.decode(String.self, forKey: .id) { id = s }
            else if let i = try? c.decode(Int.self, forKey: .id) { id = String(i) }
            else if let d = try? c.decode(Double.self, forKey: .id) { id = String(d) }
            else { id = nil }
            let position = (try? c.decode(String.self, forKey: .position)).flatMap(Position.init(rawValue:)) ?? .center
            let section = try? c.decode(String.self, forKey: .section)
            let offset: String?
            if let d = try? c.decode(Double.self, forKey: .offset) { offset = String(d) }
            else { offset = try? c.decode(String.self, forKey: .offset) }
            self.init(id: section == nil ? id : nil, section: section, position: position,
                      animated: (try? c.decode(Bool.self, forKey: .animated)) ?? true, offset: offset,
                      clamp: (try? c.decode(Bool.self, forKey: .clamp)) ?? ((try? c.decode(String.self, forKey: .clamp)) != "false"))
        }
    }

    // MARK: - Swipe Actions

    struct SwipeActions: Decodable, Sendable {
        let leading: [SwipeAction]?
        let trailing: [SwipeAction]?
        let allowFullSwipe: Bool?  // Default: true — first action triggers on full swipe
    }

    struct SwipeAction: Decodable, Sendable {
        let title: String?
        let systemImage: String?      // SF Symbol name
        let backgroundColor: String?  // Hex color, e.g. "#FF3B30"
        let style: Style?
        let action: DSL.Model.Action?

        enum Style: String, Decodable, Sendable {
            case normal, destructive
        }
    }

    struct Layout: Decodable, Sendable {
        let type: LayoutType?

        // Spacing
        let itemSpacing: CGFloat?
        let lineSpacing: CGFloat?
        /// Numbers or expressions per side (0.7.27): see `CCollectionView.resolve(_:)`.
        var contentInsets: EdgeInsets?

        /// Section layouts only: a card behind the section's items (collections.md,
        /// "Section Backgrounds"). Since 0.7.26.
        var background: SectionBackground?

        /// `flow`: where each line sits: "leading" | "center" | "trailing"
        /// (collections.md, "Flow"). Since 0.7.25.
        let lineAlignment: String?

        // Grid specific
        /// A number, or (masonry, 0.7.27) an expression worked out on every layout pass.
        let columnsValue: ColumnCount?
        var columns: Int? { columnsValue?.count }

        /// `masonry` (0.7.27): what the shortest column counts (collections.md, "Masonry").
        let balance: Balance?
        /// `masonry` (0.7.27): a lone item one column wide, or as wide as the list.
        let singleItem: SingleItem?
        /// `itemHeight: "tallest"` (0.7.27): where a shorter item sits in its section.
        let itemAlignment: ItemAlignment?
        let minItemWidth: CGFloat?
        let rows: Int?

        // Item sizing
        /// Number, or `"fill"` (horizontal: the collection's frame minus insets).
        var itemWidthValue: FillableLength?
        var itemHeightValue: FillableLength?
        /// Whether `contentInsets`, `itemWidth` or `itemHeight` holds an
        /// expression, worked out on every layout pass (0.7.27).
        var hasExpressions: Bool {
            contentInsets?.expressions.isEmpty == false || itemWidthValue?.expression != nil || itemHeightValue?.expression != nil
        }
        /// Fixed item width; nil for `"fill"` / unset.
        var itemWidth: CGFloat? { itemWidthValue?.points }
        var itemHeight: CGFloat? { itemHeightValue?.points }
        var itemWidthFill: Bool { itemWidthValue?.isFill == true }
        var itemWidthAuto: Bool { if case .auto = itemWidthValue { return true }; return false }
        var itemHeightFill: Bool { itemHeightValue?.isFill == true }
        /// `itemHeight: "tallest"` (0.7.27): the section as tall as its tallest item.
        var itemHeightTallest: Bool { if case .tallest = itemHeightValue { return true }; return false }
        let aspectRatio: CGFloat?
        let estimatedItemHeight: CGFloat?
        /// Estimated width for self-sizing horizontal cells. When set, cells determine their own width.
        let estimatedItemWidth: CGFloat?

        // Scroll behavior
        let separatorStyle: SeparatorStyle?
        let pagingEnabled: Bool?
        let snapToItem: Bool?
        let pagingStyle: PagingStyle?
        let showsScrollIndicator: Bool?
        let scrollEnabled: Bool?

        // Page tracking (for carousels/sliders)
        let currentPageVariable: String?  // Plain variable name (e.g. "currentPage") to update with current page index

        private enum CodingKeys: String, CodingKey {
            case type, itemSpacing, lineSpacing, lineAlignment, contentInsets, background, minItemWidth, rows
            case columnsValue = "columns"
            case balance, singleItem, itemAlignment
            case itemWidthValue = "itemWidth"
            case itemHeightValue = "itemHeight"
            case aspectRatio, estimatedItemHeight, estimatedItemWidth, separatorStyle, pagingEnabled
            case snapToItem, pagingStyle, showsScrollIndicator, scrollEnabled, currentPageVariable
        }

        /// A number of points or `"fill"`.
        enum FillableLength: Decodable, Sendable {
            case points(CGFloat)
            case fill
            /// `itemWidth: "auto"`: as wide as the content (self-sizing, hugging). Since 0.7.9.
            case auto
            /// `itemHeight: "tallest"` on a horizontal list (0.7.27).
            case tallest
            /// `"{{…}}"`: a number worked out on every layout pass (0.7.27).
            case expression(String)

            var points: CGFloat? { if case .points(let p) = self { return p }; return nil }
            var expression: String? { if case .expression(let e) = self { return e }; return nil }
            var isFill: Bool { if case .fill = self { return true }; return false }

            init(from decoder: Decoder) throws {
                let c = try decoder.singleValueContainer()
                if let n = try? c.decode(Double.self) { self = .points(CGFloat(n)); return }
                let s = try c.decode(String.self).trimmingCharacters(in: .whitespaces)
                if s == "fill" { self = .fill; return }
                if s == "auto" { self = .auto; return }
                if s == "tallest" { self = .tallest; return }
                if s.contains("{{") { self = .expression(s); return }
                if let n = Double(s) { self = .points(CGFloat(n)); return }
                throw DecodingError.dataCorruptedError(in: c, debugDescription: "Expected a number, \"fill\" or \"auto\", got \"\(s)\"")
            }
        }

        enum LayoutType: String, Decodable, Sendable {
            case vertical, horizontal, grid
            /// Items as wide as their content, wrapped into lines. Since 0.7.25.
            case flow
            /// Columns, each item at its natural height in the shortest one. Since 0.7.27.
            case masonry
        }

        /// A column count: a number, or an expression (`"{{wide ? 3 : 2}}"`).
        enum ColumnCount: Decodable, Sendable {
            case number(Int)
            case expression(String)

            var count: Int? { if case .number(let n) = self { return n }; return nil }

            init(from decoder: Decoder) throws {
                let c = try decoder.singleValueContainer()
                if let n = try? c.decode(Double.self) { self = .number(Int(n)); return }
                self = .expression(try c.decode(String.self))
            }
        }

        enum Balance: String, SafeEnumCodable, Sendable {
            case height, items, unknown
            static var unknownCase: Self { .unknown }
        }

        enum SingleItem: String, SafeEnumCodable, Sendable {
            case column, fill, unknown
            static var unknownCase: Self { .unknown }
        }

        enum ItemAlignment: String, SafeEnumCodable, Sendable {
            case top, center, bottom, stretch, unknown
            static var unknownCase: Self { .unknown }
        }

        enum SeparatorStyle: String, Decodable, Sendable {
            case none, full, inset
        }

        enum PagingStyle: String, Decodable, Sendable {
            case continuous         // .continuous - smooth scrolling
            case paging             // .groupPaging - snap to leading edge
            case pagingCentered     // .groupPagingCentered - snap to center
        }
    }

    struct SectionBackground: Decodable, Sendable {
        /// `style.material` as on a view.
        var style: DSL.Model.Style.View?
        /// Between the card's edges and the items.
        let padding: EdgeInsets?
    }

    struct Selection: Decodable, Sendable {
        let mode: SelectionMode?
        let binding: String?         // "{{selectedIds}}"

        enum SelectionMode: String, Decodable, Sendable {
            case none, single, multiple
        }
    }

    struct Pagination: Decodable, Sendable {
        /// On whenever `pagination` is present, unless this is false.
        let enabled: Bool?
        let threshold: Int?
        /// Distance from the end in screens (the list's own height); wins over `threshold`.
        let screens: Double?

        var isOn: Bool { enabled != false }
    }

    struct EdgeInsets: Decodable, Sendable {
        var top: CGFloat?
        var left: CGFloat?
        var bottom: CGFloat?
        var right: CGFloat?
        /// Sides given as expressions (`"{{wide ? 24 : 16}}"`), by side name. Since 0.7.27.
        var expressions: [String: String] = [:]

        init(top: CGFloat?, left: CGFloat?, bottom: CGFloat?, right: CGFloat?) {
            self.top = top; self.left = left; self.bottom = bottom; self.right = right
        }

        private enum CodingKeys: String, CodingKey { case top, left, bottom, right }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            var expressions: [String: String] = [:]
            func side(_ key: CodingKeys) -> CGFloat? {
                if let n = try? c.decodeIfPresent(Double.self, forKey: key) { return CGFloat(n) }
                if let s = try? c.decodeIfPresent(String.self, forKey: key) {
                    if s.contains("{{") { expressions[key.rawValue] = s; return nil }
                    return Double(s).map { CGFloat($0) }
                }
                return nil
            }
            top = side(.top); left = side(.left); bottom = side(.bottom); right = side(.right)
            self.expressions = expressions
        }

        var nsDirectionalEdgeInsets: NSDirectionalEdgeInsets {
            NSDirectionalEdgeInsets(
                top: top ?? 0,
                leading: left ?? 0,
                bottom: bottom ?? 0,
                trailing: right ?? 0
            )
        }
    }
}

// MARK: - Template Reference

extension DSL.Model.Component.Collection {

    /// Template can be either a string reference or an inline component
    enum TemplateRef: Decodable, Sendable {
        case reference(String)
        case inline(DSL.Model.Component.`Any`)

        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if let ref = try? container.decode(String.self) {
                self = .reference(ref)
            } else {
                self = .inline(try container.decode(DSL.Model.Component.`Any`.self))
            }
        }
    }
}

// MARK: - Content

struct CollectionContent: DSL.Model.Component.EntityContent, DSL.Model.StatefulContent, DSL.Model.VariablesHolder, DSL.Model.EventTriggersHolder {
    typealias Properties = DSL.Model.Component.Collection.Properties
    typealias Style = DSL.Model.Style.Collection
    typealias StateType = DSL.Model.State<Properties, Style>

    var properties: Properties
    var style: Style?
    let layout: DSL.Model.Layout?
    let actions: [DSL.Model.ActionTrigger: [DSL.Model.Action]]?
    let analytics: [DSL.Model.ActionTrigger: DSL.Model.AnalyticsBinding]?
    let defaultStateName: String?
    var states: [String: StateType]?
    let triggers: [DSL.Model.Trigger: String]?
    let variables: [String: VariableDefinition]?
    let navigationBar: DSL.Model.NavigationBar?

    /// `properties.isHidden`.
    let hiddenFlag: String?
    /// `interaction` (components.md): read for collections too since 0.7.27; before, a
    /// collection ignored it (enabled, clipsToBounds, zIndex).
    let interaction: DSL.Model.Interaction?
    let hiddenAnimation: DSL.Model.Animation?

    // Event triggers
    let onEvent: [DSL.Model.EventTrigger]?

    // Template definitions (inline or referenced)
    var template: DSL.Model.Component.`Any`?
    var templates: [String: DSL.Model.Component.Collection.TemplateRef]?

    // State views
    var emptyState: DSL.Model.Component.`Any`?
    var loadingState: DSL.Model.Component.`Any`?
    var errorState: DSL.Model.Component.`Any`?

    // Section header
    var defaultSectionHeader: DSL.Model.Component.`Any`?
    var sectionHeaders: [String: DSL.Model.Component.`Any`]?

    // Not used for collection (items come from data/templates)
    @SafeArrayDecodable
    var children: [DSL.Model.Component.`Any`] = []

    // MARK: - Decodable

    enum CodingKeys: String, CodingKey {
        case properties, style, layout, actions, analytics, defaultStateName, states, triggers, variables, navigationBar, onEvent
        case template, templates, emptyState, loadingState, errorState, defaultSectionHeader, sectionHeaders, children
        case interaction
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)

        properties = try c.decode(Properties.self, forKey: .properties)
        hiddenFlag = HiddenFlagDecoding.decode(from: c, propertiesKey: .properties)
        hiddenAnimation = HiddenFlagDecoding.decodeAnimation(from: c, propertiesKey: .properties)
        interaction = try? c.decodeIfPresent(DSL.Model.Interaction.self, forKey: .interaction)
        style = try c.decodeIfPresent(Style.self, forKey: .style)
        layout = try c.decodeIfPresent(DSL.Model.Layout.self, forKey: .layout)
        // The collection layout (`type: vertical|horizontal|grid`, spacing, item
        // size…) belongs in `properties.layout`; `content.layout` positions the
        // collection. Accept the collection layout at `content.layout` too — a
        // positioning layout has no `type`, so the two never clash.
        if properties.layout == nil,
           let collectionLayout = try? c.decodeIfPresent(DSL.Model.Component.Collection.Layout.self, forKey: .layout),
           collectionLayout.type != nil {
            properties.layout = collectionLayout
        }
        navigationBar = try c.decodeIfPresent(DSL.Model.NavigationBar.self, forKey: .navigationBar)

        if let rawAnalytics = try c.decodeIfPresent([String: DSL.Model.AnalyticsBinding].self, forKey: .analytics) {
            var converted: [DSL.Model.ActionTrigger: DSL.Model.AnalyticsBinding] = [:]
            for (key, value) in rawAnalytics {
                if let trigger = DSL.Model.ActionTrigger(rawValue: key) {
                    converted[trigger] = value
                }
            }
            analytics = converted.isEmpty ? nil : converted
        } else {
            analytics = nil
        }

        if let rawActions = try c.decodeIfPresent([String: DSL.Model.ActionList].self, forKey: .actions) {
            var converted: [DSL.Model.ActionTrigger: [DSL.Model.Action]] = [:]
            for (key, value) in rawActions {
                if let trigger = DSL.Model.ActionTrigger(rawValue: key) {
                    converted[trigger] = value.actions
                }
            }
            actions = converted.isEmpty ? nil : converted
        } else {
            actions = nil
        }

        defaultStateName = try c.decodeIfPresent(String.self, forKey: .defaultStateName)
        states = try c.decodeIfPresent([String: StateType].self, forKey: .states)
        variables = try c.decodeIfPresent([String: VariableDefinition].self, forKey: .variables)
        onEvent = try c.decodeIfPresent([DSL.Model.EventTrigger].self, forKey: .onEvent)

        if let rawTriggers = try c.decodeIfPresent([String: String].self, forKey: .triggers) {
            var converted: [DSL.Model.Trigger: String] = [:]
            for (key, value) in rawTriggers {
                if let trigger = DSL.Model.Trigger(rawValue: key) {
                    converted[trigger] = value
                }
            }
            triggers = converted.isEmpty ? nil : converted
        } else {
            triggers = nil
        }

        // Collection-specific
        template = try Self.decodeTemplate(c, forKey: .template, userInfo: decoder.userInfo)
        templates = try c.decodeIfPresent([String: DSL.Model.Component.Collection.TemplateRef].self, forKey: .templates)
        emptyState = try c.decodeIfPresent(DSL.Model.Component.`Any`.self, forKey: .emptyState)
        loadingState = try c.decodeIfPresent(DSL.Model.Component.`Any`.self, forKey: .loadingState)
        errorState = try c.decodeIfPresent(DSL.Model.Component.`Any`.self, forKey: .errorState)
        defaultSectionHeader = try c.decodeIfPresent(DSL.Model.Component.`Any`.self, forKey: .defaultSectionHeader)
        sectionHeaders = try c.decodeIfPresent([String: DSL.Model.Component.`Any`].self, forKey: .sectionHeaders)

        if let children = try c.decodeIfPresent(SafeArrayDecodable<DSL.Model.Component.`Any`>.self, forKey: .children) {
            _children = children
        }
    }

    /// Decodes an inline item template, supplying an `id` when the author left
    /// it out (every component needs one; a template's is only a cell reuse key).
    private static func decodeTemplate(
        _ c: KeyedDecodingContainer<CodingKeys>,
        forKey key: CodingKeys,
        userInfo: [CodingUserInfoKey: Any]
    ) throws -> DSL.Model.Component.`Any`? {
        guard let raw = try c.decodeIfPresent(JSONValue.self, forKey: key) else { return nil }
        guard case .object(var object) = raw, object["id"] == nil else {
            return try c.decodeIfPresent(DSL.Model.Component.`Any`.self, forKey: key)
        }
        object["id"] = .string("template")
        let decoder = JSONDecoder()
        if let logger = userInfo[.app8Logger] as? A8Log { decoder.userInfo[.app8Logger] = logger }
        return try decoder.decode(DSL.Model.Component.`Any`.self, from: JSONEncoder().encode(JSONValue.object(object)))
    }

    // MARK: - Style Resolution

    mutating func resolveStateStylePointers(resolver: (String) -> (any DSL.Model.Style.Entity)?) {
        properties.defaultSectionLayout?.background?.style?.resolveStylePointers(resolver: resolver)
        for key in properties.sectionLayouts?.keys.map({ $0 }) ?? [] {
            properties.sectionLayouts?[key]?.background?.style?.resolveStylePointers(resolver: resolver)
        }

        if var statesDict = states {
            for (stateName, var state) in statesDict {
                if var stateStyle = state.style {
                    if !stateStyle.isResolved() {
                        stateStyle.resolveStylePointers(resolver: resolver)
                        state.setResolvedStyle(stateStyle)
                        statesDict[stateName] = state
                    }
                }
            }
            states = statesDict
        }

        // Resolve inline template styles
        if var tmpl = template {
            tmpl.resolveStylePointers(resolver: resolver)
            template = tmpl
        }

        // Resolve heterogeneous templates
        if var tmpls = templates {
            for (key, ref) in tmpls {
                if case .inline(var component) = ref {
                    component.resolveStylePointers(resolver: resolver)
                    tmpls[key] = .inline(component)
                }
            }
            templates = tmpls
        }

        // Resolve state views
        if var empty = emptyState {
            empty.resolveStylePointers(resolver: resolver)
            emptyState = empty
        }
        if var loading = loadingState {
            loading.resolveStylePointers(resolver: resolver)
            loadingState = loading
        }
        if var error = errorState {
            error.resolveStylePointers(resolver: resolver)
            errorState = error
        }

        // Resolve section header
        if var header = defaultSectionHeader {
            header.resolveStylePointers(resolver: resolver)
            defaultSectionHeader = header
        }

        // Resolve per-section headers
        if var headers = sectionHeaders {
            for (key, var header) in headers {
                header.resolveStylePointers(resolver: resolver)
                headers[key] = header
            }
            sectionHeaders = headers
        }
    }
}
