import UIKit

/// Values of the system actions `copyToClipboard`, `share` and `wait`
/// (app8-dsl `docs/actions.md`, 0.7.27).
enum SystemActions {

    /// Where `copyToClipboard` writes (the system clipboard; tests replace it:
    /// reading the system clipboard in a test asks for paste permission).
    @MainActor static var writeClipboard: (String) -> Void = { UIPasteboard.general.string = $0 }

    /// The text `copyToClipboard` copies: a string, or a number or boolean as
    /// its text. Empty, null and other values copy nothing.
    static func clipboardText(_ value: Any?) -> String? {
        switch value {
        case let text as String: return text.isEmpty ? nil : text
        case let flag as Bool: return flag ? "true" : "false"
        case let number as NSNumber: return Formatting.plain(number)
        default: return nil
        }
    }

    /// `wait.seconds`: a number (or numeric text); negative or missing is 0.
    static func seconds(_ value: Any?) -> TimeInterval {
        let raw: Double? = switch value {
        case let number as NSNumber: number.doubleValue
        case let text as String: Double(text.trimmingCharacters(in: .whitespaces))
        default: nil
        }
        guard let raw, raw.isFinite else { return 0 }
        return max(0, raw)
    }

    /// One `share` item after its expressions are worked out.
    enum ShareItem: Equatable {
        case url(URL)
        case text(String)
        case image(String)
        /// A `video://` reference of this app (photos.md, "Videos").
        case video(String)
    }

    /// `share.items` resolved: each `{ url }`, `{ text }`, `{ image }` or `{ video }`
    /// with a value, in order. An item with an empty value, a link that is not a
    /// URL, or a video that is not a `video://` reference is left out.
    static func shareItems(_ raw: Any?) -> [ShareItem] {
        guard let list = raw as? [Any] else { return [] }
        return list.compactMap { element in
            guard let item = element as? [String: Any] else { return nil }
            if let link = item["url"] as? String, !link.isEmpty {
                return URL(string: link).map { .url($0) }
            }
            if let text = item["text"].flatMap(clipboardText) {
                return .text(text)
            }
            if let image = item["image"] as? String, !image.isEmpty {
                return .image(image)
            }
            if let video = item["video"] as? String, VideoStore.videoId(video) != nil {
                return .video(video)
            }
            return nil
        }
    }
}

private enum Formatting {
    static func plain(_ number: NSNumber) -> String {
        let value = number.doubleValue
        if value.rounded() == value, abs(value) < 1e15 { return String(Int64(value)) }
        return "\(value)"
    }
}

/// Running `wait` actions, by screen and id. A wait whose screen closed does
/// not run its `then`; a wait started again with the same id on the same
/// screen replaces the one still waiting.
@MainActor
enum WaitTimers {

    private final class Entry {
        weak var screen: AnyObject?
        let task: Task<Void, Never>
        init(screen: AnyObject?, task: Task<Void, Never>) {
            self.screen = screen
            self.task = task
        }
    }

    private static var running: [String: Entry] = [:]

    /// Number of named waits still waiting (tests).
    static var namedCount: Int {
        running = running.filter { !$0.value.task.isCancelled && $0.value.screen != nil }
        return running.count
    }

    /// Runs `body` after `seconds` unless `screen` is gone by then. With an
    /// `id`, a wait of the same id on the same screen is stopped first.
    static func start(id: String?, screen: AnyObject, seconds: TimeInterval, body: @escaping @MainActor () -> Void) {
        let key = id.flatMap { $0.isEmpty ? nil : "\(ObjectIdentifier(screen).hashValue)|\($0)" }
        if let key { running.removeValue(forKey: key)?.task.cancel() }
        weak var weakScreen = screen
        let task = Task { @MainActor in
            if seconds > 0 {
                try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            } else {
                await Task.yield()
            }
            guard !Task.isCancelled, weakScreen != nil else { return }
            if let key { running.removeValue(forKey: key) }
            body()
        }
        if let key { running[key] = Entry(screen: screen, task: task) }
    }
}

extension CBaseViewModel {

    /// The screen's variable store: lives exactly as long as the screen.
    var screenScopeStore: AnyObject {
        var store: ScopedVariableStore = variableStore
        while let parent = store.parent as? ScopedVariableStore, parent !== service.appVariableStore {
            store = parent
        }
        return store
    }

    /// A modal's `onResult` (navigation.md, "Result from a modal"): runs on
    /// this screen with `result` in scope once the modal has closed; nothing
    /// when this screen is gone by then.
    func resultHandler(_ action: DSL.Model.Action, context: VariableContext?, store: VariableStoreProtocol?) -> (@MainActor (Any?) -> Void)? {
        guard let actions = action.onResult?.actions, !actions.isEmpty else { return nil }
        let base = context ?? (store.map { VariableContext(store: $0) } ?? getVariableContext())
        let alive = serviceLiveness()
        return { [weak self] value in
            guard let self, alive() else { return }
            let ctx = base.overlaying("result", value: value ?? NSNull())
            for child in actions { self.executeAction(child, context: ctx, store: store) }
        }
    }

    /// `share`: the system share sheet with the resolved items over the top
    /// screen; pictures are loaded first. `onSuccess` when the person shared,
    /// `onCancel` when the sheet closed without sharing.
    func runShare(_ action: DSL.Model.Action, context: VariableContext, store: VariableStoreProtocol?) {
        let items = SystemActions.shareItems(action.items.map { resolveActionValue($0.value, context: context) })
        guard !items.isEmpty else {
            service.context.logger.debug("share: no item has a value — nothing opens. componentPath='\(componentPath)'")
            return
        }
        let onSuccess = action.onSuccess?.actions ?? []
        let onCancel = action.onCancel?.actions ?? []
        let loader = service.imageLoader
        let dataSource = service.dataSource
        let appId = service.context.persistenceId
        Task { @MainActor [weak self] in
            var activityItems: [Any] = []
            for item in items {
                switch item {
                case .url(let url): activityItems.append(url)
                case .text(let text): activityItems.append(text)
                case .video(let ref):
                    if let id = VideoStore.videoId(ref), let file = VideoStore.fileURL(appId: appId, id: id) { activityItems.append(file) }
                case .image(let source):
                    if source.hasPrefix("http://") || source.hasPrefix("https://") {
                        if let image = await loader.loadImage(urlString: source) { activityItems.append(image) }
                    } else if let data = try? await dataSource.getAsset(assetId: nil, assetName: source),
                              let image = UIImage(data: data) {
                        activityItems.append(image)
                    } else if let image = UIImage(named: source) {
                        activityItems.append(image)
                    }
                }
            }
            guard let self, !activityItems.isEmpty else { return }
            let sheet = UIActivityViewController(activityItems: activityItems, applicationActivities: nil)
            sheet.completionWithItemsHandler = { [weak self] _, completed, _, _ in
                guard let self else { return }
                for next in completed ? onSuccess : onCancel {
                    self.executeAction(next, context: context, store: store)
                }
            }
            guard let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene,
                  let root = scene.keyWindow?.rootViewController else { return }
            var top = root
            while let presented = top.presentedViewController { top = presented }
            if let popover = sheet.popoverPresentationController {
                popover.sourceView = top.view
                popover.sourceRect = CGRect(x: top.view.bounds.midX, y: top.view.bounds.midY, width: 0, height: 0)
                popover.permittedArrowDirections = []
            }
            top.present(sheet, animated: true)
        }
    }
}
