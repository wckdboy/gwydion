#if os(iOS)
import Observation
import SwiftUI
import UniformTypeIdentifiers
import WebKit

/// A request to leave the space, waiting for the user's answer.
struct LeaveRequest: Identifiable, Equatable {
    let id = UUID()
    let url: URL
    let reason: LeaveReason
    /// The popup window asked, so the question is shown over the popup.
    let fromPopup: Bool
}

/// A page's own `alert()` or `confirm()`, shown natively with the page's host so it cannot pose as Gwydion.
/// `finish` answers WebKit exactly once.
@MainActor
final class PageDialog: Identifiable {
    let id = UUID()
    let host: String
    let message: String
    let isConfirm: Bool
    /// Asked by the popup window, so it is shown over the popup.
    let fromPopup: Bool
    private var complete: ((Bool) -> Void)?

    init(host: String, message: String, isConfirm: Bool, fromPopup: Bool, complete: @escaping (Bool) -> Void) {
        self.host = host
        self.message = message
        self.isConfirm = isConfirm
        self.fromPopup = fromPopup
        self.complete = complete
    }

    func finish(_ confirmed: Bool) {
        complete?(confirmed)
        complete = nil
    }
}

/// A file picker the page asked for (`<input type=file>`). Files only: no camera or photo-library access.
/// `finish` answers WebKit exactly once.
@MainActor
final class FilePickRequest: Identifiable {
    let id = UUID()
    let allowsMultiple: Bool
    private var complete: (([URL]?) -> Void)?

    init(allowsMultiple: Bool, complete: @escaping ([URL]?) -> Void) {
        self.allowsMultiple = allowsMultiple
        self.complete = complete
    }

    func finish(_ urls: [URL]?) {
        complete?(urls)
        complete = nil
    }
}

/// A sign-in or other popup window inside the space (same data store as the main view). Its address and security
/// are shown, like the main view's, so a sign-in page's origin is always visible.
@MainActor
@Observable
final class PopupWindow: Identifiable {
    let id = UUID()
    @ObservationIgnored let webView: WKWebView
    private(set) var url: URL?
    private(set) var hasOnlySecureContent = true
    @ObservationIgnored private var observations: [NSKeyValueObservation] = []

    init(webView: WKWebView) {
        self.webView = webView
        observations = [
            webView.observe(\.url, options: [.initial, .new]) { [weak self] view, _ in
                MainActor.assumeIsolated { self?.url = view.url ?? self?.url }
            },
            webView.observe(\.hasOnlySecureContent, options: [.initial, .new]) { [weak self] view, _ in
                MainActor.assumeIsolated { self?.hasOnlySecureContent = view.hasOnlySecureContent }
            },
        ]
    }

    func invalidate() {
        observations.forEach { $0.invalidate() }
        observations = []
    }
}

/// State of one open space's browser. Reads only what WebKit reports about navigation (address, title, progress,
/// security); never page content.
@MainActor
@Observable
final class WebSpaceBrowserModel {
    private(set) var currentURL: URL?
    private(set) var pageTitle: String = ""
    private(set) var progress: Double = 0
    private(set) var isLoading = false
    private(set) var canGoBack = false
    private(set) var canGoForward = false
    /// Every resource of the page came over an encrypted connection.
    private(set) var hasOnlySecureContent = true
    private(set) var loadError: String?
    var leaveRequest: LeaveRequest?
    var pageDialog: PageDialog?
    var filePick: FilePickRequest?
    var popup: PopupWindow?

    @ObservationIgnored weak var webView: WKWebView?
    /// Tears down the popup's web view when its sheet is dismissed (set by the coordinator).
    @ObservationIgnored var closePopup: ((WKWebView) -> Void)?
    @ObservationIgnored private var observations: [NSKeyValueObservation] = []

    var host: String? { currentURL?.host(percentEncoded: false) }

