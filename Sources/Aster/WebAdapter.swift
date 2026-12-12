import WebKit

struct NavigationRow: Identifiable, Equatable {
    enum Kind: String { case newChat, group, project, chat, tool, account }
    let id: Int
    let kind: Kind
    let title: String
    let selected: Bool
    let expanded: Bool?
    let url: URL?
    let manageable: Bool
}

@MainActor
final class WebAdapter: NSObject, WKScriptMessageHandler {
    static let world = WKContentWorld.world(name: "Aster.Navigation")
    private weak var browser: WKWebView?
    private var ticket: String?
    var isRunning: Bool { ticket != nil }
    private var receive: (([NavigationRow]) -> Void)?

    func start(in view: WKWebView, receive: @escaping ([NavigationRow]) -> Void) {
        stop()
        guard let url = view.url, Site.canEnhance(url) else { return }
        let key = UUID().uuidString
        ticket = key
        browser = view
        self.receive = receive
        let controller = view.configuration.userContentController
        controller.add(self, contentWorld: Self.world, name: "navigationRows")
        view.callAsyncJavaScript(Self.install, arguments: ["ticket": key], in: nil, in: Self.world) { [weak self] result in
            guard self?.ticket == key else { return }
            if (try? result.get() as? Bool) != true { self?.stop() }
        }
    }

    func activate(_ row: NavigationRow) {
        invoke(row, management: false)
    }

    func manage(_ row: NavigationRow, anchor: ClosedRange<Double>?) {
        invoke(row, management: true, anchor: anchor)
    }

    private func invoke(_ row: NavigationRow, management: Bool, anchor: ClosedRange<Double>? = nil) {
        guard let key = ticket, let browser, let url = browser.url, Site.canEnhance(url) else { return }
        let coordinates = anchor.map { [$0.lowerBound, $0.upperBound] } ?? []
        browser.callAsyncJavaScript("return globalThis.asterNavigation?.activate(key, id, title, management, anchor) === true",
            arguments: ["key": key, "id": row.id, "title": row.title, "management": management, "anchor": coordinates],
            in: nil, in: Self.world) { [weak self] result in
            guard !management, self?.ticket == key else { return }
            if (try? result.get() as? Bool) != true { self?.stop() }
        }
    }

    func toggleWebsiteSidebar(in view: WKWebView) {
        guard let url = view.url, Site.destination(url) == .web else { return }
        view.callAsyncJavaScript(Self.toggleSidebar, arguments: [:], in: nil, in: Self.world, completionHandler: nil)
    }

    func stop(reportEmpty: Bool = true) {
        guard let key = ticket else { return }
        ticket = nil
        if reportEmpty { receive?([]) }
        receive = nil
        if let view = browser {
            let controller = view.configuration.userContentController
            controller.removeScriptMessageHandler(forName: "navigationRows", contentWorld: Self.world)
            view.callAsyncJavaScript("globalThis.asterNavigation?.dispose(key)", arguments: ["key": key],
                                     in: nil, in: Self.world, completionHandler: nil)
        }
        browser = nil
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        let origin = message.frameInfo.securityOrigin
        guard let browser, message.webView === browser, message.frameInfo.isMainFrame,
              origin.protocol == "https", origin.host == "grok.com", [0, 443].contains(origin.port),
              let url = browser.url, Site.canEnhance(url),
              let body = message.body as? [String: Any],
              let key = body["ticket"] as? String, key == ticket else { return }
        if let rows = body["rows"] as? [Any], rows.isEmpty {
            stop()
        } else if let rows = Self.decode(body["rows"]) {
            receive?(rows)
        } else {
            stop()
        }
    }

