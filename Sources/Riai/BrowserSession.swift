import AppKit
import Observation
import WebKit
import os

@MainActor @Observable
final class BrowserSession: NSObject, WKNavigationDelegate {
    let service: AIService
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
    private(set) var url: URL? {
        didSet {
            if url != oldValue { pageDestination = url.map(service.destination) }
        }
    }
    // Shared by the toolbar and page presentation. Navigation and permission
    // decisions still check their actual request or frame URL independently.
    private var pageDestination: Site.Destination?
    private var pageTitle: String
    private var showsSignInTitle = false
    var title: String { showsSignInTitle ? language.text(.signIn) : pageTitle }
    private(set) var canGoBack = false
    private(set) var canGoForward = false
    private(set) var loading = false
    private(set) var clearing = false
    private enum PageFailure {
        case navigation(String)
        case signIn
        case processExited
    }
    private var pageFailure: PageFailure?
    var failure: String? {
        switch pageFailure {
        case .navigation(let detail): return detail
        case .signIn: return language.text(.signInFailed)
        case .processExited: return language.text(.pageProcessExited)
        case nil: return nil
        }
    }
    private(set) var blockedLoginHost: String?
    var canToggleSidebar: Bool { canUsePage }
    var canSearchSidebar: Bool { service == .grok && canUsePage }
    private var canUsePage: Bool {
        committed && !clearing && failure == nil && blockedLoginHost == nil && pageDestination == .web
    }

    func newChat() {
        guard canUsePage, let view, let source = view.url, source == url else {
            navigate(service.home)
            return
        }
        // Prefer the site's own SPA action. A missing control is safe to fall back
        // from, but a navigation that interrupted the callback may have succeeded.
        view.callAsyncJavaScript(WebAppearance.newChat(for: service), arguments: [:], in: nil, in: .defaultClient) {
            [weak self, weak view] result in
            guard case .success(let clicked) = result, clicked as? Bool == false,
                  let self, let view, self.view === view, self.canUsePage,
                  view.url == source else { return }
            self.navigate(self.service.home)
        }
    }

    func toggleSidebar() {
        runSidebarControl("return globalThis.riaiToggleSidebar?.()")
    }

    func searchSidebar() {
        guard canSearchSidebar else { return }
        focus()
        runSidebarControl(WebAppearance.search)
    }

    private func runSidebarControl(_ script: String) {
        guard canToggleSidebar, let view else { return }
        view.callAsyncJavaScript(script, arguments: [:], in: nil, in: .defaultClient, completionHandler: nil)
    }

    var pageZoom: CGFloat {
        get {
            let value = defaults.double(forKey: "pageZoom.\(service.rawValue)")
            return (0.6...2).contains(value) ? value : 1
        }
        set {
            let value = min(2, max(0.6, newValue))
            defaults.set(value, forKey: "pageZoom.\(service.rawValue)")
            view?.pageZoom = value
        }
    }

    var usesGlassStyle: Bool {
        didSet {
            guard usesGlassStyle != oldValue else { return }
            defaults.set(usesGlassStyle, forKey: "styleSidebar")
            guard let view else { return }
            configurePageScripts(view.configuration.userContentController)
            refreshWebsiteAccent(force: true)
        }
    }