    func attach(_ webView: WKWebView) {
        self.webView = webView
        observations = [
            webView.observe(\.url, options: [.initial, .new]) { [weak self] view, _ in
                MainActor.assumeIsolated { self?.currentURL = view.url ?? self?.currentURL }
            },
            webView.observe(\.title, options: [.initial, .new]) { [weak self] view, _ in
                MainActor.assumeIsolated { self?.pageTitle = view.title ?? "" }
            },
            webView.observe(\.estimatedProgress, options: [.initial, .new]) { [weak self] view, _ in
                MainActor.assumeIsolated { self?.progress = view.estimatedProgress }
            },
            webView.observe(\.isLoading, options: [.initial, .new]) { [weak self] view, _ in
                MainActor.assumeIsolated { self?.isLoading = view.isLoading }
            },
            webView.observe(\.canGoBack, options: [.initial, .new]) { [weak self] view, _ in
                MainActor.assumeIsolated { self?.canGoBack = view.canGoBack }
            },
            webView.observe(\.canGoForward, options: [.initial, .new]) { [weak self] view, _ in
                MainActor.assumeIsolated { self?.canGoForward = view.canGoForward }
            },
            webView.observe(\.hasOnlySecureContent, options: [.initial, .new]) { [weak self] view, _ in
                MainActor.assumeIsolated { self?.hasOnlySecureContent = view.hasOnlySecureContent }
            },
        ]
    }

    func detach() {
        observations.forEach { $0.invalidate() }
        observations = []
        webView = nil
        popup = nil
        // Answer anything the page is still waiting for, so WebKit is never left hanging.
        pageDialog?.finish(false)
        pageDialog = nil
        filePick?.finish(nil)
        filePick = nil
    }

    func goBack() { webView?.goBack() }
    func goForward() { webView?.goForward() }

    func reloadOrStop() {
        guard let webView else { return }
        if webView.isLoading {
            webView.stopLoading()
        } else {
            loadError = nil
            if webView.url == nil, let currentURL { webView.load(URLRequest(url: currentURL)) } else { webView.reload() }
        }
    }

    func load(_ url: URL) {
        loadError = nil
        webView?.load(URLRequest(url: url))
    }

    func requestLeave(_ url: URL, reason: LeaveReason, fromPopup: Bool) {
        // One question at a time; a link and its new-window request can ask for the same address twice.
        if let pending = leaveRequest, pending.url == url { return }
        leaveRequest = LeaveRequest(url: url, reason: reason, fromPopup: fromPopup)
    }

    func didStartLoading() { loadError = nil }

    func didFail(_ error: any Error) {
        let nsError = error as NSError
        // Cancelled loads and loads this space refused on purpose are not failures.
        if nsError.domain == NSURLErrorDomain, nsError.code == NSURLErrorCancelled { return }
        if nsError.domain == WKError.errorDomain, nsError.code == 102 { return } // frame load interrupted by policy
        loadError = nsError.localizedDescription
    }
}

/// The space's `WKWebView`: top-level HTTPS navigation in the space's own persistent data store, with the
/// navigation policy of ADR-0005. No scripts, styles or message handlers are added, and the user agent is WebKit's
/// default.
struct WebSpaceWebView: UIViewRepresentable {
    let space: WebSpace
    let library: WebSpaceLibrary
    let model: WebSpaceBrowserModel
    let lowDataMode: Bool

    func makeCoordinator() -> Coordinator {
        Coordinator(spaceID: space.id, library: library, model: model)
    }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = WebKitDataStores.store(for: space.dataStoreID)
        configuration.allowsInlineMediaPlayback = true
        configuration.allowsPictureInPictureMediaPlayback = true
        // Sound always waits for a tap; in Low Data Mode, all media does.
        configuration.mediaTypesRequiringUserActionForPlayback = lowDataMode ? .all : .audio
        configuration.upgradeKnownHostsToHTTPS = true
        configuration.dataDetectorTypes = []
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        configuration.preferences.isFraudulentWebsiteWarningEnabled = true
        configuration.defaultWebpagePreferences.preferredContentMode = .recommended

