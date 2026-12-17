//
//  CCameraViewModel.swift
//  App8Engine
//

import Foundation

class CCameraViewModel: CBaseViewModel<DSL.Model.Component.Camera.C> {

    enum Position: String { case back, front }
    enum Mode: String { case photo, video }

    var position: Position {
        guard let raw = currentProperties.position else { return .back }
        return Position(rawValue: resolvePropertyToString(raw)) ?? .back
    }

    var mode: Mode {
        Mode(rawValue: currentProperties.mode ?? "") ?? .photo
    }

    var isActive: Bool {
        guard let raw = currentProperties.isActive else { return true }
        return resolvePropertyToBool(raw) ?? true
    }

    var zoom: Double {
        guard let raw = currentProperties.zoom else { return 1 }
        let value = Double(resolvePropertyToString(raw)) ?? 1
        return value > 0 ? value : 1
    }

    var maxDuration: Double? {
        guard let raw = currentProperties.maxDuration, let value = Double(resolvePropertyToString(raw)), value > 0 else { return nil }
        return value
    }

    var pinchToZoom: Bool { currentProperties.pinchToZoom ?? false }
    var mirrorFront: Bool { currentProperties.mirrorFront ?? true }

    /// `codes` in the closed list (camera.md, Reading codes).
    var codes: [String] {
        var seen = Set<String>()
        return (currentProperties.codes ?? []).filter { CodeTracker.kinds.contains($0) && seen.insert($0).inserted }
    }

    /// Runs `codeDetected` with `code` (`value`, `type`).
    func codeDetected(type: String, value: String) {
        let context = getVariableContext().overlaying("code", value: ["value": value, "type": type])
        dispatchTrigger(.codeDetected) { [self] in executeAction($0, context: context) }
    }

    /// Writes one of the `outputVariables` (state, isRecording, recorded, zoom) when the app names it.
    func output(_ key: String, _ value: Any) {
        guard let name = currentProperties.outputVariables?[key], !name.isEmpty else { return }
        do { try variableStore.setValue(name: name, value: value) }
        catch { service.context.logger.error("camera: could not write outputVariables.\(key) '\(name)': \(error)") }
    }
}
