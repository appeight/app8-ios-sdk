import Foundation
import Combine

// Flows of ordered steps (flows.md, 0.7.27): the `flow` action shows the
// first step whose `when` is true. Nothing about a current step is stored;
// `flow.<id>.*` are values to read, and a run's starting set of steps (for
// `index` and `count`) lives only in memory.

/// One flow of `app.json` `flows`, read from its JSON.
struct FlowDefinition {
    struct Step {
        let id: String
        let screen: String?
        let run: [DSL.Model.Action]
        let when: Any?
        /// A `navigation` action to the step's screen, with its presentation, transition, params, detents and grabber.
        let navigation: DSL.Model.Action?
    }

    enum History { case push, replace }

    let steps: [Step]
    let done: [DSL.Model.Action]
    let pending: Any?
    let history: History

    /// `flows` by id; flows that are not objects and steps without an id, or with neither screen nor run, are left out.
    static func all(from json: JSONValue?, logger: A8Log?) -> [String: FlowDefinition] {
        guard case .object(let flows)? = json else { return [:] }
        var out: [String: FlowDefinition] = [:]
        for (id, value) in flows {
            guard case .object(let flow) = value else { continue }
            var steps: [Step] = []
            if case .array(let list)? = flow["steps"] {
                for case .object(let step) in list {
                    guard case .string(let stepId)? = step["id"], !stepId.isEmpty else { continue }
                    var screen: String?
                    if case .string(let s)? = step["screen"] { screen = s }
                    let run = actions(step["run"], logger: logger)
                    guard screen != nil || step["run"] != nil else { continue }
                    var navigation: DSL.Model.Action?
                    if let screen {
                        var nav: [String: JSONValue] = ["type": .string("navigation"), "nextScreen": .string(screen)]
                        for key in ["presentation", "transition", "params", "detents", "grabber", "appBackground"] { if let v = step[key] { nav[key] = v } }
                        navigation = actions(.object(nav), logger: logger).first
                    }
                    steps.append(Step(id: stepId, screen: screen, run: run, when: step["when"].map(Self.any), navigation: navigation))
                }
            }
            var history = History.push
            if case .string("replace")? = flow["history"] { history = .replace }
            out[id] = FlowDefinition(steps: steps, done: actions(flow["done"], logger: logger), pending: flow["pending"].map(Self.any), history: history)
        }
        return out
    }

    /// An action or a list of actions, decoded as action lists are.
    private static func actions(_ json: JSONValue?, logger: A8Log?) -> [DSL.Model.Action] {
        guard let json, let data = try? JSONEncoder().encode(json) else { return [] }
        let decoder = JSONDecoder()
        decoder.userInfo[.app8Logger] = logger
        return (try? decoder.decode(DSL.Model.ActionList.self, from: data))?.actions ?? []
    }

    static func any(_ json: JSONValue) -> Any {
        switch json {
        case .string(let s): return s
        case .number(let n): return n
        case .bool(let b): return b
        case .null: return NSNull()
        case .array(let a): return a.map(any)
        case .object(let o): return o.mapValues(any)
        }
    }
}