        let webView = WKWebView(frame: .zero, configuration: configuration)
        context.coordinator.configure(webView, storeID: space.dataStoreID)
        model.attach(webView)
        webView.load(URLRequest(url: space.startURL))
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {}

    static func dismantleUIView(_ webView: WKWebView, coordinator: Coordinator) {
        coordinator.tearDown(webView)
    }

    /// Navigation and window delegate for the main view and its popups.
    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        let spaceID: UUID
        let library: WebSpaceLibrary
        let model: WebSpaceBrowserModel
        /// Store each web view uses, for the open-view count that gates store deletion.
        private var storeIDs: [ObjectIdentifier: UUID] = [:]

        init(spaceID: UUID, library: WebSpaceLibrary, model: WebSpaceBrowserModel) {
            self.spaceID = spaceID
            self.library = library
            self.model = model
        }

        private var policy: WebSpaceNavigationPolicy? {
            library.space(id: spaceID).map(WebSpaceNavigationPolicy.init(space:))
        }

        func configure(_ webView: WKWebView, storeID: UUID) {
            webView.navigationDelegate = self
            webView.uiDelegate = self
            webView.allowsBackForwardNavigationGestures = true
            webView.allowsLinkPreview = true
            webView.isInspectable = false
            storeIDs[ObjectIdentifier(webView)] = storeID
            library.webViewOpened(storeID: storeID)
            model.closePopup = { [weak self] popup in self?.tearDown(popup) }
        }

        func tearDown(_ webView: WKWebView) {
            webView.stopLoading()
            webView.navigationDelegate = nil
            webView.uiDelegate = nil
            if let popup = model.popup?.webView, popup !== webView { tearDown(popup) }
            if webView === model.webView { model.detach() }
            if model.popup?.webView === webView {
                model.popup?.invalidate()
                model.popup = nil
            }
            guard let storeID = storeIDs.removeValue(forKey: ObjectIdentifier(webView)) else { return }
            // Report after this run-loop turn, once SwiftUI has released the view.
            Task { @MainActor [library] in library.webViewClosed(storeID: storeID) }
        }

        private func isPopup(_ webView: WKWebView) -> Bool {
            model.popup?.webView === webView
        }

        private func target(of action: WKNavigationAction) -> WebSpaceNavigationRequest.Target {
            guard let frame = action.targetFrame else { return .newWindow }
            return frame.isMainFrame ? .mainFrame : .subframe
        }

