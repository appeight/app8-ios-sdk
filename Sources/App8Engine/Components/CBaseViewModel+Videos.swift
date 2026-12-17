//
//  CBaseViewModel+Videos.swift
//  App8Engine
//
//  `captureVideo` (docs/photos.md, "Videos"): records with the camera or picks
//  from the library, stores the movie and its poster and hands back a
//  `video://` reference. Callbacks as for `capturePhoto`: `onSuccess` sees
//  `video`, `onError` sees `error`, and they are dropped when the component is
//  gone (an app `resultVariable` is still written).
//

import UIKit

/// What the background store hands back to the main actor.
struct StoredVideo: Sendable {
    let ref: String
    let poster: String?
    let facts: VideoStore.Facts
    let createdAt: String
}

extension CBaseViewModel {

    func runCaptureVideo(_ action: DSL.Model.Action, context: VariableContext, store: VariableStoreProtocol?) {
        var request = PhotoCaptureRequest()
        request.video = true
        request.source = action.source.flatMap(PhotoCaptureRequest.Source.init(rawValue:)) ?? .cameraOrLibrary
        request.front = action.camera == "front"
        request.maxDuration = action.maxDuration.flatMap { PhotoProcessing.Options.number(resolveActionValue($0.value, context: context)) }
        request.cameraLabel = "Record Video"
        let label = { (key: String, fallback: String) -> String in
            guard let raw = action.labels?[key] else { return fallback }
            let text = "\(self.resolveActionValue(raw, context: context))"
            return text.isEmpty ? fallback : text
        }
        request.cameraLabel = label("camera", request.cameraLabel)
        request.libraryLabel = label("library", request.libraryLabel)
        request.cancelLabel = label("cancel", request.cancelLabel)
        let resultVariable = action.resultVariable.flatMap { $0.isEmpty ? nil : $0 }
        let onSuccess = action.onSuccess?.actions ?? []
        let onCancel = action.onCancel?.actions ?? []
        let onError = action.onError?.actions ?? []
        let appId = service.context.persistenceId
        let appStore = service.appVariableStore
        let logger = service.context.logger
        let fail = { [weak self] (code: String, message: String) in
            self?.runVideoCallbacks(onError, context: context.overlaying("error", value: ["code": code, "message": message]), store: store)
        }

        PhotoCapture.start(request, logger: logger) { [weak self] pick in
            switch pick {
            case .cancel:
                self?.runVideoCallbacks(onCancel, context: context, store: store)
            case .error(let code, let message):
                fail(code, message)
            case .image:
                fail("failed", "the picker returned a photo")
            case .movie(let temp, let source):
                Task { @MainActor [weak self] in
                    let stored = await Self.storeVideo(temp, appId: appId)
                    try? FileManager.default.removeItem(at: temp)
                    guard let stored else { fail("failed", "the video could not be stored"); return }
                    let video: [String: Any] = [
                        "ref": stored.ref, "poster": stored.poster ?? NSNull(), "duration": stored.facts.duration,
                        "width": stored.facts.width, "height": stored.facts.height, "size": stored.facts.bytes,
                        "createdAt": stored.createdAt, "source": source,
                    ]
                    guard let self else {
                        if let resultVariable, appStore.hasVariable(name: resultVariable) { try? appStore.setValue(name: resultVariable, value: stored.ref) }
                        return
                    }
                    if let resultVariable {
                        do { try (store ?? self.variableStore).setValue(name: resultVariable, value: stored.ref) }
                        catch { logger.error("captureVideo: could not write resultVariable '\(resultVariable)': \(error)") }
                    }
                    self.runVideoCallbacks(onSuccess, context: context.overlaying("video", value: video), store: store)
                }
            }
        }
    }

    /// Copies the movie into the store, reads its facts and stores the first frame as its poster (`photo://<same id>`).
    nonisolated static func storeVideo(_ temp: URL, appId: String) async -> StoredVideo? {
        guard let facts = try? await VideoStore.facts(temp), facts.width > 0,
              let id = try? VideoStore.save(copying: temp, appId: appId) else { return nil }
        var poster: String?
        if let frame = try? await VideoStore.firstFrame(temp),
           let jpeg = PhotoProcessing.encode(frame, options: PhotoProcessing.Options(maxDimension: 1280)),
           (try? PhotoStore.save(jpeg.data, appId: appId, id: id)) != nil {
            poster = PhotoStore.reference(id: id)
        }
        return StoredVideo(ref: VideoStore.reference(id: id), poster: poster, facts: facts, createdAt: ISO8601DateFormatter().string(from: Date()))
    }

    private func runVideoCallbacks(_ actions: [DSL.Model.Action], context: VariableContext, store: VariableStoreProtocol?) {
        for child in actions { executeAction(child, context: context, store: store) }
    }
}
