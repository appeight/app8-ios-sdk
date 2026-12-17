//
//  CBaseViewModel+Clipboard.swift
//  App8Engine
//
//  `readClipboard` and `importImage` (app8-dsl docs/actions.md, 0.7.27).
//  Both run after the rest of the action list, like `request` and
//  `capturePhoto`; a picture ends in the photo store as a `photo://`
//  reference (photos.md), never as file data in a variable.
//

import UIKit

/// The clipboard as the engine reads it (tests replace it: reading the system
/// clipboard in a test would ask for paste permission).
@MainActor
protocol ClipboardSource {
    var hasStrings: Bool { get }
    var hasURLs: Bool { get }
    var hasImages: Bool { get }
    /// Reading: iOS shows its paste prompt when the clipboard is another app's.
    func read() -> (text: String?, url: URL?, image: UIImage?)
    /// Whether the text looks like a web link, without the prompt.
    func probablyWebURL(_ done: @escaping @MainActor @Sendable (Bool) -> Void)
}

@MainActor
struct SystemClipboard: ClipboardSource {
    var hasStrings: Bool { UIPasteboard.general.hasStrings }
    var hasURLs: Bool { UIPasteboard.general.hasURLs }
    var hasImages: Bool { UIPasteboard.general.hasImages }
    func read() -> (text: String?, url: URL?, image: UIImage?) {
        let board = UIPasteboard.general
        return (board.string, board.url, board.image)
    }
    func probablyWebURL(_ done: @escaping @MainActor @Sendable (Bool) -> Void) {
        let link: PartialKeyPath<UIPasteboard.DetectedValues> = \UIPasteboard.DetectedValues.probableWebURL
        UIPasteboard.general.detectPatterns(for: [link]) { result in
            let found = (try? result.get())?.contains(link) == true
            Task { @MainActor in done(found) }
        }
    }
}

enum ClipboardRead {
    @MainActor static var source: ClipboardSource = SystemClipboard()

    /// A text that is one web link (http or https) and nothing else.
    static func webURL(in text: String?) -> String? {
        guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty,
              let url = URL(string: text), let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https", url.host?.isEmpty == false,
              !text.contains(where: { $0.isWhitespace }) else { return nil }
        return text
    }
}

/// `importImage` limits (actions.md): http(s), a picture, at most 25 MB.
enum ImageImport {
    static let maxBytes = 25 * 1024 * 1024

    enum Failure: String, Error {
        case invalidURL, tooLarge, notAnImage, network
        var message: String {
            switch self {
            case .invalidURL: return "only http and https addresses"
            case .tooLarge: return "the picture is larger than 25 MB"
            case .notAnImage: return "the address does not give a picture"
            case .network: return "the picture could not be loaded"
            }
        }
    }

    /// The address when it is http or https (nil otherwise).
    static func address(_ value: Any?) -> URL? {
        guard let text = (value as? String)?.trimmingCharacters(in: .whitespaces), let url = URL(string: text),
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https", url.host?.isEmpty == false else { return nil }
        return url
    }

    /// A session without the app's cookies, credentials or cache.
    static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = 30
        return URLSession(configuration: config)
    }()

    /// Loads the picture's bytes: stops past `maxBytes`, refuses what is not a picture.
    static func load(_ url: URL, session: URLSession = session) async -> Result<Data, Failure> {
        var request = URLRequest(url: url)
        request.httpShouldHandleCookies = false
        do {
            let (bytes, response) = try await session.bytes(for: request)
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) { return .failure(.network) }
            if response.expectedContentLength > Int64(maxBytes) { return .failure(.tooLarge) }
            if let mime = response.mimeType?.lowercased(), !mime.hasPrefix("image/"), mime != "application/octet-stream" {
                return .failure(.notAnImage)
            }
            var data = Data()
            for try await byte in bytes {
                data.append(byte)
                if data.count > maxBytes { return .failure(.tooLarge) }
            }
            return .success(data)
        } catch {
            return .failure(.network)
        }
    }
}

/// What the background encode hands back to the main actor.
private struct EncodedPhoto: Sendable {
    let ref: String
    let width: Int
    let height: Int
}

extension CBaseViewModel {

    // MARK: - readClipboard