    @ObservationIgnored private var profile: WKWebsiteDataStore?
    private var dataStore: WKWebsiteDataStore {
        if let profile { return profile }
        let store = service.websiteDataStore()
        profile = store
        return store
    }
    @ObservationIgnored private var observations: [NSKeyValueObservation] = []
    @ObservationIgnored private var updateQueued = false
    @ObservationIgnored private var pendingTitle: Task<Void, Never>?
    @ObservationIgnored private var suspensionLimit: Task<Void, Never>?
    @ObservationIgnored private var pendingSuspension: Task<Void, Never>?
    @ObservationIgnored private var lastPageTitle: String?
    @ObservationIgnored private var appliedAccent = "#007aff"
    @ObservationIgnored private var reduceTransparency = false
    @ObservationIgnored var openExternalURL: (URL) -> Void = { NSWorkspace.shared.open($0) }
    @ObservationIgnored private var popup: NSWindow?
    @ObservationIgnored private var popupClose: NSObjectProtocol?
    private enum LoginStage { case provider, google }
    @ObservationIgnored private var signingIn: [ObjectIdentifier: LoginStage] = [:]
    @ObservationIgnored private var navigation: WKNavigation?
    @ObservationIgnored private var requestedURL: URL?
    @ObservationIgnored private var retryURL: URL?
    @ObservationIgnored private var pendingRetry: Task<Void, Never>?
    private var committed = false
    @ObservationIgnored private var lastCommitted: URL?
    @ObservationIgnored private var pageInterval: OSSignpostIntervalState?
    private static let trace = OSSignposter(subsystem: "local.matsuri.Riai", category: "Navigation")

    init(service: AIService = .grok, dataStore: WKWebsiteDataStore? = nil, defaults: UserDefaults = .standard,
         library: Library? = nil) {
        self.service = service
        self.pageTitle = service.rawValue
        self.profile = dataStore
        self.defaults = defaults
        self.library = library ?? Library(defaults: defaults)
        self.languageSelection = defaults.string(forKey: "appLanguage").flatMap(AppLanguage.init(rawValue:)) ?? .automatic
        self.automaticLanguage = Self.detectLanguage(defaults)
        self.usesGlassStyle = (defaults.object(forKey: "styleSidebar") as? Bool) ?? true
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
        popup?.title = service.rawValue + " · " + language.text(.continueSignIn)
    }

    func start() { start(at: service.home) }

    func start(at destination: URL?) {
        guard view == nil, !clearing else { return }
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = dataStore
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        // Set this before WebKit creates the page's process. Changing the
        // preference on a running, already hidden page can leave it throttled.
        configuration.preferences.inactiveSchedulingPolicy = .suspend
        appliedAccent = websiteAccent(in: NSApplication.shared.effectiveAppearance)
        reduceTransparency = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        configurePageScripts(configuration.userContentController)
        let browser = WKWebView(frame: .zero, configuration: configuration)
        browser.allowsBackForwardNavigationGestures = true
        browser.allowsMagnification = true
        browser.pageZoom = pageZoom
        browser.navigationDelegate = self
        browser.uiDelegate = self
        #if DEBUG
        browser.isInspectable = true
        #endif
        view = browser
        func observe<Value>(_ path: KeyPath<WKWebView, Value>) -> NSKeyValueObservation {
            browser.observe(path, options: []) { [weak self] _, _ in
                // WebKit delivers its view notifications on the main thread.
                MainActor.assumeIsolated { self?.scheduleRead() }
            }
        }
        observations = [observe(\.url), observe(\.title), observe(\.canGoBack), observe(\.canGoForward), observe(\.isLoading)]
        if let destination { navigate(destination) }
    }

    private func scheduleRead() {
        guard !updateQueued else { return }
        updateQueued = true
        DispatchQueue.main.async { [weak self] in
            guard let self, self.updateQueued else { return }
            self.readState()
        }
    }

    private var appearanceScript: String {
        WebAppearance.install(for: service, enabled: usesGlassStyle, accent: appliedAccent,
                              reduceTransparency: reduceTransparency)
    }

    private func configurePageScripts(_ controller: WKUserContentController) {
        controller.removeAllUserScripts()
        let script = appearanceScript
        controller.addUserScript(WKUserScript(source: script, injectionTime: .atDocumentStart,
            forMainFrameOnly: true, in: .defaultClient))
    }

