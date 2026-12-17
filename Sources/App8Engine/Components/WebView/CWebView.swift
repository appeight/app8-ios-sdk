//
//  CWebView.swift
//  App8Engine
//
//  `webView` (components/web-view.md): a WKWebView with no bridge to the app.
//  The page gets no script handlers and no app data; it keeps its own,
//  non-persistent data store unless `shared` is true. Hosts outside
//  `allowedHosts` open in the in-app browser.
//

import UIKit
import Combine
import SafariServices
import WebKit

final class CWebViewViewModel: CBaseViewModel<DSL.Model.Component.WebView.C> {}

final class CWebView: App8BaseView<DSL.Model.Component.WebView.C>, CViewProtocol, WKNavigationDelegate, WKUIDelegate {

    typealias Rules = DSL.Model.Component.WebView.Rules

    weak var materialView: MaterialView?
    let contentView = UIView()
    private(set) var webView: WKWebView?
    private var viewModel: CWebViewViewModel?
    private var propertiesCancellable: AnyCancellable?
    private var variablesCancellable: AnyCancellable?
    private var observations: [NSKeyValueObservation] = []
    /// The address last asked for by `url`, so a variable change reloads only when it differs.
    private(set) var requestedURL: URL?

    /// Shared web views use the default store; the others one each.
    static let isDebugBuild: Bool = {
        #if DEBUG
        return true
        #else
        return false
        #endif
    }()

    override func setup() {
        super.setup()
        addSubview(contentView)
        contentView.cMakeEqualToSuperview()
    }

    func configure(viewModel: CWebViewViewModel, superview: UIView? = nil, animated: Bool = true) {
        guard let superview = superview ?? self.superview else { return }
        self.viewModel = viewModel
        bindLayout(
            viewModel.layout,
            in: superview,
            viewRegistry: viewModel.service.componentRegistry.viewRegistry,
            parentComponentPath: viewModel.parentPath,
            keyboardService: viewModel.service.context.keyboardService,
            animated: animated
        )
        bindStyle(viewModel.style, animation: viewModel.animation)
        makeWebView(shared: viewModel.currentProperties.shared == true)
        applyCurrentProperties()
        propertiesCancellable = viewModel.properties
            .receiveOnMain()
            .sink { [weak self] _ in self?.applyCurrentProperties() }
        variablesCancellable = viewModel.variablesChanged
            .receiveOnMain()
            .sink { [weak self] _ in self?.applyCurrentProperties() }
    }

    private func makeWebView(shared: Bool) {
        guard webView == nil else { return }
        let config = WKWebViewConfiguration()
        config.websiteDataStore = shared ? .default() : .nonPersistent()
        config.allowsInlineMediaPlayback = true
        let web = WKWebView(frame: bounds, configuration: config)
        web.navigationDelegate = self
        web.uiDelegate = self
        web.allowsBackForwardNavigationGestures = true
        web.isOpaque = false
        web.backgroundColor = .clear
        web.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(web)
        NSLayoutConstraint.activate([
            web.topAnchor.constraint(equalTo: contentView.topAnchor),
            web.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
            web.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            web.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
        ])
        observations = [
            web.observe(\.estimatedProgress, options: [.new]) { [weak self] web, _ in
                MainActor.assumeIsolated { self?.write(\.progressVariable, Double(web.estimatedProgress)) }
            },
            web.observe(\.title, options: [.new]) { [weak self] web, _ in
                MainActor.assumeIsolated { self?.write(\.titleVariable, web.title ?? "") }
            },
        ]
        webView = web
    }

    private func write(_ key: KeyPath<DSL.Model.Component.WebView.Properties, String?>, _ value: Any) {
        guard let vm = viewModel, let name = vm.currentProperties[keyPath: key], !name.isEmpty else { return }
        try? vm.variableStore.setValue(name: name, value: value)
    }

    private func applyCurrentProperties() {
        guard let vm = viewModel, let web = webView else { return }
        guard let raw = vm.currentProperties.url else { return }
        let text = vm.resolvePropertyToString(raw).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let url = URL(string: text) else { return }
        guard url != requestedURL else { return }
        requestedURL = url
        guard Rules.loadable(url, debug: Self.isDebugBuild) else {
            vm.service.context.logger.warning("webView '\(vm.componentPath)': \(text) is not https; not loaded")
            runActions(.onError, ["error": ["message": "Only https addresses load", "url": text]])
            return
        }
        web.load(URLRequest(url: url))
    }

