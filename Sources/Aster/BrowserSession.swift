import AppKit
import Observation
import WebKit
import os

@MainActor @Observable
final class BrowserSession: NSObject, WKNavigationDelegate {
    let library: Library
    let defaults: UserDefaults
    let files = FileTransfers()
    var languageSelection: AppLanguage {
        didSet {
            defaults.set(languageSelection.rawValue, forKey: "appLanguage")
            refreshAutomaticLanguage()
        }
    }
    private var automaticLanguage: AppLanguage
    var language: AppLanguage { languageSelection == .automatic ? automaticLanguage : languageSelection }

    private(set) var view: WKWebView?
    private(set) var current: SidebarLink?
    private(set) var url: URL?
    private var pageTitle = "Grok"
    private var showsSignInTitle = false
    var title: String { showsSignInTitle ? language.text(.signIn) : pageTitle }
    private(set) var canGoBack = false
    private(set) var canGoForward = false
    private(set) var loading = false
    private(set) var clearing = false
    private enum PageFailure {
        case navigation(String)
        case processExited
    }
    private var pageFailure: PageFailure?
    var failure: String? {
        switch pageFailure {
        case .navigation(let detail): return detail
        case .processExited: return language.text(.pageProcessExited)
        case nil: return nil
        }
    }
    private(set) var blockedLoginHost: String?
    var canToggleSidebar: Bool {
        !clearing && !loading && failure == nil && blockedLoginHost == nil && url.map(Site.destination) == .web
    }

    func toggleSidebar() {
        runSidebarControl(WebAppearance.toggle)
    }

    func searchSidebar() {
        focus()
        runSidebarControl(WebAppearance.search)
    }

    private func runSidebarControl(_ script: String) {
        guard canToggleSidebar, let view else { return }
        view.callAsyncJavaScript(script, arguments: [:], in: nil, in: .defaultClient, completionHandler: nil)
    }

    var usesGlassStyle: Bool {
        didSet {
            defaults.set(usesGlassStyle, forKey: "styleSidebar")
            guard let view else { return }
            configurePageScripts(view.configuration.userContentController)
            updateWebStyle(in: view)
        }
    }

    @ObservationIgnored private let dataStore: WKWebsiteDataStore
    @ObservationIgnored private var observations: [NSKeyValueObservation] = []
    @ObservationIgnored private var settle: Task<Void, Never>?
    @ObservationIgnored private var popup: NSWindow?
    @ObservationIgnored private var popupClose: NSObjectProtocol?
    @ObservationIgnored private var signingIn: Set<ObjectIdentifier> = []
    @ObservationIgnored private var committed = false
    @ObservationIgnored private var lastCommitted: URL?
    @ObservationIgnored private var pageInterval: OSSignpostIntervalState?
    private static let trace = OSSignposter(subsystem: "local.matsuri.Aster", category: "Navigation")

    init(dataStore: WKWebsiteDataStore = .default(), defaults: UserDefaults = .standard) {
        self.dataStore = dataStore
        self.defaults = defaults
        self.library = Library(defaults: defaults)
        self.languageSelection = defaults.string(forKey: "appLanguage").flatMap(AppLanguage.init(rawValue:)) ?? .automatic
        self.automaticLanguage = Self.detectLanguage(defaults)
        self.usesGlassStyle = (defaults.object(forKey: "styleSidebar") as? Bool) ??
            (defaults.object(forKey: "useNativeNavigation") as? Bool) ?? true
        super.init()
    }

    private static func detectLanguage(_ defaults: UserDefaults) -> AppLanguage {
        AppLanguage.detect(from: defaults.stringArray(forKey: "AppleLanguages") ?? Locale.preferredLanguages)
    }

    func refreshAutomaticLanguage() {
        if languageSelection == .automatic {
            let detected = Self.detectLanguage(defaults)
            if detected != automaticLanguage { automaticLanguage = detected }
        }
        popup?.title = language.text(.continueSignIn)
    }

