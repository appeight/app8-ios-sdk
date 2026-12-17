import Combine

class CVideoViewModel: CBaseViewModel<DSL.Model.Component.Video.C> {

    override func setup() {
        super.setup()
    }

    /// `isPlaying` resolved now; nil when the property is not given (then `autoplay` decides).
    var wantsPlaying: Bool? {
        guard let raw = component.properties.isPlaying else { return nil }
        return resolvePropertyToBool(raw) ?? true
    }

    /// Writes one of the `outputVariables` when named and changed.
    func output(_ key: String, _ value: Any) {
        guard let name = component.properties.outputVariables?[key], !name.isEmpty else { return }
        if let last = lastOutputs[key], "\(last)" == "\(value)" { return }
        lastOutputs[key] = value
        do { try variableStore.setValue(name: name, value: value) }
        catch { service.context.logger.error("video: could not write outputVariables.\(key) '\(name)': \(error)") }
    }
    private var lastOutputs: [String: Any] = [:]

    var wantsPositionTicks: Bool {
        let o = component.properties.outputVariables ?? [:]
        return o["position"] != nil || o["progress"] != nil
    }

    /// Dispatch a video playback trigger through the analytics pipeline, then
    /// run each author-declared action. Routing through `dispatchTrigger` is
    /// mandatory (see CLAUDE.md): it fires author `analytics` bindings and the
    /// auto-tap event, so `.emit` host events and variable actions both work.
    ///
    /// `overlays` inject ephemeral values visible to variable-action
    /// expressions (e.g. `$markId` for `.onTimeMark`, `$error` for
    /// `.onVideoError`). Non-variable actions (`.emit`, navigation, etc.) go
    /// through `executeAction(_:)` so they behave exactly as on any other
    /// trigger.
    func dispatchVideoTrigger(_ trigger: DSL.Model.ActionTrigger, overlays: [String: Any] = [:]) {
        var context = VariableContext(store: variableStore)
        for (name, value) in overlays {
            context = context.overlaying(name, value: value)
        }
        dispatchTrigger(trigger) { [weak self] action in
            self?.executeAction(action, context: context)
        }
    }
}
