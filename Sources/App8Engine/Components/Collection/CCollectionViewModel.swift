import UIKit
import Combine

@MainActor
final class CCollectionViewModel: CBaseViewModel<CollectionContent> {

    // MARK: - Types

    struct Section {
        let key: String
        let items: [ItemWrapper]
        /// The section definition this group was made from, when that definition has `groupBy`.
        var definition: String?

        /// Unique in the collection: groups of two definitions may share a key.
        var id: String { definition.map { "\($0)/\(key)" } ?? key }

        /// This section's entry in a map by section key: its own, else its definition's.
        func entry<Value>(in map: [String: Value]?) -> Value? {
            map?[key] ?? definition.flatMap { map?[$0] }
        }
    }

    struct ItemWrapper {
        let index: Int
        let data: AnyCodableValue
        let templateKey: String?
        /// Section-level template name override (from SectionDefinition.template)
        let sectionTemplate: String?

        init(index: Int, data: AnyCodableValue, templateKey: String?, sectionTemplate: String? = nil) {
            self.index = index
            self.data = data
            self.templateKey = templateKey
            self.sectionTemplate = sectionTemplate
        }
    }

    // MARK: - Published State

    private let sectionsSubject = CurrentValueSubject<[Section], Never>([])
    var sections: AnyPublisher<[Section], Never> {
        sectionsSubject.eraseToAnyPublisher()
    }

    var currentSections: [Section] {
        sectionsSubject.value
    }

    private let isEmptySubject = CurrentValueSubject<Bool, Never>(true)
    var isEmpty: AnyPublisher<Bool, Never> {
        isEmptySubject.eraseToAnyPublisher()
    }

    private let isLoadingSubject = CurrentValueSubject<Bool, Never>(false)
    var isLoading: AnyPublisher<Bool, Never> {
        isLoadingSubject.eraseToAnyPublisher()
    }

    private let errorSubject = CurrentValueSubject<Error?, Never>(nil)
    var error: AnyPublisher<Error?, Never> {
        errorSubject.eraseToAnyPublisher()
    }

    /// Set loading state (can be called from actions)
    func setLoading(_ loading: Bool) {
        isLoadingSubject.send(loading)
        if loading {
            errorSubject.send(nil) // Clear error when loading starts
        }
    }

    /// Set error state (can be called from actions)
    func setError(_ error: Error?) {
        errorSubject.send(error)
        if error != nil {
            isLoadingSubject.send(false) // Stop loading on error
        }
    }

    // MARK: - Private State

    private var dataSubscription: AnyCancellable?
    private var sectionsSubscription: AnyCancellable?
    private var lastDataExpression: String?

    // MARK: - Setup

    override func setup() {
        super.setup()
        observeDataSource()
    }

    // MARK: - Data Source Observation

    private func observeDataSource() {
        defer { observeQuery() }
        if component.properties.query != nil, component.properties.sectionDefinitions == nil {
            refreshData()
            return
        }

        if let sectionDefs = component.properties.sectionDefinitions {
            observeStaticSections(sectionDefs)
            return
        }

        if let dataExpression = component.properties.data {
            lastDataExpression = dataExpression
            refreshData()

            dataSubscription = variableStore.anyVariableChanged
                .sink { [weak self] variableName in
                    guard let self = self else { return }
                    if self.expressionMightDependOn(variableName) {
                        self.refreshData()
                    }
                }
        } else {
            sectionsSubject.send([])
            isEmptySubject.send(true)
        }
    }

    // MARK: - Query (operations.md)

    private var querySubscription: AnyCancellable?
    private var finishSubscription: AnyCancellable?

    var isFedByQuery: Bool { queryName != nil }

    private var queryName: String? {
        component.properties.query.map { $0.contains("{{") ? "\(resolveProperty($0))" : $0 }
    }

    private var queryState: [String: Any]? {
        queryName.flatMap { variableStore.getValue(name: $0) as? [String: Any] }
    }

    private func observeQuery() {
        guard let raw = component.properties.query else { return }
        let reads = ExpressionDependencies.names(in: [raw]) ?? []
        // With `sectionDefinitions` the sections bring the items, and the query only loads.
        guard component.properties.sectionDefinitions == nil else { return }
        showQueryStatus()
        querySubscription = variableStore.anyVariableChanged
            .sink { [weak self] name in
                guard let self, name.isEmpty || name == self.queryName || reads.contains(name) else { return }
                self.refreshData()
                self.showQueryStatus()
            }
    }

