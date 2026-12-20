//
//  CBaseViewModel+Camera.swift
//  App8Engine
//
//  `takePhoto`, `startRecording`, `stopRecording` (docs/components/camera.md):
//  the camera component named by `component` takes the photo or records, and the
//  result is stored and handed back exactly as `capturePhoto` and `captureVideo`
//  do (`photo`, `video`, `error.code`, `resultVariable`, the request lifetime rule).
//

import UIKit

extension CBaseViewModel {

    /// The camera view named by an action's `component` (an expression is resolved), in this app's windows.
    func cameraView(_ action: DSL.Model.Action, context: VariableContext) -> CCameraView? {
        namedView(action, context: context) { ($0 as? CCameraView).flatMap { $0.viewModel?.service === service ? $0 : nil } }
    }

    /// `seekVideo` (video.md, Position and control): the named video moves to `to` seconds.
    func runSeekVideo(_ action: DSL.Model.Action, context: VariableContext) {
        guard let video = namedView(action, context: context, { ($0 as? CVideoView).flatMap { $0.viewModel?.service === service ? $0 : nil } }) else {
            service.context.logger.warning("video.seek.noVideo: seekVideo: no video component '\(action.component?.value ?? "")' on screen")
            return
        }
        let raw = action.to.map { resolveActionValue($0.value, context: context) }
        video.seek(to: PhotoProcessing.Options.number(raw) ?? 0)
    }

    /// The view of kind `match` whose component id is the action's `component`.
    private func namedView<V: UIView>(_ action: DSL.Model.Action, context: VariableContext, _ match: (UIView) -> V?) -> V? {
        guard let raw = action.component?.value, !raw.isEmpty else { return nil }
        let id = raw.contains("{{") ? "\(resolveActionValue(raw, context: context))" : raw
        var found: V?
        func visit(_ view: UIView) {
            if found != nil { return }
            if view.accessibilityIdentifier == id, let v = match(view) { found = v; return }
            view.subviews.forEach(visit)
        }
        for scene in UIApplication.shared.connectedScenes {
            for window in (scene as? UIWindowScene)?.windows ?? [] { visit(window) }
        }
        return found
    }

    /// The camera, or the error the action answers when it cannot serve.
    private func camera(for action: DSL.Model.Action, context: VariableContext) -> Result<CCameraView, CameraFailure> {
        guard let camera = cameraView(action, context: context) else { return .failure(.unavailable("no camera component '\(action.component?.value ?? "")' on screen")) }
        switch camera.state {
        case .running: return .success(camera)
        case .denied: return .failure(.failed("permissionDenied"))
        case .starting: return .failure(.unavailable("the camera is still starting"))
        case .unavailable: return .failure(.unavailable("no camera"))
        }
    }

    private func cameraCallbacks(_ action: DSL.Model.Action, context: VariableContext, store: VariableStoreProtocol?) -> (fail: (String, String) -> Void, success: (String, String, [String: Any]) -> Void) {
        let onSuccess = action.onSuccess?.actions ?? []
        let onError = action.onError?.actions ?? []
        let resultVariable = action.resultVariable.flatMap { $0.isEmpty ? nil : $0 }
        let appStore = service.appVariableStore
        let logger = service.context.logger
        let fail = { [weak self] (code: String, message: String) in
            guard let self else { return }
            let ctx = context.overlaying("error", value: ["code": code, "message": message])
            for next in onError { self.executeAction(next, context: ctx, store: store) }
        }
        let success = { [weak self] (ref: String, key: String, value: [String: Any]) in
            guard let self else {
                if let resultVariable, appStore.hasVariable(name: resultVariable) { try? appStore.setValue(name: resultVariable, value: ref) }
                return
            }
            if let resultVariable {
                do { try (store ?? self.variableStore).setValue(name: resultVariable, value: ref) }
                catch { logger.error("\(action.type.rawValue): could not write resultVariable '\(resultVariable)': \(error)") }
            }
            let ctx = context.overlaying(key, value: value)
            for next in onSuccess { self.executeAction(next, context: ctx, store: store) }
        }
        return (fail, success)
    }

    private static func failureCode(_ f: CameraFailure) -> String {
        if case .failed(let m) = f, m == "permissionDenied" { return "permissionDenied" }
        return f.code
    }

    func runTakePhoto(_ action: DSL.Model.Action, context: VariableContext, store: VariableStoreProtocol?) {
        let (fail, success) = cameraCallbacks(action, context: context, store: store)
        let camera: CCameraView
        switch self.camera(for: action, context: context) {
        case .failure(let f): return fail(Self.failureCode(f), f.message)
        case .success(let c): camera = c
        }
        let options = PhotoProcessing.Options(
            maxDimension: action.maxDimension.map { resolveActionValue($0.value, context: context) },
            quality: action.quality.map { resolveActionValue($0.value, context: context) },
            aspectRatio: action.aspectRatio.map { resolveActionValue($0.value, context: context) }
        )
        let appId = service.context.persistenceId
        camera.takePhoto { result in
            switch result {
            case .failure(let f): fail(f.code, f.message)
            case .success(let image):
                Task { @MainActor in
                    let stored = await Task.detached(priority: .userInitiated) { () -> (String, Int, Int)? in
                        guard let jpeg = PhotoProcessing.encode(image, options: options),
                              let id = try? PhotoStore.save(jpeg.data, appId: appId) else { return nil }
                        return (PhotoStore.reference(id: id), jpeg.width, jpeg.height)
                    }.value
                    guard let (ref, width, height) = stored else { return fail("failed", "the photo could not be stored") }
                    let photo: [String: Any] = ["ref": ref, "width": width, "height": height,
                                                "createdAt": ISO8601DateFormatter().string(from: Date()), "source": "camera"]
                    success(ref, "photo", photo)
                }
            }
        }
    }

    func runStartRecording(_ action: DSL.Model.Action, context: VariableContext, store: VariableStoreProtocol?) {
        let (fail, success) = cameraCallbacks(action, context: context, store: store)
        let camera: CCameraView
        switch self.camera(for: action, context: context) {
        case .failure(let f): return fail(Self.failureCode(f), f.message)
        case .success(let c): camera = c
        }
        guard camera.canRecord else { return fail("unavailable", "the camera's mode is not video") }
        let maxDuration = action.maxDuration.flatMap { PhotoProcessing.Options.number(resolveActionValue($0.value, context: context)) }
        let appId = service.context.persistenceId
        camera.startRecording(maxDuration: maxDuration) { result in
            switch result {
            case .failure(let f): fail(f.code, f.message)
            case .success(let temp):
                Task { @MainActor in
                    let stored = await Self.storeVideo(temp, appId: appId)
                    try? FileManager.default.removeItem(at: temp)
                    guard let stored else { return fail("failed", "the video could not be stored") }
                    let video: [String: Any] = [
                        "ref": stored.ref, "poster": stored.poster ?? NSNull(), "duration": stored.facts.duration,
                        "width": stored.facts.width, "height": stored.facts.height, "size": stored.facts.bytes,
                        "createdAt": stored.createdAt, "source": "camera",
                    ]
                    success(stored.ref, "video", video)
                }
            }
        }
    }

    func runStopRecording(_ action: DSL.Model.Action, context: VariableContext) {
        cameraView(action, context: context)?.stopRecording()
    }
}