    func start(at destination: URL? = Site.home) {
        guard view == nil, !clearing else { return }
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = dataStore
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        configurePageScripts(configuration.userContentController)
        let browser = WKWebView(frame: .zero, configuration: configuration)
        browser.allowsBackForwardNavigationGestures = true
        browser.allowsMagnification = true
        browser.navigationDelegate = self
        browser.uiDelegate = self
        #if DEBUG
        browser.isInspectable = true
        #endif
        view = browser
        func observe<Value>(_ path: KeyPath<WKWebView, Value>) -> NSKeyValueObservation {
            browser.observe(path, options: [.new]) { [weak self] _, _ in
                Task { @MainActor in self?.readState() }
            }
        }
        observations = [observe(\.url), observe(\.title), observe(\.canGoBack), observe(\.canGoForward), observe(\.isLoading)]
        if let destination { navigate(destination) }
    }

    private func configurePageScripts(_ controller: WKUserContentController) {
        controller.removeAllUserScripts()
        controller.addUserScript(WKUserScript(source: WebAppearance.install(enabled: usesGlassStyle),
            injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .defaultClient))
        controller.addUserScript(WKUserScript(source: Self.pageChrome,
            injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: .defaultClient))
    }

    private func updateWebStyle(in view: WKWebView) {
        guard let url = view.url, Site.destination(url) == .web else { return }
        view.callAsyncJavaScript(WebAppearance.setEnabled,
            arguments: ["enabled": usesGlassStyle], in: nil, in: .defaultClient, completionHandler: nil)
    }