    /// The view shows whichever of list, loading, empty and error was sent last, so the one to show goes last.
    private func showQueryStatus() {
        guard let state = queryState else { return }
        let loading = state["status"] as? String == "loading"
        let failed = state["status"] as? String == "failed" && component.errorState != nil
        if !loading { isLoadingSubject.send(false) }
        if !failed { errorSubject.send(nil) }
        let empty = currentSections.allSatisfy { $0.items.isEmpty }
        isEmptySubject.send(empty && !loading && !failed && state["status"] as? String != "idle")
        if loading { isLoadingSubject.send(true) }
        if failed { errorSubject.send(QueryFailure()) }
    }

    private struct QueryFailure: Error {}

    /// Observe multiple independent section data sources
    private func observeStaticSections(_ defs: [DSL.Model.Component.Collection.SectionDefinition]) {
        let buildSections: () -> [Section] = { [weak self] in
            guard let self = self else { return [] }
            return defs.flatMap { def -> [Section] in
                let resolved = self.resolveProperty(def.data)
                let rawItems: [AnyCodableValue]
                if let array = resolved as? [Any] {
                    rawItems = array.map { AnyCodableValue(value: $0) }
                } else if let array = resolved as? [AnyCodableValue] {
                    rawItems = array
                } else if let dict = resolved as? [String: Any] {
                    // Single object — wrap in array so it renders as one cell
                    rawItems = [AnyCodableValue(value: dict)]
                } else {
                    rawItems = []
                }
                let wrapped = rawItems.enumerated().map { index, item in
                    ItemWrapper(
                        index: index,
                        data: item,
                        templateKey: self.resolveTemplatKeyForSectionItem(item, sectionDef: def),
                        sectionTemplate: def.templateName
                    )
                }
                let key = def.key.contains("{{") ? "\(self.resolveProperty(def.key))" : def.key
                guard let groupBy = def.groupBy else { return [Section(key: key, items: wrapped)] }
                return self.groupItems(wrapped, by: groupBy).map { Section(key: $0.key, items: $0.items, definition: key) }
            }
        }

        // Every variable the section expressions read — not just the leading
        // identifier: `{{filter(allProducts, wishlist.includes(item.handle))}}`
        // depends on `allProducts` AND `wishlist`. (Taking the text before the
        // first "." gave "filter(allProducts, wishlist", which matched no
        // variable, so the section never rebuilt: un-hearting a wishlist card
        // left it on screen.) nil (an unparsable expression) reacts to all.
        // A bare `data: "listings"` (no braces) still names its variable.
        let relevantVars: Set<String>? = ExpressionDependencies.names(in: defs.map(\.data) + defs.map(\.key).filter { $0.contains("{{") } + defs.compactMap(\.groupBy).filter { $0.contains("{{") }).map { names in
            names.union(defs.filter { !$0.data.contains("{{") }.compactMap { extractRootVariableName(from: $0.data) })
        }

        let initial = buildSections()
        sectionsSubject.send(initial)
        isEmptySubject.send(initial.flatMap { $0.items }.isEmpty)

        sectionsSubscription = variableStore.anyVariableChanged
            .filter { variableName in
                // Empty string = reparent signal, always process.
                guard !variableName.isEmpty else { return true }
                // Unparsable expression: pass everything through as a safe fallback.
                guard let relevantVars else { return true }
                return relevantVars.contains(variableName)
            }
            .sink { [weak self] _ in
                guard let self = self else { return }
                let updated = buildSections()
                self.sectionsSubject.send(updated)
                self.isEmptySubject.send(updated.flatMap { $0.items }.isEmpty)
            }
    }

    /// Extract root variable name from an expression string.
    /// "{{listings}}" → "listings", "{{item.posts}}" → "item", "listings" → "listings"
    private func extractRootVariableName(from expression: String) -> String? {
        var expr = expression.trimmingCharacters(in: .whitespaces)
        if expr.hasPrefix("{{") && expr.hasSuffix("}}") {
            expr = String(expr.dropFirst(2).dropLast(2)).trimmingCharacters(in: .whitespaces)
        }
        guard !expr.isEmpty else { return nil }
        let root = expr.prefix(while: { $0 != "." && $0 != "[" })
        return root.isEmpty ? nil : String(root)
    }