    private func websiteAccent(in appearance: NSAppearance) -> String {
        var color: NSColor?
        appearance.performAsCurrentDrawingAppearance {
            color = NSColor.controlAccentColor.usingColorSpace(.sRGB)
        }
        guard let color else { return "#007aff" }
        let rgb = [color.redComponent, color.greenComponent, color.blueComponent]
            .map { String(Int(($0 * 255).rounded())) }.joined(separator: ",")
        return "rgb(\(rgb))"
    }

    func refreshWebsiteAccent(force: Bool = false) {
        guard let view else { return }
        let accent = websiteAccent(in: view.effectiveAppearance)
        let reduced = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        if appliedAccent != accent || reduced != reduceTransparency {
            appliedAccent = accent
            reduceTransparency = reduced
            configurePageScripts(view.configuration.userContentController)
        } else if !force {
            return
        }
        guard committed, let url = view.url, service.destination(url) == .web else { return }
        view.callAsyncJavaScript(WebAppearance.update(for: service),
            arguments: ["enabled": usesGlassStyle, "color": accent, "reduceTransparency": reduced],
            in: nil, in: .defaultClient, completionHandler: nil)
    }

    // Look only for stop-generation controls, never message text or input values.
    // No polling during the ordinary grace period or while the pane is visible.
    private static let generating = """
        const stop = document.querySelectorAll(
            'button[data-testid="stop-button"],button[data-testid="stop-generating"],' +
            'button[data-test-id="stop-button"],button.stop-icon,' +
            'button[aria-label="Stop generating" i],button[aria-label="Stop response" i],' +
            'button[aria-label="Stop streaming" i],button[aria-label="Stop generating response" i],' +
            'button[aria-label="停止生成"],button[aria-label="停止回答"],button[aria-label="停止回應"],' +
            ':is(form,[data-testid="composer"],[class*="composer" i],input-area-v2) ' +
            'button:is([aria-label="Stop" i],[aria-label="停止"],[aria-label="停止生成回覆"])'
        );
        return [...stop].some(b => !b.disabled &&
            !b.closest('article,.markdown,[hidden],[inert],[aria-hidden=true],[aria-disabled=true]') &&
            b.getClientRects().length > 0);
        """

    func scheduleSuspension(after delay: Duration, extensionLimit: Duration = .seconds(1200),
                            checkInterval: Duration = .seconds(15)) {
        guard let view, pendingSuspension == nil else { return }
        let deadline = ContinuousClock.now + delay
        pendingSuspension = Task { [weak self, weak view] in
            do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
            guard !Task.isCancelled else { return }
            let limit = deadline + extensionLimit
            // A hung content process must not extend the native deadline.
            self?.suspensionLimit = Task { [weak self, weak view] in
                do { try await Task.sleep(until: limit, clock: .continuous) } catch { return }
                guard !Task.isCancelled, let view else { return }
                self?.suspendHiddenPage(view)
            }
            while !Task.isCancelled, ContinuousClock.now < limit, let view, self?.view === view,
                  self?.canUsePage == true, view.window == nil || view.isHiddenOrHasHiddenAncestor {
                let busy = try? await view.callAsyncJavaScript(Self.generating, arguments: [:],
                                                               in: nil, contentWorld: .defaultClient)
                guard busy as? Bool == true else { break }
                let next = min(limit, ContinuousClock.now + checkInterval)
                do { try await Task.sleep(until: next, clock: .continuous) } catch { return }
            }
            guard !Task.isCancelled, let view else { return }
            self?.suspendHiddenPage(view)
        }
        keepActiveDuringGracePeriod(view)
    }

    // A split pane can leave the window immediately. One outstanding WebKit
    // operation keeps the page running until the native deadline, without
    // polling the DOM. A new document inherits only the remaining time.
    private func keepActiveDuringGracePeriod(_ page: WKWebView) {
        guard pendingSuspension != nil, canUsePage else { return }
        page.callAsyncJavaScript("""
            globalThis.riaiEndGracePeriod?.();
            await new Promise(resolve => {
                const finish = () => {
                    removeEventListener('pagehide', finish);
                    delete globalThis.riaiEndGracePeriod;
                    resolve();
                };
                globalThis.riaiEndGracePeriod = finish;
                addEventListener('pagehide', finish, {once:true});
            });
            """, arguments: [:], in: nil, in: .defaultClient, completionHandler: { _ in })
    }

