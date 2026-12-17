import Foundation

/// `showAlert` buttons (actions.md): `alertActions` entries as buttons, an entry
/// with `data` making one per element (0.7.27).
@MainActor
enum AlertButtons {
    /// One alert button, its title resolved and the scope its actions run in.
    struct Button {
        let title: String
        let style: DSL.Model.Action.AlertAction.AlertActionStyle?
        let actions: [DSL.Model.Action]
        let context: VariableContext
    }

    /// An alert text: as written, or its expression's value as text.
    static func text(_ raw: String, _ scope: VariableContext, resolve: (String, VariableContext) -> Any) -> String {
        guard raw.contains("{{") else { return raw }
        let value = resolve(raw, scope)
        if value is NSNull { return "" }
        if let d = value as? Double, d.rounded() == d, abs(d) < 1e15 { return String(Int(d)) }
        return "\(value)"
    }

    /// `alertActions` as buttons: an entry with `data` makes one button per
    /// element (`item`, `index` in scope); others stay one button (actions.md).
    static func make(_ entries: [DSL.Model.Action.AlertAction], context: VariableContext,
                             resolve: (String, VariableContext) -> Any) -> [Button] {
        func text(_ raw: String, _ scope: VariableContext) -> String { Self.text(raw, scope, resolve: resolve) }
        var out: [Button] = []
        for entry in entries {
            guard let data = entry.data else {
                out.append(Button(title: text(entry.title, context), style: entry.style, actions: entry.actions, context: context))
                continue
            }
            let value = resolve(data, context)
            let elements: [Any] = (value as? [Any]) ?? ((value is NSNull || (value as? String) == data) ? [] : [value])
            for (index, element) in elements.prefix(EngineLimits.maxArrayVariableCount).enumerated() {
                let scope = context.overlaying("item", value: element).overlaying("index", value: index)
                out.append(Button(title: text(entry.title, scope), style: entry.style, actions: entry.actions, context: scope))
            }
        }
        return out
    }
}