    /// Resolve template key for a section item using the section's templateKey override
    private func resolveTemplatKeyForSectionItem(
        _ item: AnyCodableValue,
        sectionDef: DSL.Model.Component.Collection.SectionDefinition
    ) -> String? {
        // If section defines a templateKey, use it; otherwise fall back to global templateKey
        let keyPath = sectionDef.templateKey ?? component.properties.templateKey
        guard let keyPath = keyPath else { return nil }
        let path = keyPath.replacingOccurrences(of: "item.", with: "")
        guard let value = valueAtKeyPath(item.value, keyPath: path) else { return nil }
        if let str = value as? String { return str }
        if let bool = value as? Bool { return bool ? "true" : "false" }
        if let num = value as? NSNumber { return num.stringValue }
        return "\(value)"
    }

    /// Check if a variable change might affect the current data expression
    private func expressionMightDependOn(_ variableName: String) -> Bool {
        // Empty name is the reparent signal (a reused cell's store moved to a new
        // parent): `item` may now be different, so always re-resolve. Without this,
        // a nested `data: {{item.x}}` collection keeps the previous cell's items.
        guard !variableName.isEmpty else { return true }
        guard let expression = lastDataExpression else { return false }
        return expression.contains(variableName)
    }

    /// Refresh data from the data source expression
    private func refreshData() {
        let resolved: Any
        if component.properties.query != nil, component.properties.sectionDefinitions == nil {
            resolved = queryState?["data"] ?? NSNull()
        } else if let dataExpression = component.properties.data {
            resolved = resolveProperty(dataExpression)
        } else {
            return
        }

        if let array = resolved as? [Any] {
            let items = array.map { AnyCodableValue(value: $0) }
            updateItems(items)
        } else if let array = resolved as? [AnyCodableValue] {
            updateItems(array)
        } else {
            sectionsSubject.send([])
            isEmptySubject.send(true)
        }
    }

    private func updateItems(_ items: [AnyCodableValue]) {
        let wrapped = items.enumerated().map { index, item in
            ItemWrapper(
                index: index,
                data: item,
                templateKey: resolveTemplateKey(for: item)
            )
        }

        let sections: [Section]
        if let groupBy = component.properties.groupBy {
            sections = groupItems(wrapped, by: groupBy)
        } else {
            sections = [Section(key: "", items: wrapped)]
        }

        sectionsSubject.send(sections)
        isEmptySubject.send(sections.flatMap { $0.items }.isEmpty)
    }

    /// Resolve template key from item data for heterogeneous collections
    private func resolveTemplateKey(for item: AnyCodableValue) -> String? {
        guard let keyPath = component.properties.templateKey else { return nil }

        // templateKey is like "item.type"; extract the path after "item.".
        let path = keyPath.replacingOccurrences(of: "item.", with: "")
        guard let value = valueAtKeyPath(item.value, keyPath: path) else { return nil }
        if let str = value as? String { return str }
        if let bool = value as? Bool { return bool ? "true" : "false" }
        if let num = value as? NSNumber { return num.stringValue }
        return "\(value)"
    }

    /// Group items by a key expression
    private func groupItems(_ items: [ItemWrapper], by expression: String) -> [Section] {
        var groups: [String: [ItemWrapper]] = [:]
        var groupOrder: [String] = []

        for item in items {
            let key = evaluateGroupKey(expression, item: item)
            if groups[key] == nil {
                groupOrder.append(key)
            }
            groups[key, default: []].append(item)
        }

        return groupOrder.compactMap { key in
            guard let items = groups[key] else { return nil }
            return Section(key: key, items: items)
        }
    }

    /// Evaluate groupBy expression with item context
    private func evaluateGroupKey(_ expression: String, item: ItemWrapper) -> String {
        let cellStore = ScopedVariableStore(parent: variableStore)
        injectItemVariables(into: cellStore, item: item)

        do {
            let context = VariableContext(store: cellStore)
            let propertyResolver = PropertyResolver()
            // A bare path (`item.category`, as collections.md writes it) is an expression too.
            let source = expression.contains("{{") ? expression : "{{\(expression)}}"
            let result = try propertyResolver.resolveToString(source, context: context)
            return result
        } catch {
            service.context.logger.error("Failed to evaluate groupBy '\(expression)': \(error)")
            return "unknown"
        }
    }