    /// The hosts the view itself opens: `allowedHosts`, else the host of `url`.
    private var allowedHosts: [String] {
        if let list = viewModel?.currentProperties.allowedHosts, !list.isEmpty { return list }
        return requestedURL?.host.map { [$0] } ?? []
    }

    private func runActions(_ trigger: DSL.Model.ActionTrigger, _ scope: [String: Any]) {
        guard let vm = viewModel else { return }
        vm.dispatchTrigger(trigger) { action in
            var context = vm.getVariableContext()
            for (name, value) in scope { context = context.overlaying(name, value: value) }
            vm.executeAction(action, context: context)
        }
    }

    // MARK: - WKNavigationDelegate

    /// What happens to a main-frame navigation to `url`.
    enum Policy: Equatable {
        case allow          // loads here; onNavigate runs
        case prevented      // not loaded; onNavigate runs with navigation.prevented
        case inAppBrowser   // another host: the in-app browser
        case system         // tel:, mailto:, app links
        case refuse         // not https (http only on a local host in debug builds)
    }

    func policy(for url: URL) -> Policy {
        let text = url.absoluteString
        if (viewModel?.currentProperties.prevent ?? []).contains(where: { Rules.matches(text, pattern: $0) }) { return .prevented }
        let scheme = url.scheme?.lowercased() ?? ""
        if scheme == "about" || scheme == "blob" || scheme == "data" { return .allow }
        if scheme != "https" && scheme != "http" { return .system }
        if !Rules.loadable(url, debug: Self.isDebugBuild) { return scheme == "https" ? .inAppBrowser : .refuse }
        return Rules.hostAllowed(url.host, patterns: allowedHosts) ? .allow : .inAppBrowser
    }

    /// Runs the navigation's actions and says whether the view loads it.
    func navigate(to url: URL) -> Bool {
        let decided = policy(for: url)
        let navigation: [String: Any] = ["url": url.absoluteString, "host": url.host ?? "", "prevented": decided == .prevented]
        switch decided {
        case .allow:
            runActions(.onNavigate, ["navigation": navigation])
            return true
        case .prevented:
            runActions(.onNavigate, ["navigation": navigation])
        case .inAppBrowser:
            openInAppBrowser(url)
        case .system:
            UIApplication.shared.open(url)
        case .refuse:
            break
        }
        return false
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        guard let url = action.request.url else { return decisionHandler(.cancel) }
        // Frames inside the page load as the page wants.
        guard action.targetFrame?.isMainFrame ?? true else { return decisionHandler(.allow) }
        decisionHandler(navigate(to: url) ? .allow : .cancel)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        runActions(.onLoad, ["navigation": ["url": webView.url?.absoluteString ?? "", "title": webView.title ?? ""]])
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
        failed(error)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
        failed(error)
    }

    private func failed(_ error: any Error) {
        let ns = error as NSError
        // A navigation the view cancelled itself (prevent, another host) is no error.
        if ns.domain == NSURLErrorDomain && ns.code == NSURLErrorCancelled { return }
        if ns.domain == "WebKitErrorDomain" && ns.code == 102 { return }
        runActions(.onError, ["error": ["message": ns.localizedDescription, "code": ns.code, "url": requestedURL?.absoluteString ?? ""]])
    }

    // MARK: - WKUIDelegate

    /// `target="_blank"` and `window.open`: the same view when allowed, else the in-app browser.
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = action.request.url, navigate(to: url) { webView.load(action.request) }
        return nil
    }

    private func openInAppBrowser(_ url: URL) {
        guard let window = window, var top = window.rootViewController else { return }
        while let presented = top.presentedViewController, !presented.isBeingDismissed { top = presented }
        let safari = SFSafariViewController(url: url)
        safari.modalPresentationStyle = .pageSheet
        top.present(safari, animated: true)
    }

    // MARK: - Style

    override func applyStyle(
        _ style: Content.Style?,
        animated: Bool = true,
        duration: TimeInterval = 0.25,
        options: UIView.AnimationOptions = [.curveEaseInOut],
        useSpring: Bool = false
    ) {
        super.applyStyle(style, animated: animated, duration: duration, options: options, useSpring: useSpring)
        applyBaseStyle(style, animated: animated, duration: duration, options: options, useSpring: useSpring)
    }

    deinit {
        observations.removeAll()
    }
}
