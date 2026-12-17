//
//  WebFlow.swift
//  App8Engine
//
//  A web flow (actions.md, "Web flow with a return"): `openURL` with
//  `returnURL` opens a site page in the app; the link back closes it and
//  runs `onReturn` with `returned`. One flow at a time per app instance.
//

import AuthenticationServices
import SafariServices
import UIKit

@MainActor
final class WebFlow: NSObject {

    enum Outcome {
        case returned(url: String, query: [String: String])
        case cancelled
    }

    /// The link start the flow accepts.
    let returnURL: String
    private var finish: ((Outcome) -> Void)?
    private weak var spinner: UIViewController?
    private weak var browser: UIViewController?
    private var authSession: ASWebAuthenticationSession?
    private var urlWatch: (() -> Void)?
    private var sessionObserver: NSObjectProtocol?
    private weak var context: App8Context?

    init(returnURL: String, context: App8Context, finish: @escaping (Outcome) -> Void) {
        self.returnURL = returnURL
        self.context = context
        self.finish = finish
        super.init()
        sessionObserver = NotificationCenter.default.addObserver(forName: .app8SessionEnded, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.close(running: nil) }
        }
    }

    var isOpen: Bool { finish != nil }

    // MARK: Matching

    /// True when `link` is `returnURL`, or starts with it followed by `/`, `?` or `#`
    /// (any link that starts with it when `returnURL` ends in one of these).
    static func matches(_ link: String, returnURL: String) -> Bool {
        guard !returnURL.isEmpty, link.hasPrefix(returnURL) else { return false }
        if link.count == returnURL.count { return true }
        if let last = returnURL.last, "/?#".contains(last) { return true }
        let next = link[link.index(link.startIndex, offsetBy: returnURL.count)]
        return "/?#".contains(next)
    }

    /// `returned`: the whole link and its query, decoded text; a repeated name keeps the last value.
    static func returned(_ link: String) -> (url: String, query: [String: String]) {
        var query: [String: String] = [:]
        for item in URLComponents(string: link)?.queryItems ?? [] { query[item.name] = item.value ?? "" }
        return (link, query)
    }

    /// Takes `link` when it is this flow's return: closes the flow and reports it.
    func take(_ link: URL) -> Bool {
        let text = link.absoluteString
        guard isOpen, Self.matches(text, returnURL: returnURL) else { return false }
        let returned = Self.returned(text)
        close(running: .returned(url: returned.url, query: returned.query))
        return true
    }

    // MARK: Opening

    /// Opens at `url`, or with a spinner until `url` is known (`waitForURL` calls back with it).
    func open(url: URL?, fullScreen: Bool, waitForURL: (@escaping (URL?) -> Void) -> (() -> Void)) {
        if let url { return load(url, fullScreen: fullScreen) }
        let holder = SpinnerViewController()
        holder.onClose = { [weak self] in self?.close(running: .cancelled) }
        holder.modalPresentationStyle = fullScreen ? .fullScreen : .pageSheet
        holder.presentationController?.delegate = self
        spinner = holder
        present(holder)
        urlWatch = waitForURL { [weak self] url in
            guard let self, self.isOpen else { return }
            self.urlWatch?()
            self.urlWatch = nil
            guard let url else { return self.close(running: .cancelled) }
            self.load(url, fullScreen: fullScreen)
        }
    }

    private func load(_ url: URL, fullScreen: Bool) {
        let scheme = URL(string: returnURL)?.scheme?.lowercased() ?? ""
        if !scheme.isEmpty, scheme != "http", scheme != "https" {
            // The system's web sign-in sheet sees a custom-scheme return itself.
            let session = ASWebAuthenticationSession(url: url, callbackURLScheme: scheme) { [weak self] callback, _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if let callback, self.take(callback) { return }
                    self.close(running: .cancelled)
                }
            }
            session.presentationContextProvider = self
            authSession = session
            if !session.start() { close(running: .cancelled) }
            return
        }
        let safari = SFSafariViewController(url: url)
        safari.delegate = self
        safari.modalPresentationStyle = fullScreen ? .fullScreen : .pageSheet
        safari.presentationController?.delegate = self
        browser = safari
        present(safari)
    }

    /// Tests present here instead of on screen.
    static var presentForTests: ((UIViewController) -> Void)?

    /// What is on screen now: the browser, the spinner, or nil (the system sign-in sheet or nothing).
    var shownForTests: UIViewController? { browser ?? spinner }

    private func present(_ viewController: UIViewController) {
        if let hook = Self.presentForTests { return hook(viewController) }
        guard let top = PhotoCapture.topViewController() else { return close(running: .cancelled) }
        top.app8PresentInScreenStyle(viewController)
    }

    // MARK: Closing

    /// Closes the flow's views and reports `outcome` (nil: reports nothing). Once.
    func close(running outcome: Outcome?) {
        guard let finish else { return }
        self.finish = nil
        urlWatch?()
        urlWatch = nil
        authSession?.cancel()
        authSession = nil
        if let sessionObserver { NotificationCenter.default.removeObserver(sessionObserver) }
        if context?.webFlow === self { context?.webFlow = nil }
        let shown = [browser, spinner].compactMap { $0 }
        let bottom = shown.last { $0.presentingViewController != nil }
        if let presenter = bottom?.presentingViewController {
            presenter.dismiss(animated: true) { if let outcome { finish(outcome) } }
        } else if let outcome {
            finish(outcome)
        }
    }
}

extension WebFlow: SFSafariViewControllerDelegate, UIAdaptivePresentationControllerDelegate, ASWebAuthenticationPresentationContextProviding {
    nonisolated func safariViewControllerDidFinish(_ controller: SFSafariViewController) {
        MainActor.assumeIsolated { close(running: .cancelled) }
    }

    nonisolated func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        MainActor.assumeIsolated { close(running: .cancelled) }
    }

    nonisolated func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        MainActor.assumeIsolated {
            PhotoCapture.topViewController()?.view.window ?? ASPresentationAnchor()
        }
    }
}

/// The sheet shown while the flow's URL is still on its way.
private final class SpinnerViewController: UIViewController {
    var onClose: (() -> Void)?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        let spinner = UIActivityIndicatorView(style: .large)
        spinner.translatesAutoresizingMaskIntoConstraints = false
        spinner.startAnimating()
        view.addSubview(spinner)
        let close = UIButton(type: .close, primaryAction: UIAction { [weak self] _ in self?.onClose?() })
        close.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(close)
        NSLayoutConstraint.activate([
            spinner.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            close.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 12),
            close.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -16),
        ])
    }
}