    // MARK: - Template Resolution

    /// Get the template component for an item
    func resolveTemplate(for item: ItemWrapper) -> DSL.Model.Component.`Any`? {
        // 0. Section-level template override (from SectionDefinition.template)
        // Check local templates dict first, then fall back to global registry
        if let sectionTemplate = item.sectionTemplate {
            if let templates = component.templates, let ref = templates[sectionTemplate] {
                switch ref {
                case .reference(let name): return resolveTemplateByName(name)
                case .inline(let component): return component
                }
            }
            return resolveTemplateByName(sectionTemplate)
        }

        // 1. Single inline template (in content)
        if let inlineTemplate = component.template {
            return inlineTemplate
        }

        // 2. Single template reference (in properties)
        if let templateRef = component.properties.templateName {
            return resolveTemplateByName(templateRef)
        }

        // 3. Heterogeneous templates
        guard let templateKey = item.templateKey,
              let templates = component.templates else {
            return nil
        }

        switch templates[templateKey] {
        case .reference(let ref):
            return resolveTemplateByName(ref)
        case .inline(let component):
            return component
        case .none:
            // Try default template if available
            if let defaultTemplate = templates["default"] {
                switch defaultTemplate {
                case .reference(let ref):
                    return resolveTemplateByName(ref)
                case .inline(let component):
                    return component
                }
            }
            return nil
        }
    }

    /// Resolve a template by name from the app's template registry
    private func resolveTemplateByName(_ name: String) -> DSL.Model.Component.`Any`? {
        return service.resolveTemplate(named: name)
    }

    // MARK: - Cell Variable Store

    /// Create a scoped variable store for a cell with item and index injected
    func createCellVariableStore(for item: ItemWrapper) -> ScopedVariableStore {
        let cellStore = ScopedVariableStore(parent: variableStore)

        // Block scroll offset variable from propagating into cell subtrees.
        // Cells never reference scrollY — it's only used by sibling/ancestor transforms.
        // Without this filter, every scroll frame floods the entire cell tree.
        if let scrollVar = component.properties.scrollOffsetVariable {
            cellStore.setParentPropagationFilter { varName in
                varName != scrollVar
            }
        }

        injectItemVariables(into: cellStore, item: item)
        return cellStore
    }

    /// Inject item and index variables into a cell store
    private func injectItemVariables(into store: ScopedVariableStore, item: ItemWrapper) {
        do {
            // Inject $index into the item dictionary so {{item.$index}} works.
            var itemValue: Any = item.data.value
            if var dict = itemValue as? [String: Any] {
                dict["$index"] = item.index
                itemValue = dict
            }

            let itemType = VariableType.inferType(from: itemValue)
            let itemDefinition = VariableDefinition(type: itemType, initialValue: itemValue)
            try store.defineVariable(name: "item", definition: itemDefinition)
        } catch {
            service.context.logger.error("Failed to inject cell variables: \(error)")
        }
    }

    // MARK: - Swipe Actions

    /// Execute a swipe action for the item at the given index path.
    /// Runs the underlying DSL action in the item's cell variable context
    /// (so the action can read `{{item}}`, `{{item.id}}`, `{{item.$index}}`).
    func handleSwipeAction(at indexPath: IndexPath, action: DSL.Model.Action) {
        guard indexPath.section < currentSections.count else { return }
        let section = currentSections[indexPath.section]
        guard indexPath.item < section.items.count else { return }
        let item = section.items[indexPath.item]

        let cellStore = createCellVariableStore(for: item)
        executeAction(action, context: VariableContext(store: cellStore), store: cellStore)
    }

    /// A swipe action's `backgroundColor` (hex or expression), resolved in the row's scope.
    func swipeActionColor(at indexPath: IndexPath, _ raw: String?) -> UIColor? {
        guard let raw, indexPath.section < currentSections.count,
              indexPath.item < currentSections[indexPath.section].items.count else { return nil }
        let cellStore = createCellVariableStore(for: currentSections[indexPath.section].items[indexPath.item])
        return resolveColor(raw, context: VariableContext(store: cellStore))
    }

    // MARK: - Reorder