    static func decode(_ payload: Any?) -> [NavigationRow]? {
        guard let rows = payload as? [[String: Any]], (1...200).contains(rows.count) else { return nil }
        var seen = Set<Int>()
        var result = [NavigationRow]()
        for row in rows {
            guard let id = row["id"] as? Int, id > 0, seen.insert(id).inserted,
                  let raw = row["kind"] as? String, let kind = NavigationRow.Kind(rawValue: raw),
                  let title = row["title"] as? String, !title.isEmpty, title.count <= 160 else { return nil }
            var url: URL?
            if let path = row["path"] as? String {
                guard path.utf8.count <= 180, path.hasPrefix("/"),
                      let link = SidebarLink(URL(string: "https://grok.com" + path), title) else { return nil }
                url = link.url
            }
            result.append(NavigationRow(id: id, kind: kind, title: title,
                selected: row["selected"] as? Bool == true, expanded: row["expanded"] as? Bool, url: url,
                manageable: (kind == .chat || kind == .project) && row["manageable"] as? Bool == true))
        }
        return result
    }

    private static let findSidebarToggle = #"""
    function findSidebarToggle(panel) {
        if (!panel) return;
        const shell = panel.closest('[data-app-shell]') || document;
        const available = button => !button.matches(':disabled,[aria-disabled=true]') &&
            !button.closest('[inert],[aria-hidden=true]') && button.getClientRects().length &&
            getComputedStyle(button).visibility === 'visible';
        return [...shell.querySelectorAll('button[aria-controls="app-sidebar"]')].find(available) ??
            [...shell.querySelectorAll('button[aria-expanded]:has(use[href$="-layout-sidebar-left"])')].find(available);
    }
    """#

    private static let toggleSidebar = findSidebarToggle + #"""

    if (location.origin !== 'https://grok.com' || self !== top) return;
    const toggle = findSidebarToggle(document.querySelector('aside#app-sidebar'));
    if (toggle) {
        globalThis.asterNavigation?.skipAutoExpand();
        toggle.click();
    }
    """#

    // Only inspect the navigation panel. A click from Swift resolves to an existing
    // button in this document, never to an arbitrary selector or a private API.
    static let install = findSidebarToggle + #"""

