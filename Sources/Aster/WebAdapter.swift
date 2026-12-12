import WebKit

/// An optional, disposable view of the navigation links already rendered by the site.
/// This object never owns the browser, the account session or any persistent state.
@MainActor
final class WebAdapter: NSObject, WKScriptMessageHandler {
    static let world = WKContentWorld.world(name: "Aster.Navigation")
    private weak var browser: WKWebView?
    private var ticket: String?
    var isRunning: Bool { ticket != nil }
    private var expiration: Task<Void, Never>?
    private var receive: (([SidebarLink]) -> Void)?

    func start(in view: WKWebView, receive: @escaping ([SidebarLink]) -> Void) {
        stop()
        guard let url = view.url, Site.canEnhance(url) else { return }
        let key = UUID().uuidString
        ticket = key
        browser = view
        self.receive = receive
        let controller = view.configuration.userContentController
        controller.add(self, contentWorld: Self.world, name: "navigationRows")
        expiration = Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled, self?.ticket == key else { return }
            self?.stop()
        }
        view.callAsyncJavaScript(Self.install, arguments: ["ticket": key], in: nil, in: Self.world) { [weak self] result in
            if case .failure = result, self?.ticket == key { self?.stop() }
        }
    }

    func stop() {
        guard let key = ticket else { return }
        ticket = nil
        expiration?.cancel()
        expiration = nil
        if let view = browser {
            let controller = view.configuration.userContentController
            controller.removeScriptMessageHandler(forName: "navigationRows", contentWorld: Self.world)
            view.callAsyncJavaScript("globalThis.asterNavigation?.dispose(key)", arguments: ["key": key],
                                     in: nil, in: Self.world, completionHandler: nil)
        }
        browser = nil
        receive?([])
        receive = nil
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        let origin = message.frameInfo.securityOrigin
        guard let browser, message.webView === browser, message.frameInfo.isMainFrame,
              origin.protocol == "https", origin.host == "grok.com", [0, 443].contains(origin.port),
              let url = browser.url, Site.canEnhance(url),
              let body = message.body as? [String: Any],
              let key = body["ticket"] as? String, key == ticket else { return }
        guard let links = Self.decode(body["rows"]) else { stop(); return }
        expiration?.cancel()
        expiration = nil
        receive?(links)
    }

    static func decode(_ payload: Any?) -> [SidebarLink]? {
        guard let rows = payload as? [[String: String]], (1...200).contains(rows.count) else { return nil }
        var seen = Set<URL>()
        var result = [SidebarLink]()
        for row in rows {
            guard let path = row["path"], path.utf8.count <= 180, path.hasPrefix("/"),
                  let title = row["title"], !title.isEmpty, title.count <= 160,
                  let link = SidebarLink(URL(string: "https://grok.com" + path), title) else { return nil }
            if seen.insert(link.url).inserted { result.append(link) }
        }
        return result
    }

    // No document-wide mutation observer, network interception, synthetic clicks or background fetches.
    static let install = #"""
    if (location.origin !== 'https://grok.com' || self !== top) return;
    globalThis.asterNavigation?.dispose();
    let panel, main, observer, resize, parentObserver, style, timer, previous, disposed = false;
    const send = rows => webkit.messageHandlers.navigationRows.postMessage({ticket, rows});
    function dispose(key) {
        if ((key && key !== ticket) || disposed) return;
        disposed = true;
        clearTimeout(timer);
        observer?.disconnect();
        parentObserver?.disconnect();
        resize?.disconnect();
        removeEventListener("pagehide", fail);
        style?.remove();
        panel?.removeAttribute("data-aster-navigation");
        delete globalThis.asterNavigation;
    }
    function fail() { dispose(); send([]); }
    globalThis.asterNavigation = {dispose};
    addEventListener("pagehide", fail, {once:true});
    const rows = node => {
        const items = new Map();
        for (const a of node.querySelectorAll("a[href]")) {
            if (a.origin !== location.origin || !/^\/(c|chat|project|projects)\/[a-zA-Z0-9_-]{6,128}$/.test(a.pathname)) continue;
            const title = (a.getAttribute("aria-label") || a.textContent || "").trim().slice(0,150);
            if (title) items.set(a.pathname, {path:a.pathname, title});
            if (items.size >= 200) break;
        }
        return [...items.values()];
    };
    function refresh() {
        if (disposed) return;
        if (!main.isConnected || !panel.isConnected || !style.isConnected ||
            getComputedStyle(panel).display !== "none" || innerWidth < 740) return fail();
        const data = rows(panel);
        if (!data.length) return fail();
        const signature = JSON.stringify(data);
        if (signature !== previous) { previous = signature; send(data); }
    }
    function schedule() {
        clearTimeout(timer);
        timer = setTimeout(refresh, 180);
    }
    function attach() {
        main = document.querySelector('main,[role="main"]');
        if (!main || innerWidth < 740) return false;
        const candidates = [...document.querySelectorAll('aside,nav,[role="navigation"]')].filter(el => {
            const box = el.getBoundingClientRect();
            return !el.contains(main) && !main.contains(el) && box.left >= -1 && box.left < 90 &&
                box.width > 120 && box.width < innerWidth * 0.48 && box.height > innerHeight * 0.55 && rows(el).length;
        });
        panel = candidates.find(el => candidates.every(other => el.contains(other)));
        if (!panel) return false;
        const before = main.getBoundingClientRect();
        panel.setAttribute("data-aster-navigation", ticket);
        style = document.createElement("style");
        style.textContent = '[data-aster-navigation="' + ticket + '"] { display: none !important; }';
        document.head.append(style);
        const after = main.getBoundingClientRect();
        if (after.width < before.width + 40 && after.left > before.left - 40) { fail(); return true; }
        observer = new MutationObserver(schedule);
        observer.observe(panel, {childList:true, subtree:true, characterData:true, attributes:true, attributeFilter:["href","aria-label"]});
        parentObserver = new MutationObserver(schedule);
        parentObserver.observe(panel.parentElement, {childList:true});
        resize = new ResizeObserver(schedule);
        resize.observe(main);
        resize.observe(document.documentElement);
        refresh();
        return true;
    }
    for (const delay of [0, 300, 800, 1500]) {
        if (delay) await new Promise(resolve => setTimeout(resolve, delay));
        if (disposed || attach()) break;
    }
    return null;
    """#
}