    /// `reorder.enabled` now (default true); false without `reorder`.
    var reorderEnabled: Bool {
        guard let reorder = component.properties.reorder else { return false }
        guard currentSections.count == 1 || reorder.acrossSections else { return false }
        guard let raw = reorder.enabled else { return true }
        return resolvePropertyToBool(raw) ?? false
    }

    /// The variable a `data` of the bare form `{{name}}` reads, when it exists.
    var reorderVariable: String? {
        guard let data = component.properties.data?.trimmingCharacters(in: .whitespaces),
              data.hasPrefix("{{"), data.hasSuffix("}}") else { return nil }
        let name = String(data.dropFirst(2).dropLast(2)).trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, name.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" }),
              variableStore.hasVariable(name: name) else { return nil }
        return name
    }

    /// The item at `from` moved to `to` (one section): the sections follow at
    /// once, a `data` variable is written in the new order, then `onReorder` runs.
    func commitReorder(from: Int, to: Int) {
        guard from != to, let section = currentSections.first,
              section.items.indices.contains(from), section.items.indices.contains(to) else { return }
        var items = section.items
        let moved = items.remove(at: from)
        items.insert(moved, at: to)
        let values = items.map { $0.data.value }
        let reindexed = items.enumerated().map { ItemWrapper(index: $0.offset, data: $0.element.data, templateKey: $0.element.templateKey, sectionTemplate: $0.element.sectionTemplate) }
        let updated = Section(key: section.key, items: reindexed, definition: section.definition)
        sectionsSubject.send([updated])
        if let name = reorderVariable {
            try? variableStore.setValue(name: name, value: values)
        }
        guard let actions = component.properties.reorder?.onReorder, !actions.isEmpty else { return }
        let id = valueAtKeyPath(moved.data.value, keyPath: component.properties.changes?.itemId ?? "id") ?? NSNull()
        executeActions(actions, scope: ["reorder": ["items": values, "from": from, "to": to, "id": id, "item": moved.data.value, "fromSection": section.key, "toSection": section.key]], label: "onReorder")
    }

    /// The definition a section was made from (by its resolved key).
    private func definition(of section: Section) -> DSL.Model.Component.Collection.SectionDefinition? {
        let key = section.definition ?? section.key
        return component.properties.sectionDefinitions?.first { def in
            (def.key.contains("{{") ? "\(resolveProperty(def.key))" : def.key) == key
        }
    }

    /// Whether section `index` takes the dragged `item` (collections.md,
    /// "Across sections"): its definition's `accepts`, else `reorder.accepts`,
    /// with `item` and `section` in scope. No expression: yes.
    func reorderAccepts(_ item: Any, intoSection index: Int) -> Bool {
        guard currentSections.indices.contains(index) else { return false }
        let section = currentSections[index]
        guard let raw = definition(of: section)?.accepts ?? component.properties.reorder?.accepts else { return true }
        let context = getVariableContext()
            .overlaying("item", value: item)
            .overlaying("section", value: ["key": section.key, "$index": index, "items": section.items.map { $0.data.value }])
        guard let value = try? PropertyResolver().resolve(raw, context: context) else { return false }
        return BoolCoercion.coerce(value) ?? false
    }

    /// The variable a definition's `data` of the bare form `{{name}}` reads.
    private func variable(of section: Section) -> String? {
        guard section.definition == nil, let data = definition(of: section)?.data.trimmingCharacters(in: .whitespaces),
              data.hasPrefix("{{"), data.hasSuffix("}}") else { return nil }
        let name = String(data.dropFirst(2).dropLast(2)).trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, name.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" }),
              variableStore.hasVariable(name: name) else { return nil }
        return name
    }