    private func suspendHiddenPage(_ page: WKWebView) {
        guard view === page else { return }
        cancelSuspension()
        guard page.window == nil || page.isHiddenOrHasHiddenAncestor else { return }
        page.isHidden = true
        page.removeFromSuperview()
    }

    func cancelSuspension() {
        guard let pendingSuspension else { return }
        pendingSuspension.cancel()
        suspensionLimit?.cancel()
        suspensionLimit = nil
        endGracePeriod()
    }

    private func endGracePeriod() {
        self.pendingSuspension = nil
        // A same-document route change or clearing the profile can make
        // canUsePage false while the original isolated script still exists.
        if let view, view.url?.host() == service.host {
            view.callAsyncJavaScript("globalThis.riaiEndGracePeriod?.()", arguments: [:],
                                     in: nil, in: .defaultClient, completionHandler: nil)
        }
    }

    func shutDown() {
        cancelSuspension()
        updateQueued = false
        pendingTitle?.cancel()
        pendingTitle = nil
        lastPageTitle = nil
        closePopup()
        resetNavigation()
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
        pageTitle = service.rawValue
        showsSignInTitle = false
        canGoBack = false
        canGoForward = false
        loading = false
        pageFailure = nil
    }

    func beginClearing() {
        clearing = true
        shutDown()
    }