        // MARK: WKNavigationDelegate

        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
            guard let policy else { return .cancel }
            let request = WebSpaceNavigationRequest(
                url: navigationAction.request.url,
                target: target(of: navigationAction),
                isUserAction: navigationAction.navigationType == .linkActivated || navigationAction.navigationType == .formSubmitted,
                isDownload: navigationAction.shouldPerformDownload
            )
            switch policy.decide(request) {
            case .allow, .openPopup:
                // `.openPopup` continues to `createWebViewWith`, which opens the window.
                return .allow
            case let .askToLeave(url, reason):
                model.requestLeave(url, reason: reason, fromPopup: isPopup(webView))
                return .cancel
            case .block:
                return .cancel
            }
        }

        func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse) async -> WKNavigationResponsePolicy {
            guard let policy else { return .cancel }
            let disposition = (navigationResponse.response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Disposition") ?? ""
            let decision = policy.decideResponse(
                url: navigationResponse.response.url,
                isMainFrame: navigationResponse.isForMainFrame,
                canShowMIMEType: navigationResponse.canShowMIMEType,
                isAttachment: disposition.lowercased().hasPrefix("attachment")
            )
            switch decision {
            case .allow, .openPopup:
                return .allow
            case let .askToLeave(url, reason):
                model.requestLeave(url, reason: reason, fromPopup: isPopup(webView))
                return .cancel
            case .block:
                return .cancel
            }
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            if webView === model.webView { model.didStartLoading() }
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
            if webView === model.webView { model.didFail(error) }
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
            if webView === model.webView { model.didFail(error) }
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            webView.reload()
        }

        // MARK: WKUIDelegate

        func webView(
            _ webView: WKWebView,
            createWebViewWith configuration: WKWebViewConfiguration,
            for navigationAction: WKNavigationAction,
            windowFeatures: WKWindowFeatures
        ) -> WKWebView? {
            guard let policy else { return nil }
            let request = WebSpaceNavigationRequest(
                url: navigationAction.request.url,
                target: .newWindow,
                isUserAction: navigationAction.navigationType == .linkActivated
            )
            switch policy.decide(request) {
            case .openPopup, .allow:
                if let existing = model.popup?.webView {
                    // One popup at a time: a window opened from the popup replaces its page.
                    existing.load(navigationAction.request)
                    return nil
                }
                // WebKit requires the configuration it passes (same data store and process), so the popup can talk
                // to the page that opened it, as sign-in popups do.
                let popup = WKWebView(frame: .zero, configuration: configuration)
                configure(popup, storeID: storeIDs[ObjectIdentifier(webView)] ?? library.space(id: spaceID)?.dataStoreID ?? UUID())
                model.popup = PopupWindow(webView: popup)
                return popup
            case let .askToLeave(url, reason):
                model.requestLeave(url, reason: reason, fromPopup: isPopup(webView))
                return nil
            case .block:
                return nil
            }
        }

        func webViewDidClose(_ webView: WKWebView) {
            if isPopup(webView) { tearDown(webView) }
        }

        func webView(
            _ webView: WKWebView,
            runJavaScriptAlertPanelWithMessage message: String,
            initiatedByFrame frame: WKFrameInfo
        ) async {
            await withCheckedContinuation { continuation in
                model.pageDialog = PageDialog(host: frame.securityOrigin.host, message: message, isConfirm: false, fromPopup: isPopup(webView)) { _ in
                    continuation.resume()
                }
            }
        }

        func webView(
            _ webView: WKWebView,
            runJavaScriptConfirmPanelWithMessage message: String,
            initiatedByFrame frame: WKFrameInfo
        ) async -> Bool {
            await withCheckedContinuation { continuation in
                model.pageDialog = PageDialog(host: frame.securityOrigin.host, message: message, isConfirm: true, fromPopup: isPopup(webView)) { confirmed in
                    continuation.resume(returning: confirmed)
                }
            }
        }

        func webView(
            _ webView: WKWebView,
            runJavaScriptTextInputPanelWithPrompt prompt: String,
            defaultText: String?,
            initiatedByFrame frame: WKFrameInfo
        ) async -> String? {
            nil
        }

        /// Camera and microphone are not offered to web spaces (the app declares no capture use).
        func webView(
            _ webView: WKWebView,
            decideMediaCapturePermissionsFor origin: WKSecurityOrigin,
            initiatedBy frame: WKFrameInfo,
            type: WKMediaCaptureType
        ) async -> WKPermissionDecision {
            .deny
        }

        func webView(
            _ webView: WKWebView,
            requestDeviceOrientationAndMotionPermissionFor origin: WKSecurityOrigin,
            initiatedByFrame frame: WKFrameInfo
        ) async -> WKPermissionDecision {
            .deny
        }

        /// Uploads choose from Files only, so the system's camera option (which needs a capture permission the app
        /// does not declare) never appears.
        func webView(
            _ webView: WKWebView,
            runOpenPanelWith parameters: WKOpenPanelParameters,
            initiatedByFrame frame: WKFrameInfo
        ) async -> [URL]? {
            await withCheckedContinuation { continuation in
                model.filePick = FilePickRequest(allowsMultiple: parameters.allowsMultipleSelection) { urls in
                    continuation.resume(returning: urls)
                }
            }
        }
    }
}

/// A popup's web view, shown in a sheet over the space.
struct PopupWebView: UIViewRepresentable {
    let webView: WKWebView

    func makeUIView(context: Context) -> WKWebView { webView }
    func updateUIView(_ webView: WKWebView, context: Context) {}
}
#endif