    /// An item moved from one section to another (`reorder.acrossSections`):
    /// the sections follow at once; definitions that read one variable each get
    /// it written; `onReorder` runs with both sections' keys and places.
    func commitReorder(from: IndexPath, to: IndexPath) {
        if from.section == to.section, currentSections.count == 1 { return commitReorder(from: from.item, to: to.item) }
        var sections = currentSections
        guard sections.indices.contains(from.section), sections.indices.contains(to.section),
              sections[from.section].items.indices.contains(from.item), from != to else { return }
        var source = sections[from.section].items
        let moved = source.remove(at: from.item)
        var target = from.section == to.section ? source : sections[to.section].items
        let place = min(max(0, to.item), target.count)
        target.insert(ItemWrapper(index: place, data: moved.data, templateKey: moved.templateKey, sectionTemplate: from.section == to.section ? moved.sectionTemplate : (target.first?.sectionTemplate ?? definition(of: sections[to.section])?.templateName ?? moved.sectionTemplate)), at: place)
        let reindex = { (items: [ItemWrapper]) in items.enumerated().map { ItemWrapper(index: $0.offset, data: $0.element.data, templateKey: $0.element.templateKey, sectionTemplate: $0.element.sectionTemplate) } }
        let fromSection = sections[from.section], toSection = sections[to.section]
        if from.section == to.section {
            sections[to.section] = Section(key: toSection.key, items: reindex(target), definition: toSection.definition)
        } else {
            sections[from.section] = Section(key: fromSection.key, items: reindex(source), definition: fromSection.definition)
            sections[to.section] = Section(key: toSection.key, items: reindex(target), definition: toSection.definition)
        }
        sectionsSubject.send(sections)
        let sourceValues = (from.section == to.section ? target : source).map { $0.data.value }
        let targetValues = target.map { $0.data.value }
        if let name = variable(of: toSection) { try? variableStore.setValue(name: name, value: targetValues) }
        if from.section != to.section, let name = variable(of: fromSection) { try? variableStore.setValue(name: name, value: sourceValues) }
        guard let actions = component.properties.reorder?.onReorder, !actions.isEmpty else { return }
        let id = valueAtKeyPath(moved.data.value, keyPath: component.properties.changes?.itemId ?? "id") ?? NSNull()
        executeActions(actions, scope: ["reorder": [
            "items": targetValues, "fromItems": sourceValues, "item": moved.data.value,
            "from": from.item, "to": place, "fromSection": fromSection.key, "toSection": toSection.key, "id": id,
        ]], label: "onReorder")
    }

    // MARK: - Selection

    func handleSelection(at indexPath: IndexPath) {
        // The data can change between UIKit's tap and this call: an index path
        // past the current items is a no-op, not a trap.
        guard indexPath.section < currentSections.count,
              indexPath.item < currentSections[indexPath.section].items.count else { return }
        let section = currentSections[indexPath.section]
        let item = section.items[indexPath.item]

        // `onItemTap` fires on every tap, with or without `selection`. Route
        // through dispatchTrigger so author-declared analytics fire before the
        // actions run. Actions resolve against the cell-scoped store so
        // `{{item.foo}}` (incl. navigation params) reads the tapped row.
        let cellStore = createCellVariableStore(for: item)
        let cellContext = VariableContext(store: cellStore)
        dispatchTrigger(.onItemTap) { action in
            executeAction(action, context: cellContext, store: cellStore)
        }

        guard let selection = component.properties.selection,
              selection.mode ?? .none != .none else {
            return
        }
        let itemId = valueAtKeyPath(item.data.value, keyPath: "id")
        if let binding = selection.binding {
            handleSelectionChange(itemId: itemId, binding: binding, mode: selection.mode ?? .single)
        }
    }

    private func handleSelectionChange(itemId: Any?, binding: String, mode: DSL.Model.Component.Collection.Selection.SelectionMode) {
        guard let itemId = itemId else { return }

        // binding is like "{{selectedIds}}"; extract the variable name.
        let varName = binding
            .replacingOccurrences(of: "{{", with: "")
            .replacingOccurrences(of: "}}", with: "")
            .trimmingCharacters(in: .whitespaces)

        switch mode {
        case .single:
            do {
                try variableStore.setValue(name: varName, value: itemId)
            } catch {
                service.context.logger.error("Failed to update selection binding: \(error)")
            }

        case .multiple:
            if var currentSelection = variableStore.getValue(name: varName) as? [Any] {
                if let stringId = itemId as? String {
                    if let index = currentSelection.firstIndex(where: { ($0 as? String) == stringId }) {
                        currentSelection.remove(at: index)
                    } else {
                        currentSelection.append(stringId)
                    }
                } else if let intId = itemId as? Int {
                    if let index = currentSelection.firstIndex(where: { ($0 as? Int) == intId }) {
                        currentSelection.remove(at: index)
                    } else {
                        currentSelection.append(intId)
                    }
                }

                do {
                    try variableStore.setValue(name: varName, value: currentSelection)
                } catch {
                    service.context.logger.error("Failed to update multiple selection: \(error)")
                }
            }

        case .none:
            break
        }
    }

    // MARK: - Actions