    if (location.origin !== 'https://grok.com' || self !== top) return;
    globalThis.asterNavigation?.dispose();
    const ids = new WeakMap();
    let controls = new Map(), counter = 0, last, root, panel, main, style, observer, parentObserver;
    let disposed = false, timer, skipAutoExpand = false;
    let invalidSince;
    let managedRow, priorInputs, renameField, menuAnchor;
    const send = rows => {
        const next = JSON.stringify(rows);
        if (last === next) return;
        last = next;
        webkit.messageHandlers.navigationRows.postMessage({ticket, rows});
    };
    const label = e => {
        if (e.hasAttribute("data-account-trigger")) return "账户与设置";
        if (e.matches('[aria-keyshortcuts="Meta+J"]')) return "新建聊天";
        return (e.innerText?.trim().split("\n")[0] || e.textContent || e.getAttribute("aria-label") || "").trim().slice(0,150);
    };
    function managementButton(row, kind) {
        const group = row.closest('[data-reorder-item]');
        if (!group || (kind !== 'chat' && kind !== 'project')) return;
        const icon = 'button[data-icon-button][aria-haspopup="menu"]:has(use[href$="-ellipsis"])';
        const primary = kind === 'chat' ? 'button[draggable]' : 'button[data-project-row]';
        for (let scope = row.parentElement; scope && group.contains(scope); scope = scope.parentElement) {
            const rows = scope.querySelectorAll(primary);
            if (rows.length !== 1 || rows[0] !== row) return;
            const menus = scope.querySelectorAll(icon);
            if (menus.length === 1 && !menus[0].matches(':disabled,[aria-disabled=true]')) {
                return {button: menus[0], scope};
            }
        }
    }
    function clearRenameField() {
        if (!renameField) return;
        renameField.removeAttribute('data-aster-rename');
        if (renameField.hasAttribute('data-aster-rename-popover')) {
            renameField.removeAttribute('popover');
            renameField.removeAttribute('data-aster-rename-popover');
        }
        renameField = undefined;
    }
    function updateRenameField() {
        if (!priorInputs) return;
        const inputs = [...panel.querySelectorAll('input[type=text]:not(:disabled)[aria-label]')]
            .filter(input => !priorInputs.has(input));
        const field = inputs.find(input => managedRow?.contains(input)) ?? (inputs.length === 1 ? inputs[0] : undefined);
        if (field === renameField) return;
        clearRenameField();
        if (!field) {
            managedRow = priorInputs = undefined;
            return;
        }
        renameField = field;
        field.setAttribute('data-aster-rename', '');
        // Keep the in-place editor usable above the clipped navigation column.
        if (!field.hasAttribute('popover') && typeof field.showPopover === 'function') {
            field.setAttribute('popover', 'manual');
            field.setAttribute('data-aster-rename-popover', '');
            field.showPopover();
        }
        field.focus({preventScroll:true});
        field.select();
    }
    function snapshot() {
        const items = [], next = new Map();
        const exact = panel.id === "app-sidebar";
        for (const e of panel.querySelectorAll(exact ? 'button,a[href]' : 'a[href]')) {
            if (items.length >= 200) break;
            let path, kind;
            if (e.tagName === 'A') {
                if (e.origin !== location.origin || !/^\/(c|chat|project|projects)\/[a-zA-Z0-9_-]{6,128}$/.test(e.pathname)) continue;
                path = e.pathname;
                kind = path.startsWith('/p') ? 'project' : 'chat';
            } else {
                if (e.matches('[data-icon-button], [aria-disabled=true], :disabled') ||
                    e.offsetWidth < 110 || !e.offsetHeight || e.closest('[inert],[aria-hidden=true]')) continue;
                if (e.hasAttribute('data-account-trigger')) kind = 'account';
                else if (e.matches('[aria-keyshortcuts="Meta+J"]') || e.querySelector('use[href$="-plus-circle-filled"]')) kind = 'newChat';
                else if (e.hasAttribute('data-project-row')) kind = 'project';
                else if (e.hasAttribute('aria-expanded') && (e.hasAttribute('aria-controls') ||
                         (e.hasAttribute('aria-keyshortcuts') && e.closest('[data-reorder-item]')))) kind = 'group';
                else if (e.matches('button[draggable]') && e.closest('[data-reorder-item]')) kind = 'chat';
                else kind = 'tool';
            }
            const title = label(e);
            if (!title) continue;
            if (!ids.has(e)) ids.set(e, ++counter);
            const id = ids.get(e);
            const selected = e.matches('[aria-current=page],[aria-current=true],[aria-selected=true],[data-active=true],[data-selected=true]') ||
                (path && path === location.pathname) || false;
            const expanded = e.hasAttribute('aria-expanded') ? e.getAttribute('aria-expanded') === 'true' : undefined;
            const manageable = !!managementButton(e, kind);
            items.push({id,kind,title,selected,manageable,...(path ? {path} : {}),...(expanded === undefined ? {} : {expanded})});
            next.set(id,{element:e,kind});
        }
        controls = next;
        return items;
    }
    function clearMenuAnchor() {
        if (!menuAnchor) return;
        menuAnchor.removeAttribute('data-aster-menu-anchor');
        menuAnchor.style.removeProperty('--aster-menu-y');
        menuAnchor.style.removeProperty('--aster-menu-height');
        menuAnchor = undefined;
    }
    function positionMenuAnchor(button, anchor) {
        clearMenuAnchor();
        if (anchor?.length !== 2) return;
        const [top, bottom] = anchor;
        if (!(top >= 0 && bottom <= 1 && top < bottom)) return;
        // Anchor Grok's menu to the row in SwiftUI, measured in the web view's viewport.
        // Its own menu positioning still handles vertical flipping and submenus.
        menuAnchor = button;
        button.style.setProperty('--aster-menu-y', `${top * 100}vh`);
        button.style.setProperty('--aster-menu-height', `${(bottom - top) * 100}vh`);
        button.setAttribute('data-aster-menu-anchor', '');
    }
    function activate(key,id,title,management,anchor) {
        if (disposed || key !== ticket) return false;
        if (hasOpenDialog()) return true;
        const control = controls.get(id);
        const e = control?.element;
        if (!e?.isConnected || !panel?.contains(e) ||
            e.matches('[aria-disabled=true],:disabled,[data-icon-button]') || label(e) !== title) {
            schedule();
            return true;
        }
        if (e.tagName === 'A' && (e.origin !== location.origin || !/^\/(c|chat|project|projects)\//.test(e.pathname))) return false;
        if (management) {
            const menu = managementButton(e, control.kind);
            if (!menu) return false;
            // Grok replaces the row's controls when it enters inline edit mode.
            managedRow = menu.scope.parentElement;
            priorInputs = new Set(panel.querySelectorAll('input[type=text]'));
            if (anchor?.length !== 2) menu.button.scrollIntoView({block:'nearest',inline:'nearest'});
            positionMenuAnchor(menu.button, anchor);
            menu.button.click();
        } else {
            e.click();
        }
        schedule();
        return true;
    }
    function detach() {
        observer?.disconnect();
        parentObserver?.disconnect();
        style?.remove();
        root?.removeAttribute('data-aster-navigation');
        clearRenameField();
        clearMenuAnchor();
        managedRow = priorInputs = undefined;
        controls.clear();
        root = panel = main = style = null;
    }
    function dispose(key) {
        if ((key && key !== ticket) || disposed) return;
        disposed = true;
        clearTimeout(timer);
        removeEventListener('resize', schedule);
        removeEventListener('pagehide', disposePage);
        removeEventListener('visibilitychange', schedule);
        detach();
        delete globalThis.asterNavigation;
    }
    function disposePage() { send([]); dispose(); }
    globalThis.asterNavigation = {dispose,activate,skipAutoExpand: () => { skipAutoExpand = true; }};
    function schedule() {
        if (disposed || timer) return;
        timer = setTimeout(() => { timer = null; refresh(); }, 100);
    }
    function hasOpenDialog() {
        const dialogs = document.querySelectorAll(
            '[data-base-ui-portal] :is([role="dialog"],[role="alertdialog"])[data-open], dialog[open]'
        );
        return [...dialogs].some(dialog => dialog.getClientRects().length && getComputedStyle(dialog).visibility === 'visible');
    }
    function waitForSidebar() {
        invalidSince ??= performance.now();
        if (performance.now() - invalidSince < 900) {
            schedule();
            return;
        }
        detach();
        send([]);
    }
    function attach() {
        const target = document.querySelector('aside#app-sidebar');
        const content = document.querySelector('main,[role="main"]');
        let candidate = target;
        if (!candidate) {
            if (!content) return false;
            const options = [...document.querySelectorAll('aside,nav,[role="navigation"]')].filter(e => {
                const b = e.getBoundingClientRect();
                return !content.contains(e) && !e.contains(content) && b.left >= -1 && b.left < 90 &&
                    b.width >= 120 && b.width < innerWidth * 0.48 && b.height > innerHeight * 0.55 &&
                    e.querySelector('a[href^="/c/"],a[href^="/project/"],a[href^="/chat/"],a[href^="/projects/"]');
            });
            candidate = options.find(e=>options.every(other=>e.contains(other)));
        }
        if (!candidate) return false;
        const shell = target?.closest('[data-app-shell]');
        const column = shell && target.parentElement.parentElement === shell ? target.parentElement : candidate;
        const stage = shell && [...shell.children].find(e=>e.tagName==='SECTION' && !e.contains(target));
        const detail = stage || content;
        if (!detail || column.contains(detail) || detail.contains(column) || column.contains(document.activeElement) &&
           document.activeElement.matches('textarea,input,[contenteditable=true]')) return false;
        // Grok unmounts its rows while collapsed. Expand once using the site's own
        // sidebar control. Never expand groups, paginate, or activate account actions.
        if (target && (target.hasAttribute('inert') || target.getAttribute('aria-hidden')==='true')) {
            if (!skipAutoExpand && !document.hidden && innerWidth >= 840) {
                const toggle = findSidebarToggle(target);
                if (toggle?.getAttribute('aria-expanded') === 'false') {
                    skipAutoExpand = true;
                    toggle.click();
                    schedule();
                }
            }
            return false;
        }
        const box = candidate.getBoundingClientRect();
        if (box.width < 120 || box.height < innerHeight * 0.5 || box.left > 90 || box.left < -1) return false;
        panel = candidate;
        root = column;
        main = detail;
        const items = snapshot();
        if (!items.length) { detach(); return false; }
        const before = main.getBoundingClientRect();
        const width = Math.round(box.width);
        root.setAttribute('data-aster-navigation', ticket);
        style = document.createElement("style");
        const selector = '[data-aster-navigation="' + ticket + '"]';
        // Keep the real rows laid out so Grok can update its navigation, even when hidden.
        style.textContent = selector + '{ position:absolute!important; top:0!important; left:0!important; width:'+width+
            'px!important; height:100%!important; visibility:hidden!important; pointer-events:none!important; }' +
            selector + ' * {visibility:hidden!important;pointer-events:none!important;}' +
            selector + ' button[data-aster-menu-anchor] {position:fixed!important;top:var(--aster-menu-y)!important;' +
            'left:8px!important;right:auto!important;bottom:auto!important;height:var(--aster-menu-height)!important;' +
            'min-height:0!important;margin:0!important;transform:none!important;}' +
            selector + ' input[data-aster-rename] {visibility:visible!important;pointer-events:auto!important;' +
            'position:fixed!important;top:64px!important;left:16px!important;z-index:1000!important;' +
            'right:auto!important;bottom:auto!important;margin:0!important;box-sizing:border-box!important;' +
            'width:min(340px,calc(100vw - 32px))!important;height:36px!important;padding:0 10px!important;' +
            'background:Canvas!important;color:CanvasText!important;border:1px solid GrayText!important;' +
            'border-radius:8px!important;box-shadow:0 4px 16px #0003!important;}' +
            (target ? 'button[aria-controls="app-sidebar"],button[aria-expanded]:has(use[href*="layout-sidebar-left"]){display:none!important;}' : '');
        document.head.append(style);
        const after = main.getBoundingClientRect();
        if (getComputedStyle(root).visibility !== 'hidden' ||
            (after.width < before.width + 40 && after.left > before.left - 40 && before.left > 40)) {
            detach(); return false;
        }
        observer = new MutationObserver(schedule);
        observer.observe(panel, {childList:true, subtree:true, characterData:true, attributes:true,
            attributeFilter:['href','aria-label','aria-current','aria-selected','aria-expanded','data-selected','data-active','inert','aria-hidden']});
        parentObserver = new MutationObserver(schedule);
        parentObserver.observe(root.parentElement, {childList:true});
        if (root !== panel) parentObserver.observe(root, {childList:true});
        if (shell?.parentElement) parentObserver.observe(shell.parentElement, {childList:true});
        parentObserver.observe(document.head, {childList:true});
        send(items);
        return true;
    }
    function refresh() {
        if (disposed || (document.hidden && panel?.isConnected && !panel.offsetWidth)) return;
        if (!panel) { attach(); return; }
        if (menuAnchor && (!menuAnchor.isConnected || menuAnchor.getAttribute('aria-expanded') === 'false')) clearMenuAnchor();
        // Grok makes its application shell inert while a portal dialog is open.
        // Keep the column width and the last good rows until the dialog closes.
        if (hasOpenDialog()) {
            invalidSince = undefined;
            schedule();
            return;
        }
        if (!root.isConnected || !main.isConnected || !panel.isConnected || !root.contains(panel) ||
            !style.isConnected || getComputedStyle(root).visibility !== 'hidden' ||
            panel.matches('[inert],[aria-hidden=true]')) {
            waitForSidebar();
            return;
        }
        updateRenameField();
        const items = snapshot();
        if (!items.length) { waitForSidebar(); return; }
        invalidSince = undefined;
        send(items);
    }
    addEventListener('resize', schedule);
    addEventListener('visibilitychange', schedule);
    addEventListener('pagehide', disposePage, {once:true});
    const bootStarted = performance.now();
    let documentLoadedAt;
    while (!disposed && !panel && !attach()) {
        const now = performance.now();
        if (document.readyState === 'complete') documentLoadedAt ??= now;
        if (now - bootStarted >= 8500 || (documentLoadedAt !== undefined && now - documentLoadedAt >= 3800)) break;
        await new Promise(resolve => setTimeout(resolve, 180));
    }
    return !!panel;
    """#
}