extension DSL.Model.Action {
    /// `{ "type": "dismiss" }`.
    static let dismissAction: DSL.Model.Action = {
        // swiftlint:disable:next force_try
        try! JSONDecoder().decode(DSL.Model.Action.self, from: Data(#"{"type":"dismiss"}"#.utf8))
    }()
}

/// What a flow keeps between `flow` actions: the run's starting steps and a waiting `pending`.
@MainActor
final class FlowRun {
    var start: [String]?
    var token = 0
    var waiting: AnyCancellable?
}

extension App8Service {

    /// `flow.<id>.step / .index / .count / .isPending` (flows.md, Reading a flow), merged over what they were.
    @MainActor func setFlowValue(_ id: String, step: String? = nil, index: Int? = nil, count: Int? = nil, isPending: Bool? = nil) {
        guard !appOwnsFlowVariable else { return }
        var all = (appVariableStore.getValue(name: Self.flowVariable) as? [String: Any]) ?? [:]
        var value = (all[id] as? [String: Any]) ?? Self.emptyFlowValue
        if let step { value["step"] = step }
        if let index { value["index"] = Double(index) }
        if let count { value["count"] = Double(count) }
        if let isPending { value["isPending"] = isPending }
        all[id] = value
        try? appVariableStore.setValue(name: Self.flowVariable, value: all)
    }

    @MainActor func flowRun(_ id: String) -> FlowRun {
        if let run = flowRuns[id] { return run }
        let run = FlowRun()
        flowRuns[id] = run
        return run
    }

    static var emptyFlowValue: [String: Any] { ["step": "", "index": 0.0, "count": 0.0, "isPending": false] }
}

extension CBaseViewModel {

    /// The `flow` action (flows.md): after the actions before it, the first
    /// step whose `when` holds; while `pending` holds it waits.
    func runFlow(_ action: DSL.Model.Action, context: VariableContext) {
        guard let service = service as? App8Service, let id = action.flow, let def = service.flowDefinitions[id] else {
            self.service.context.logger.warning("flow: no flow '\(action.flow ?? "")' in app.json. componentPath='\(componentPath)'")
            return
        }
        let run = service.flowRun(id)
        run.waiting = nil
        run.token += 1
        let token = run.token
        let from = action.from
        if flowHolds(def.pending, context: context, absent: false) {
            service.setFlowValue(id, isPending: true)
            // Kept by the service: the flow goes on when `pending` turns false, also after this screen has gone.
            run.waiting = service.appVariableStore.anyVariableChanged
                .receive(on: DispatchQueue.main)
                .sink { [self] _ in
                    MainActor.assumeIsolated {
                        guard run.token == token, !self.flowHolds(def.pending, context: context, absent: false) else { return }
                        run.waiting = nil
                        service.setFlowValue(id, isPending: false)
                        self.showFlowStep(def, id: id, from: from, context: context)
                    }
                }
            return
        }
        service.setFlowValue(id, isPending: false)
        showFlowStep(def, id: id, from: from, context: context)
    }

    private func flowHolds(_ raw: Any?, context: VariableContext, absent: Bool) -> Bool {
        guard let raw else { return absent }
        return ActionCondition.holds(resolveActionValue(raw, context: context))
    }

    private func showFlowStep(_ def: FlowDefinition, id: String, from: String?, context: VariableContext) {
        guard let service = service as? App8Service else { return }
        let run = service.flowRun(id)
        let screens = Set(def.steps.compactMap(\.screen))
        let flowVC = service.context.router?.coordinator?.currentFlowViewController
        let visible = { flowVC?.topScreenViewController?.screenId }
        // A run starts when no step of this flow is on show.
        if run.start == nil || !(visible().map(screens.contains) ?? false) {
            run.start = def.steps.filter { flowHolds($0.when, context: context, absent: true) }.map(\.id)
        }
        let startAt = from.flatMap { f in def.steps.firstIndex { $0.id == f }.map { $0 + 1 } } ?? 0
        for i in startAt..<max(startAt, def.steps.count) {
            let step = def.steps[i]
            guard flowHolds(step.when, context: context, absent: true) else { continue }
            guard let screen = step.screen, let navigation = step.navigation else {
                // A run step: its actions now; what they write at once counts.
                for action in step.run { executeAction(action, context: context) }
                continue
            }
            var start = run.start ?? []
            if !start.contains(step.id) { start = def.steps.map(\.id).filter { $0 == step.id || start.contains($0) } }
            run.start = start
            let index = def.steps[..<i].filter { start.contains($0.id) }.count
            service.setFlowValue(id, step: step.id, index: index, count: start.count)
            // The step on show already: nothing happens.
            if visible() == screen { return }
            if def.history == .replace {
                // A presented step closes first; a pushed one goes from under the new step.
                if let modalTop = flowVC?.presentedModal?.topScreenViewController?.screenId, screens.contains(modalTop) {
                    executeAction(DSL.Model.Action.dismissAction, context: context)
                } else {
                    service.context.flowReplacing = screens
                }
            }
            executeAction(navigation, context: context)
            service.context.flowReplacing = nil
            return
        }
        run.start = nil
        service.setFlowValue(id, step: "", index: 0, count: 0)
        for action in def.done { executeAction(action, context: context) }
    }
}
