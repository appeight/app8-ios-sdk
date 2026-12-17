//
//  CBaseViewModel+WebFlow.swift
//  App8Engine
//
//  `openURL` with `returnURL` (actions.md, "Web flow with a return").
//

import Combine
import Foundation

/// A web flow's page address now: ready, still empty, or not an http(s) address.
enum WebFlowPage { case ready(URL), waiting, invalid }

extension CBaseViewModel {

    func runWebFlow(_ action: DSL.Model.Action, context: VariableContext, store: VariableStoreProtocol?) {
        let logger = service.context.logger
        let onReturn = action.onReturn?.actions ?? []
        let onCancel = action.onCancel?.actions ?? []
        let cancelNow = { [weak self] (reason: String) in
            logger.warning("openURL web flow: \(reason) — onCancel runs. componentPath='\(self?.componentPath ?? "")'")
            for child in onCancel { self?.executeAction(child, context: context, store: store) }
        }
        let returnURL = action.returnURL.map { resolveActionValue($0, context: context) as? String ?? "" } ?? ""
        guard !returnURL.isEmpty else { return cancelNow("returnURL is empty") }
        if let open = service.context.webFlow, open.isOpen { return cancelNow("another web flow is open") }

        let flow = WebFlow(returnURL: returnURL, context: service.context) { [weak self] outcome in
            // Callbacks only while the screen that opened the flow is there.
            guard let self else { return }
            switch outcome {
            case .returned(let url, let query):
                let scoped = context.overlaying("returned", value: ["url": url, "query": query])
                for child in onReturn { self.executeAction(child, context: scoped, store: store) }
            case .cancelled:
                for child in onCancel { self.executeAction(child, context: context, store: store) }
            }
        }
        service.context.webFlow = flow

        let page: () -> WebFlowPage = { [weak self] in
            guard let self, let raw = action.url, let text = self.resolveActionValue(raw, context: context) as? String, !text.isEmpty else { return .waiting }
            guard let url = URL(string: text), let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return .invalid }
            return .ready(url)
        }
        let fullScreen = action.urlPresentation == .fullScreen
        switch page() {
        case .invalid:
            flow.close(running: nil)
            cancelNow("url is not an http(s) address")
        case .ready(let url):
            flow.open(url: url, fullScreen: fullScreen) { _ in {} }
        case .waiting:
            var changes = [variableStore.anyVariableChanged, service.appVariableStore.anyVariableChanged]
            if let store { changes.append(store.anyVariableChanged) }
            flow.open(url: nil, fullScreen: fullScreen) { ready in
                let watch = Publishers.MergeMany(changes).receive(on: DispatchQueue.main).sink { _ in
                    MainActor.assumeIsolated {
                        switch page() {
                        case .waiting: return
                        case .ready(let url): ready(url)
                        case .invalid: ready(nil)
                        }
                    }
                }
                return { watch.cancel() }
            }
        }
    }
}
