import Foundation
import Combine

/// A variable's `onChange` (variables.md, "On change", 0.7.27): its actions run
/// after each change of its value, not for the initial value, with `oldValue`
/// and `value` in scope. A change made while its own actions run does not run
/// them again; an equal value (deep, as for computed values) is no change.
@MainActor
enum VariableChangeActions {
    static func observe(
        _ definitions: [String: VariableDefinition],
        in store: VariableStoreProtocol,
        run: @escaping @MainActor ([DSL.Model.Action], VariableContext) -> Void
    ) -> [AnyCancellable] {
        var out: [AnyCancellable] = []
        let variables = store.getAllVariables()
        for (name, definition) in definitions {
            guard definition.computed == nil, let actions = definition.onChange, !actions.isEmpty, let variable = variables[name] else { continue }
            var running = false
            out.append(variable.valueChanged.sink { [weak store] change in
                MainActor.assumeIsolated {
                    guard !running, let store, !ValueEquality.equal(change.oldValue, change.newValue) else { return }
                    running = true
                    defer { running = false }
                    let context = VariableContext(store: store)
                        .overlaying("oldValue", value: change.oldValue ?? NSNull())
                        .overlaying("value", value: change.newValue ?? NSNull())
                    run(actions, context)
                }
            })
        }
        return out
    }
}