    func removeWebsiteData() async {
        await dataStore.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)
        clearing = false
    }

    func navigate(_ target: URL) {
        guard service.destination(target) == .web, let view else { return }
        if requestedURL == target, navigation != nil, view.isLoading { return }
        let discarded = discardedPageURL != nil
        resetNavigation()
        blockedLoginHost = nil
        if current?.url == target, failure == nil, !view.isLoading { focus(); return }
        pageFailure = nil
        if !discarded, let item = Site.item(target), let entry = (view.backForwardList.backList.reversed() + view.backForwardList.forwardList)
            .first(where: { $0.url == item.url }) {
            navigation = view.go(to: entry)
            requestedURL = target
        } else {
            loadPage(target, in: view)
        }
    }

    private func resetNavigation() {
        pendingRetry?.cancel()
        pendingRetry = nil
        navigation = nil
        requestedURL = nil
        retryURL = nil
    }

    // Only app-created GETs are eligible. Never retry history, forms or arbitrary links.
    func canRetryPage(_ target: URL) -> Bool {
        target == service.home || (service == .grok && target == Site.imagine) ||
            (AIService.matching(target) == service && Site.item(target)?.url == target)
    }

    private func loadPage(_ target: URL, in view: WKWebView, retrying: Bool = false) {
        resetNavigation()
        navigation = view.load(URLRequest(url: target))
        requestedURL = target
        if !retrying, canRetryPage(target), signingIn[ObjectIdentifier(view)] == nil {
            retryURL = target
        }
    }

    // WKWebView can outlive its web process. Only reconstruct known GET routes
    // when a discarded pane becomes visible. Never replay an OAuth callback.
    var discardedPageURL: URL? {
        guard case .processExited = pageFailure, let lastCommitted, blockedLoginHost == nil,
              let view, signingIn[ObjectIdentifier(view)] == nil, !view.isLoading,
              view.url == nil || view.url == lastCommitted else { return nil }
        if lastCommitted == service.home || (service == .grok && lastCommitted == Site.imagine) {
            return lastCommitted
        }
        return Site.item(lastCommitted)?.url
    }

    func resumeDiscardedPage() {
        guard let target = discardedPageURL, let view else { return }
        loadPage(target, in: view)
    }

    func retry() {
        resetNavigation()
        if case .signIn = pageFailure { restartSignIn(); return }
        if blockedLoginHost != nil { restartSignIn(); return }
        pageFailure = nil
        if let view, view.url != nil, view.reload() != nil { return }
        navigate(lastCommitted ?? service.home)
    }

    func restartSignIn() {
        resetNavigation()
        // Start a fresh flow instead of replaying a single-use authorization response.
        closePopup()
        blockedLoginHost = nil
        pageFailure = nil
        view?.load(URLRequest(url: service.signIn))
    }

    func focus() {
        guard let view, !view.isHiddenOrHasHiddenAncestor, let window = view.window,
              window.attachedSheet == nil else { return }
        if let responder = window.firstResponder as? NSView, responder.isDescendant(of: view) { return }
        window.makeFirstResponder(view)
    }

    var shareableURL: URL? {
        if let current { return current.url }
        if (service == .grok && url == Site.imagine) || url == service.home { return url }
        return nil
    }

    private func readState(waitForTitle: Bool = true) {
        updateQueued = false
        guard let view else { return }
        pendingTitle?.cancel()
        pendingTitle = nil
        canGoBack = view.canGoBack
        canGoForward = view.canGoForward
        loading = view.isLoading
        let previous = url
        let previousDestination = pageDestination
        url = view.url
        // A single-page login can change routes without rerunning document-start scripts.
        if committed, let previous, let url, previous.path != url.path,
           previous.host() == service.host, url.host() == service.host,
           previousDestination != pageDestination {
            let script = pageDestination == .web
                ? appearanceScript
                : WebAppearance.remove(for: service)
            view.callAsyncJavaScript(script, arguments: [:], in: nil, in: .defaultClient, completionHandler: nil)
        }
        guard let url, pageDestination == .web else {
            current = nil
            showsSignInTitle = url != nil
            if pageDestination == .account { library.clearRecent(for: service) }
            return
        }
        guard committed, failure == nil else {
            if url != lastCommitted { current = nil }
            return
        }
        let title = view.title
        guard url != lastCommitted || title != lastPageTitle || showsSignInTitle ||
            (current == nil && Site.item(url) != nil) else { return }
        // A same-document pushState can precede document.title. Only wait for
        // this ambiguous case, including two conversations with the same name.
        if waitForTitle, let previous = lastCommitted, previous.path != url.path,
           title != nil, title == lastPageTitle {
            current = nil
            pendingTitle = Task { [weak self] in
                do { try await Task.sleep(for: .milliseconds(65)) } catch { return }
                guard let self, self.view?.url == url else { return }
                self.readState(waitForTitle: false)
            }
            return
        }
        let name = Site.title(title, for: service)
        showsSignInTitle = false
        pageTitle = name.isEmpty ? service.rawValue : name
        current = SidebarLink(url, name)
        if let current { library.visit(current) }
        lastCommitted = url
        lastPageTitle = title
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        guard webView === view else { return }
        if navigation !== self.navigation { resetNavigation() }
        self.navigation = navigation
        blockedLoginHost = nil
        finishInterval()
        pageInterval = Self.trace.beginInterval("Page navigation")
        pendingTitle?.cancel()
        committed = false
        pageFailure = nil
    }

    private func finishInterval() {
        if let pageInterval {
            Self.trace.endInterval("Page navigation", pageInterval)
            self.pageInterval = nil
        }
    }

    func webView(_ webView: WKWebView, didReceiveServerRedirectForProvisionalNavigation navigation: WKNavigation!) {
        if webView === view, navigation === self.navigation { retryURL = nil }
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        if webView === view {
            guard navigation === self.navigation else { return }
            retryURL = nil
        }
        if let url = webView.url, service.destination(url) == .web {
            signingIn[ObjectIdentifier(webView)] = nil
        }
        guard webView === view else { return }
        committed = true
        readState()
        keepActiveDuringGracePeriod(webView)
        refreshWebsiteAccent(force: true)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard webView === view, navigation === self.navigation else { return }
        resetNavigation()
        finishInterval()
        committed = true
        readState()
        refreshWebsiteAccent()
    }

    private func failed(_ webView: WKWebView, _ navigation: WKNavigation?, _ error: Error, provisional: Bool) {
        let nsError = error as NSError
        let cancelled = (nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled) ||
            (nsError.domain == "WebKitErrorDomain" && nsError.code == 102)
        guard webView === view else {
            if webView === popup?.contentView, !cancelled {
                pageFailure = .signIn
                closePopup()
            }
            return
        }
        guard navigation === self.navigation else { return }
        let target = retryURL
        resetNavigation()
        finishInterval()
        if provisional, navigation != nil, let target, nsError.domain == NSURLErrorDomain,
           [NSURLErrorTimedOut, NSURLErrorNetworkConnectionLost].contains(nsError.code),
           signingIn[ObjectIdentifier(webView)] == nil, blockedLoginHost == nil {
            let source = webView.url
            pendingRetry = Task { [weak self, weak webView] in
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                guard let self, let webView, self.view === webView, !self.clearing,
                      self.navigation == nil, webView.url == source, !webView.isLoading,
                      self.signingIn[ObjectIdentifier(webView)] == nil, self.blockedLoginHost == nil else { return }
                self.loadPage(target, in: webView, retrying: true)
            }
            return
        }
        if cancelled {
            if !webView.isLoading, lastCommitted != nil, webView.url == lastCommitted {
                committed = true
                readState()
            }
            return
        }
        // A failed login must restart at the provider, never replay an OAuth response.
        pageFailure = signingIn[ObjectIdentifier(webView)] != nil ? .signIn : .navigation(error.localizedDescription)
        loading = false
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        failed(webView, navigation, error, provisional: false)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        failed(webView, navigation, error, provisional: true)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        guard webView === view else {
            if webView === popup?.contentView {
                pageFailure = .signIn
                closePopup()
            }
            return
        }
        finishInterval()
        resetNavigation()
        pageFailure = .processExited
        loading = false
    }

    // WebKit can send new-window links directly to the UI delegate. A
    // window.open from a user gesture is reported as .other, unlike an anchor.
    private func handleExternalLink(_ target: URL, in webView: WKWebView, action: WKNavigationAction) {
        if signingIn[ObjectIdentifier(webView)] != nil || webView.url.map(service.destination) == .account
            || popup?.contentView === webView {
            // Never pass an OAuth redirect or its query string to another app.
            blockedLoginHost = target.host()
            if popup?.contentView === webView { closePopup() }
            return
        }
        guard webView === view, !webView.isHiddenOrHasHiddenAncestor,
              webView.url.map(service.destination) == .web,
              action.request.httpMethod == "GET", !action.shouldPerformDownload else { return }
        let newWindow = action.targetFrame == nil && action.navigationType == .other
            && action.sourceFrame.isMainFrame && !webView.configuration.preferences.javaScriptCanOpenWindowsAutomatically
        if action.navigationType == .linkActivated || newWindow {
            openExternalURL(target)
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let target = action.request.url else { return .cancel }
        let source = action.sourceFrame.securityOrigin
        let fromSite = source.protocol == "https" && source.host == service.host && [0,443].contains(source.port)
        if action.shouldPerformDownload && fromSite && ["https", "blob", "data"].contains(target.scheme) {
            return .download
        }
        if action.targetFrame?.isMainFrame == false {
            return ["https", "about", "blob", "data"].contains(target.scheme) ? .allow : .cancel
        }
        if target.absoluteString == "about:blank" { return .allow }
        if target.scheme == "blob" && fromSite { return .allow }
        let id = ObjectIdentifier(webView)
        switch service.destination(target) {
        case .web: return .allow
        case .account:
            let host = target.host()?.lowercased() ?? ""
            let regional = AIService.isRegionalGoogleAccount(host)
            // An HTTP redirect can arrive before the first Google document commits.
            // Bind the chain to this view, never to a different pane or iframe.
            if regional {
                let fromGoogle = source.protocol == "https" && ["accounts.google.com", "consent.google.com"].contains(source.host)
                    && [0, 443].contains(source.port)
                guard action.sourceFrame.isMainFrame, signingIn[id] == .google || fromGoogle else {
                    return .cancel
                }
            }
            if action.targetFrame?.isMainFrame == true {
                signingIn[id] = regional || host == "accounts.google.com" || host == "consent.google.com" ? .google : .provider
            }
            return .allow
        case .external:
            handleExternalLink(target, in: webView, action: action)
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
    // A cached tab still has a window. It must not present sheets or ask for
    // permissions over the site the user is interacting with.
    private func presentationWindow(for webView: WKWebView) -> NSWindow? {
        webView.isHiddenOrHasHiddenAncestor ? nil : webView.window
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        guard navigationAction.targetFrame == nil, let target = navigationAction.request.url,
              webView === view, !webView.isHiddenOrHasHiddenAncestor else { return nil }
        if service.destination(target) == .external {
            handleExternalLink(target, in: webView, action: navigationAction)
            return nil
        }
        if service.destination(target) == .web && navigationAction.navigationType == .linkActivated {
            navigate(target)
            return nil
        }
        guard service.destination(target) == .account || service.destination(target) == .web ||
                target.absoluteString == "about:blank" else { return nil }
        closePopup()
        let child = WKWebView(frame: .zero, configuration: configuration)
        if signingIn[ObjectIdentifier(webView)] == .google && navigationAction.sourceFrame.isMainFrame {
            signingIn[ObjectIdentifier(child)] = .google
        }
        child.uiDelegate = self
        child.navigationDelegate = self
        let dialog = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 540, height: 700),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        dialog.isReleasedWhenClosed = false
        dialog.title = service.rawValue + " · " + language.text(.continueSignIn)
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
        if let child = popup?.contentView { signingIn[ObjectIdentifier(child)] = nil }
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
        guard let window = presentationWindow(for: webView) else { return nil }
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = parameters.allowsMultipleSelection
        panel.canChooseDirectories = parameters.allowsDirectories
        return await panel.beginSheetModal(for: window) == .OK ? panel.urls : nil
    }

    func webView(_ webView: WKWebView, decideMediaCapturePermissionsFor origin: WKSecurityOrigin,
                 initiatedBy frame: WKFrameInfo, type: WKMediaCaptureType) async -> WKPermissionDecision {
        guard webView === view, frame.isMainFrame, origin.protocol == "https",
              origin.host == service.host, [0, 443].contains(origin.port),
              webView.url.map(service.destination) == .web, presentationWindow(for: webView) != nil else { return .deny }
        return .prompt
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo) async -> Bool {
        guard let window = presentationWindow(for: webView), frame.isMainFrame else { return false }
        let alert = NSAlert()
        alert.messageText = frame.securityOrigin.host
        alert.informativeText = message
        alert.addButton(withTitle: language.text(.ok))
        alert.addButton(withTitle: language.text(.cancel))
        return await alert.beginSheetModal(for: window) == .alertFirstButtonReturn
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo) async {
        guard let window = presentationWindow(for: webView), frame.isMainFrame else { return }
        let alert = NSAlert()
        alert.messageText = frame.securityOrigin.host
        alert.informativeText = message
        alert.addButton(withTitle: language.text(.ok))
        await alert.beginSheetModal(for: window)
    }

    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String,
                 defaultText: String?, initiatedByFrame frame: WKFrameInfo) async -> String? {
        guard let window = presentationWindow(for: webView), frame.isMainFrame else { return nil }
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