    /// `done` runs when the list has its answer: at once without a query.
    func handleRefresh(done: @escaping () -> Void) {
        if let name = queryName, let query = service.queries.find(name, from: variableStore) {
            finishSubscription = query.didFinishLoading.first().sink { done() }
            query.reload()
        } else {
            done()
        }
        dispatchTrigger(.onRefresh) { [self] in executeAction($0) }
    }

    func handleLoadMore() {
        guard let pagination = component.properties.pagination,
              pagination.isOn else { return }
        if let name = queryName {
            guard service.queries.find(name, from: variableStore)?.loadMore() == true else { return }
        }
        dispatchTrigger(.onLoadMore) { [self] in executeAction($0) }
    }

    // MARK: - Helpers

    /// Access a value at a key path from an Any value (object/dictionary)
    private func valueAtKeyPath(_ value: Any, keyPath: String) -> Any? {
        let keys = keyPath.split(separator: ".").map(String.init)
        var current: Any? = value

        for key in keys {
            if let dict = current as? [String: Any] {
                current = dict[key]
            } else {
                return nil
            }
        }

        return current
    }

    // MARK: - ViewModel Cache

    private var itemViewModels: [String: ComponentViewModelAbstract] = [:]

    /// Cached view model of an item, by the key the view gives it: its position, or its identity
    /// in a collection with animated changes.
    func getCachedViewModel(_ key: String) -> ComponentViewModelAbstract? {
        return itemViewModels[key]
    }

    /// Cache a newly created ViewModel
    func cacheViewModel(_ viewModel: ComponentViewModelAbstract, key: String) {
        itemViewModels[key] = viewModel
    }

    /// Forgets the view models of items that left.
    func keepCachedViewModels(_ keys: Set<String>) {
        itemViewModels = itemViewModels.filter { keys.contains($0.key) }
    }

    /// Where the shown content sits among its siblings (`changes.position`).
    var changesPosition: Double? {
        guard let raw = component.properties.changes?.position else { return nil }
        let value = resolveProperty(raw)
        return (value as? NSNumber)?.doubleValue ?? Double("\(value)")
    }

    /// Identities of a section's items (`changes.itemId`).
    func identities(of section: Section) -> [String] {
        let key = component.properties.changes?.itemId ?? "id"
        return CollectionChanges.identities(section.items.map { item in
            guard let value = valueAtKeyPath(item.data.value, keyPath: key), !(value is NSNull) else { return nil }
            return "\(value)"
        })
    }

    /// `scrollToItem`: the item whose identity (the value at `changes.itemId`,
    /// else `id`) reads as `id`; the first one when several do.
    func indexPath(ofItem id: String, in sections: [Section]) -> IndexPath? {
        let key = component.properties.changes?.itemId ?? "id"
        for (s, section) in sections.enumerated() {
            for (i, item) in section.items.enumerated()
            where Self.identityText(valueAtKeyPath(item.data.value, keyPath: key)) == id {
                return IndexPath(item: i, section: s)
            }
        }
        return nil
    }

    /// A value as identity text: strings as they are, whole numbers without a
    /// fraction; nothing for null, empty text and other kinds.
    static func identityText(_ value: Any?) -> String? {
        switch value {
        case let s as String: return s.isEmpty ? nil : s
        case let i as Int: return String(i)
        case let d as Double where d.isFinite:
            return d == d.rounded() && abs(d) < 1e15 ? String(Int(d)) : String(d)
        case let n as NSNumber: return identityText(n.doubleValue)
        case let b as Bool: return b ? "true" : "false"
        case let v as AnyCodableValue: return identityText(v.value)
        default: return nil
        }
    }

    /// Update item variable in an existing ViewModel's store
    func updateItemVariable(in viewModel: ComponentViewModelAbstract, with item: ItemWrapper) {
        var itemValue: Any = item.data.value
        if var dict = itemValue as? [String: Any] {
            dict["$index"] = item.index
            itemValue = dict
        }
        // The same item again (an equal list sent on): the cell keeps what it shows.
        if ValueEquality.equal(viewModel.variableStore.getValue(name: "item"), itemValue) { return }
        try? viewModel.variableStore.setValue(name: "item", value: itemValue)
    }

    /// Clear cache when data changes significantly
    func clearViewModelCache() {
        itemViewModels.removeAll()
    }
}