    private static let pageChrome = #"""
    if (location.origin === 'https://grok.com') {
        const style = document.createElement('style');
        style.textContent = `
            header [data-testid="conversation-title"] { visibility: hidden !important; }
            :root[data-desktop-ui] {
                accent-color: var(--riai-system-accent, AccentColor);
                --grok-accent: var(--riai-system-accent, AccentColor) !important;
                --grok-bg-accent-secondary: color-mix(in srgb, var(--grok-accent) 14%, transparent) !important;
                --grok-bg-accent-secondary-hover: color-mix(in srgb, var(--grok-accent) 18%, transparent) !important;
                --grok-bg-accent-secondary-active: color-mix(in srgb, var(--grok-accent) 24%, transparent) !important;
                --grok-border-accent-primary: var(--grok-accent) !important;
                --grok-border-focus-primary: var(--grok-accent) !important;
                --grok-text-accent-primary: color-mix(in srgb, var(--grok-accent) 72%, CanvasText) !important;
                --grok-bg-text-selection: color-mix(in srgb, var(--grok-accent) 25%, transparent) !important;
            }
        `;
        document.head.append(style);
    }
    """#

    func refreshWebsiteAccent() {
        guard let view, let url = view.url, Site.destination(url) == .web else { return }
        var color: NSColor?
        view.effectiveAppearance.performAsCurrentDrawingAppearance {
            color = NSColor.controlAccentColor.usingColorSpace(.sRGB)
        }
        guard let color else { return }
        let rgb = [color.redComponent, color.greenComponent, color.blueComponent]
            .map { String(Int(($0 * 255).rounded())) }.joined(separator: " ")
        view.callAsyncJavaScript(
            "if (location.origin === 'https://grok.com') document.documentElement?.style.setProperty('--riai-system-accent', color)",
            arguments: ["color": "rgb(\(rgb))"], in: nil, in: .defaultClient, completionHandler: nil)
    }

    func shutDown() {
        settle?.cancel()
        closePopup()
        signingIn.removeAll()
        blockedLoginHost = nil
        observations.removeAll()
        view?.navigationDelegate = nil
        view?.uiDelegate = nil
        view?.stopLoading()
        view = nil
        finishInterval()
        committed = false
        lastCommitted = nil
        current = nil
        url = nil
        pageTitle = "Grok"
        showsSignInTitle = false
        canGoBack = false
        canGoForward = false
        loading = false
        pageFailure = nil
    }

    func clearData() async {
        guard !clearing else { return }
        clearing = true
        shutDown()
        library.clearAll()
        await dataStore.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)
        clearing = false
        start()
    }

    func navigate(_ target: URL) {
        guard Site.destination(target) == .web, let view else { return }
        blockedLoginHost = nil
        if current?.url == target, failure == nil, !view.isLoading { focus(); return }
        pageFailure = nil
        if let item = Site.item(target), let entry = (view.backForwardList.backList.reversed() + view.backForwardList.forwardList)
            .first(where: { $0.url == item.url }) {
            view.go(to: entry)
        } else {
            view.load(URLRequest(url: target))
        }
    }

    func retry() {
        if blockedLoginHost != nil { restartSignIn(); return }
        pageFailure = nil
        if let view, view.url != nil, view.reload() != nil { return }
        navigate(lastCommitted ?? Site.home)
    }

    func restartSignIn() {
        // Start a fresh flow instead of replaying a single-use authorization response.
        closePopup()
        blockedLoginHost = nil
        pageFailure = nil
        view?.load(URLRequest(url: Site.signIn))
    }

    func focus() {
        if let view { view.window?.makeFirstResponder(view) }
    }

    var shareableURL: URL? {
        if let current { return current.url }
        if url == Site.imagine || url == Site.home { return url }
        return nil
    }

    private func readState() {
        guard let view else { return }
        canGoBack = view.canGoBack
        canGoForward = view.canGoForward
        loading = view.isLoading
        if url != view.url { current = nil }
        url = view.url
        guard let url, Site.destination(url) == .web else {
            showsSignInTitle = true
            if let url, Site.destination(url) == .account { library.clearRecent() }
            return
        }
        guard committed, !loading, failure == nil else { return }
        // Give the SPA time to update title and URL together. Coalesce state changes.
        settle?.cancel()
        settle = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(65))
            guard !Task.isCancelled, let self, let view = self.view, !view.isLoading,
                  view.url == url, self.committed, self.failure == nil else { return }
            let name = Site.title(view.title)
            self.showsSignInTitle = false
            self.pageTitle = name.isEmpty ? "Grok" : name
            self.current = SidebarLink(url, name)
            if let current = self.current { self.library.visit(current) }
            self.lastCommitted = url
        }
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        guard webView === view else { return }
        blockedLoginHost = nil
        finishInterval()
        pageInterval = Self.trace.beginInterval("Page navigation")
        committed = false
        pageFailure = nil
        settle?.cancel()
    }

    private func finishInterval() {
        if let pageInterval {
            Self.trace.endInterval("Page navigation", pageInterval)
            self.pageInterval = nil
        }
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        guard webView === view else { return }
        committed = true
        readState()
        updateWebStyle(in: webView)
        refreshWebsiteAccent()
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if let url = webView.url, Site.destination(url) == .web {
            signingIn.remove(ObjectIdentifier(webView))
        }
        guard webView === view else { return }
        finishInterval()
        committed = true
        readState()
        refreshWebsiteAccent()
    }

    private func failed(_ webView: WKWebView, _ error: Error) {
        guard webView === view else { return }
        finishInterval()
        let nsError = error as NSError
        if (nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled) ||
            (nsError.domain == "WebKitErrorDomain" && nsError.code == 102) {
            if !webView.isLoading, lastCommitted != nil, webView.url == lastCommitted {
                committed = true
                readState()
            }
            return
        }
        pageFailure = .navigation(error.localizedDescription)
        loading = false
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        failed(webView, error)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        failed(webView, error)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        guard webView === view else { closePopup(); return }
        finishInterval()
        pageFailure = .processExited
        loading = false
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let target = action.request.url else { return .cancel }
        let source = action.sourceFrame.securityOrigin
        let fromSite = source.protocol == "https" && source.host == "grok.com" && [0,443].contains(source.port)
        if action.shouldPerformDownload && fromSite && ["https", "blob", "data"].contains(target.scheme) {
            return .download
        }
        if action.targetFrame?.isMainFrame == false {
            return ["https", "about", "blob", "data"].contains(target.scheme) ? .allow : .cancel
        }
        if target.absoluteString == "about:blank" { return .allow }
        if target.scheme == "blob" && fromSite { return .allow }
        switch Site.destination(target) {
        case .web: return .allow
        case .account:
            if action.targetFrame?.isMainFrame == true { signingIn.insert(ObjectIdentifier(webView)) }
            return .allow
        case .external:
            let login = signingIn.contains(ObjectIdentifier(webView)) || webView.url.map(Site.destination) == .account
            if login && action.navigationType != .linkActivated {
                // Do not forward an OAuth redirect or expose its query string in the UI.
                blockedLoginHost = target.host()
                if popup?.contentView === webView { closePopup() }
            } else if action.navigationType == .linkActivated && action.sourceFrame.isMainFrame {
                NSWorkspace.shared.open(target)
            }
            return .cancel
        case .block: return .cancel
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        let attachment = (response.response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Disposition")?
            .lowercased().hasPrefix("attachment") == true
        if response.isForMainFrame && (attachment || !response.canShowMIMEType) { return .download }
        return .allow
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        download.delegate = files
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        download.delegate = files
    }
}

extension BrowserSession: WKUIDelegate {
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        guard navigationAction.targetFrame == nil, let target = navigationAction.request.url,
              webView === view else { return nil }
        if Site.destination(target) == .web && navigationAction.navigationType == .linkActivated {
            navigate(target)
            return nil
        }
        guard Site.destination(target) == .account || Site.destination(target) == .web ||
                target.absoluteString == "about:blank" else { return nil }
        closePopup()
        let child = WKWebView(frame: .zero, configuration: configuration)
        child.uiDelegate = self
        child.navigationDelegate = self
        let dialog = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 540, height: 700),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        dialog.isReleasedWhenClosed = false
        dialog.title = language.text(.continueSignIn)
        dialog.contentView = child
        dialog.center()
        popup = dialog
        popupClose = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification,
                                                             object: dialog, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.releasePopup() }
        }
        dialog.makeKeyAndOrderFront(nil)
        return child
    }

    private func releasePopup() {
        if let child = popup?.contentView { signingIn.remove(ObjectIdentifier(child)) }
        if let popupClose { NotificationCenter.default.removeObserver(popupClose) }
        popupClose = nil
        popup = nil
    }

    private func closePopup() {
        popup?.close()
        releasePopup()
    }

    func webViewDidClose(_ webView: WKWebView) {
        if popup?.contentView === webView { closePopup() }
    }

    func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters,
                 initiatedByFrame frame: WKFrameInfo) async -> [URL]? {
        guard let window = webView.window else { return nil }
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = parameters.allowsMultipleSelection
        panel.canChooseDirectories = parameters.allowsDirectories
        return await panel.beginSheetModal(for: window) == .OK ? panel.urls : nil
    }

    func webView(_ webView: WKWebView, decideMediaCapturePermissionsFor origin: WKSecurityOrigin,
                 initiatedBy frame: WKFrameInfo, type: WKMediaCaptureType) async -> WKPermissionDecision {
        guard webView === view, frame.isMainFrame, origin.protocol == "https",
              origin.host == "grok.com", [0, 443].contains(origin.port) else { return .deny }
        return .prompt
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo) async -> Bool {
        guard let window = webView.window, frame.isMainFrame else { return false }
        let alert = NSAlert()
        alert.messageText = frame.securityOrigin.host
        alert.informativeText = message
        alert.addButton(withTitle: language.text(.ok))
        alert.addButton(withTitle: language.text(.cancel))
        return await alert.beginSheetModal(for: window) == .alertFirstButtonReturn
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo) async {
        guard let window = webView.window, frame.isMainFrame else { return }
        let alert = NSAlert()
        alert.messageText = frame.securityOrigin.host
        alert.informativeText = message
        alert.addButton(withTitle: language.text(.ok))
        await alert.beginSheetModal(for: window)
    }

    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String,
                 defaultText: String?, initiatedByFrame frame: WKFrameInfo) async -> String? {
        guard let window = webView.window, frame.isMainFrame else { return nil }
        let alert = NSAlert()
        alert.messageText = frame.securityOrigin.host
        alert.informativeText = prompt
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 310, height: 24))
        field.stringValue = defaultText ?? ""
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        alert.addButton(withTitle: language.text(.ok))
        alert.addButton(withTitle: language.text(.cancel))
        return await alert.beginSheetModal(for: window) == .alertFirstButtonReturn ? field.stringValue : nil
    }
}