    func runReadClipboard(_ action: DSL.Model.Action, context: VariableContext, store: VariableStoreProtocol?) {
        let onSuccess = action.onSuccess?.actions ?? []
        let onError = action.onError?.actions ?? []
        let checkOnly = action.check.map { resolveActionValue($0.value, context: context) }.flatMap { $0 as? Bool } ?? false
        let source = ClipboardRead.source
        let alive = serviceLiveness()
        let fail = { [weak self] (code: String, message: String) in
            guard alive() else { return }
            self?.runClipboardCallbacks(onError, context: context.overlaying("error", value: ["code": code, "message": message]), store: store)
        }
        let hasText = source.hasStrings, hasURL = source.hasURLs, hasImage = source.hasImages
        guard hasText || hasURL || hasImage else {
            DispatchQueue.main.async { fail("empty", "the clipboard is empty") }
            return
        }
        if checkOnly {
            // detectPatterns: no paste prompt; the values themselves stay unread.
            source.probablyWebURL { [weak self] looksLikeLink in
                guard alive() else { return }
                let kinds: [String: Any] = ["hasText": hasText, "hasUrl": hasURL || looksLikeLink, "hasImage": hasImage]
                self?.runClipboardCallbacks(onSuccess, context: context.overlaying("clipboard", value: kinds), store: store)
            }
            return
        }
        // After the rest of the list, as a request: iOS may show its paste prompt now.
        DispatchQueue.main.async { [weak self] in
            guard alive() else { return }
            let read = source.read()
            guard read.text != nil || read.url != nil || read.image != nil else {
                // Kinds were there but nothing came back: the person said no to the prompt.
                fail("denied", "the clipboard was not shared")
                return
            }
            let text: Any = read.text.map { $0 as Any } ?? NSNull()
            let url: Any = read.url?.absoluteString ?? ClipboardRead.webURL(in: read.text) ?? NSNull()
            guard let image = read.image else {
                self?.runClipboardCallbacks(onSuccess, context: context.overlaying("clipboard", value: ["text": text, "url": url, "image": NSNull()]), store: store)
                return
            }
            self?.storePicture(image, source: "clipboard") { [weak self] photo in
                guard alive() else { return }
                let ref: Any = photo?["ref"] ?? NSNull()
                self?.runClipboardCallbacks(onSuccess, context: context.overlaying("clipboard", value: ["text": text, "url": url, "image": ref]), store: store)
            }
        }
    }

    // MARK: - importImage

    func runImportImage(_ action: DSL.Model.Action, context: VariableContext, store: VariableStoreProtocol?) {
        let onSuccess = action.onSuccess?.actions ?? []
        let onError = action.onError?.actions ?? []
        let resultVariable = action.resultVariable.flatMap { $0.isEmpty ? nil : $0 }
        let options = PhotoProcessing.Options(
            maxDimension: action.maxDimension.map { resolveActionValue($0.value, context: context) },
            quality: action.quality.map { resolveActionValue($0.value, context: context) },
            aspectRatio: action.aspectRatio.map { resolveActionValue($0.value, context: context) }
        )
        let appStore = service.appVariableStore
        let logger = service.context.logger
        let appId = service.context.persistenceId
        let alive = serviceLiveness()
        let fail = { [weak self] (failure: ImageImport.Failure) in
            guard alive() else { return }
            self?.runClipboardCallbacks(onError, context: context.overlaying("error", value: ["code": failure.rawValue, "message": failure.message]), store: store)
        }
        guard let url = ImageImport.address(action.url.map { resolveActionValue($0, context: context) }) else {
            DispatchQueue.main.async { fail(.invalidURL) }
            return
        }
        Task { @MainActor [weak self] in
            switch await ImageImport.load(url) {
            case .failure(let failure):
                fail(failure)
            case .success(let data):
                let stored = await Self.encodeAndStore(data: data, options: options, appId: appId)
                guard let stored else {
                    fail(.notAnImage)
                    return
                }
                // The screen's service may be gone by now (its screen closed): only the app store is safe then.
                guard let self, alive() else {
                    if let resultVariable, appStore.hasVariable(name: resultVariable) { try? appStore.setValue(name: resultVariable, value: stored["ref"] ?? "") }
                    return
                }
                if let resultVariable {
                    do { try (store ?? self.variableStore).setValue(name: resultVariable, value: stored["ref"] ?? "") }
                    catch { logger.error("importImage: could not write resultVariable '\(resultVariable)': \(error)") }
                }
                self.runClipboardCallbacks(onSuccess, context: context.overlaying("photo", value: stored.merging(["source": "url"]) { a, _ in a }), store: store)
            }
        }
    }

    // MARK: - Shared

    /// Encodes and stores a picture off the main thread; `photo` as capturePhoto gives it, or nil.
    private func storePicture(_ image: UIImage, source: String, done: @escaping @MainActor ([String: Any]?) -> Void) {
        let appId = service.context.persistenceId
        Task { @MainActor in
            let encoded = await Task.detached(priority: .userInitiated) { () -> EncodedPhoto? in
                guard let jpeg = PhotoProcessing.encode(image, options: PhotoProcessing.Options()),
                      let id = try? PhotoStore.save(jpeg.data, appId: appId) else { return nil }
                return EncodedPhoto(ref: PhotoStore.reference(id: id), width: jpeg.width, height: jpeg.height)
            }.value
            done(encoded.map { ["ref": $0.ref, "width": $0.width, "height": $0.height, "createdAt": ISO8601DateFormatter().string(from: Date()), "source": source] })
        }
    }

    private static func encodeAndStore(data: Data, options: PhotoProcessing.Options, appId: String) async -> [String: Any]? {
        let encoded = await Task.detached(priority: .userInitiated) { () -> EncodedPhoto? in
            guard let image = UIImage(data: data),
                  let jpeg = PhotoProcessing.encode(image, options: options),
                  let id = try? PhotoStore.save(jpeg.data, appId: appId) else { return nil }
            return EncodedPhoto(ref: PhotoStore.reference(id: id), width: jpeg.width, height: jpeg.height)
        }.value
        return encoded.map { ["ref": $0.ref, "width": $0.width, "height": $0.height, "createdAt": ISO8601DateFormatter().string(from: Date())] }
    }

    private func runClipboardCallbacks(_ actions: [DSL.Model.Action], context: VariableContext, store: VariableStoreProtocol?) {
        for child in actions { executeAction(child, context: context, store: store) }
    }
}
