import AppKit
import SwiftUI
import Testing
import WebKit
@testable import Riai

@Suite(.serialized) @MainActor
struct WorkspaceTests {
    private func wait(for seconds: Int = 8, until condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(seconds)
        while !condition() {
            guard ContinuousClock.now < deadline else { throw CocoaError(.coderValueNotFound) }
            try await Task.sleep(for: .milliseconds(30))
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["RIAI_LIVE_TEST"] == "1"))
    func publicSites() async throws {
        try await checkPublicSites(login: false)
        try await checkPublicSites(login: true)
    }

    private func checkPublicSites(login: Bool) async throws {
        _ = NSApplication.shared
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = WorkspaceModel(defaults: defaults, temporary: true)
        model.showAll()
        defer { for site in model.order { model.session(site).shutDown() } }
        for site in model.order {
            let pane = model.session(site)
            pane.start(at: login ? nil : site.home)
            if login { pane.restartSignIn() }
            pane.view?.frame = CGRect(x: 0, y: 0, width: 720, height: 590)
        }
        let deadline = ContinuousClock.now + .seconds(40)
        var pending = Set(model.order)
        while !pending.isEmpty && ContinuousClock.now < deadline {
            for site in Array(pending) {
                let pane = model.session(site)
                let view = try #require(pane.view)
                let status = (try? await view.evaluateJavaScript(#"""
                    (() => {
                        const controls = [...document.querySelectorAll('a,button,[role=button],input,textarea,[contenteditable=true]')];
                        if (!controls.some(el => el.getBoundingClientRect().width > 8)) return '';
                        const login = controls.some(el => /sign.?in|log.?in|continue with|登录|登入|邮箱|email/i.test(el.innerText || el.getAttribute('aria-label') || el.type));
                        const composer = !!document.querySelector('textarea,[contenteditable=true],[role=textbox]');
                        if (!login && !composer) return '';
                        const form = !!document.querySelector('input[type=email], input[autocomplete=username], input[type=password]') ||
                            controls.some(el => /continue with|use email|電子郵件|使用.*登录|邮箱|email/i.test(el.innerText));
                        const sidebar = [...document.querySelectorAll('aside,nav,mat-sidenav,side-navigation,bard-sidenav,[id*=sidebar]')].slice(0,12)
                            .map(el => el.tagName + ':' + (el.id.includes('sidebar') ? el.id.slice(0,32) : '')).join(',');
                        return 'login=' + login + ' form=' + form + ' composer=' + composer + ' styled=' + !!document.querySelector('#riai-glass-style') + ' sidebar=' + sidebar;
                    })()
                    """#)) as? String
                if let status, !status.isEmpty, !login || status.contains("form=true") {
                    let url = try #require(view.url)
                    print(login ? "Public login" : "Public page", site.rawValue, url.host() ?? "-", status)
                    if site.destination(url) == .account { #expect(status.contains("styled=false")) }
                    #expect([Site.Destination.web, .account].contains(site.destination(url)))
                    #expect(pane.blockedLoginHost == nil)
                    pending.remove(site)
                }
            }
            try await Task.sleep(for: .milliseconds(400))
        }
        for site in pending {
            let pane = model.session(site)
            Issue.record("No public controls on \(site.rawValue), host \(pane.url?.host() ?? "-"), failed \(pane.failure != nil), blocked \(pane.blockedLoginHost ?? "-")")
        }
    }
}

extension WorkspaceTests {
    @Test func stableProfiles() {
        _ = NSApplication.shared
        let stores = AIService.allCases.map { $0.websiteDataStore() }
        #expect(stores.first === WKWebsiteDataStore.default())
        #expect(stores.allSatisfy { $0.isPersistent })
        #expect(Set(stores.compactMap(\.identifier)).count == 4)
        #expect(stores.map(\.identifier) == AIService.allCases.map { $0.websiteDataStore().identifier })
    }

    @Test func lumoIsOptInAndServiceOrderPersists() {
        _ = NSApplication.shared
        let suite = UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = WorkspaceModel(defaults: defaults, temporary: true)
        defer { for service in AIService.allCases { model.session(service).shutDown() } }
        #expect(!model.isEnabled(.lumo))
        #expect(!model.availableServices.contains(.lumo))

        model.setEnabled(.lumo, true)
        #expect(model.availableServices.contains(.lumo))
        model.moveService(from: IndexSet(integer: model.serviceOrder.firstIndex(of: .lumo)!), to: 0)

        let restored = WorkspaceModel(defaults: defaults, temporary: true)
        defer { for service in AIService.allCases { restored.session(service).shutDown() } }
        #expect(restored.isEnabled(.lumo))
        #expect(restored.serviceOrder.first == .lumo)
        #expect(restored.availableServices.first == .lumo)
        restored.setEnabled(.lumo, false)
        #expect(!restored.availableServices.contains(.lumo))
    }

    @Test func serviceSwitcherRebuildsOnlyWhenTheEnabledSetChanges() {
        _ = NSApplication.shared
        let strip = ServiceSwitcher.Strip()
        strip.update(selected: .grok, enabled: true, reduceMotion: true,
                     reduceTransparency: false, services: AIService.defaultCases)
        #expect(strip.subviews.compactMap { $0 as? NSButton }.count == AIService.defaultCases.count)
        strip.update(selected: .lumo, enabled: true, reduceMotion: true,
                     reduceTransparency: false, services: AIService.allCases)
        let enabledTitles = strip.subviews.compactMap { ($0 as? NSButton)?.title }
        #expect(enabledTitles == AIService.allCases.map(\.rawValue))
        strip.update(selected: .grok, enabled: true, reduceMotion: true,
                     reduceTransparency: false, services: AIService.defaultCases)
        #expect(strip.subviews.compactMap { $0 as? NSButton }.count == AIService.defaultCases.count)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["RIAI_LIVE_TEST"] == "1"))
    func publishedGoogleRegions() async throws {
        let source = try #require(URL(string: "https://www.google.com/supported_domains"))
        let (data, response) = try await URLSession(configuration: .ephemeral).data(from: source)
        try #require((response as? HTTPURLResponse)?.statusCode == 200)
        let suffixes = String(decoding: data, as: UTF8.self).split(whereSeparator: \.isWhitespace)
        try #require(suffixes.contains(".google.co.jp"))
        for suffix in suffixes {
            let url = try #require(URL(string: "https://accounts\(suffix)/ServiceLogin"))
            for service in AIService.allCases { #expect(service.destination(url) == .account) }
        }
        print("Public Google domain checks", suffixes.count, "×", AIService.allCases.count)
    }

    @Test func regionalGoogleRedirectsAreAccountOriginsOnly() throws {
        for suffix in ["co.jp", "com.sg", "de", "co.uk", "com.hk", "cat", "com"] {
            let url = try #require(URL(string: "https://accounts.google.\(suffix)/ServiceLogin?state=fixture"))
            for site in AIService.allCases { #expect(site.destination(url) == .account) }
            #expect(AIService.matching(url) == nil)
            #expect(SidebarLink(url, "Login") == nil)
        }
        for site in AIService.allCases {
            for invalid in ["http://accounts.google.co.jp/", "https://accounts.google.co.jp:8443/",
                            "https://accounts.google.co.jp.example.net/", "https://other.google.co.jp/",
                            "https://user@accounts.google.co.jp/"] {
                let url = try #require(URL(string: invalid))
                #expect(site.destination(url) != .account)
            }
        }
    }

    @Test func regionalRedirectChainIsScopedToGoogleLogin() async throws {
        _ = NSApplication.shared
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = BrowserSession(service: .gemini, dataStore: .nonPersistent(), defaults: defaults)
        session.start(at: nil)
        defer { session.shutDown() }
        let view = try #require(session.view)
        for host in ["accounts.google.com", "accounts.google.co.jp", "consent.google.co.jp", "accounts.google.com.sg"] {
            let url = try #require(URL(string: "https://\(host)/ServiceLogin"))
            view.loadHTMLString("<title>\(host)</title>", baseURL: url)
            try await wait { !view.isLoading && view.title == host }
            #expect(session.blockedLoginHost == nil && session.shareableURL == nil)
            #expect((try await view.evaluateJavaScript("!!document.getElementById('riai-glass-style')")) as? Bool == false)
        }
        view.loadHTMLString("<title>Home</title>", baseURL: session.service.home)
        try await wait { !view.isLoading && view.title == "Home" }
        let direct = try #require(URL(string: "https://accounts.google.co.jp/ServiceLogin"))
        view.loadHTMLString("<title>Direct</title>", baseURL: direct)
        try await wait { !view.isLoading }
        #expect(view.url == session.service.home && view.title == "Home")
    }

    @Test func routesAndFavoritesAreIsolated() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let library = Library(defaults: defaults)
        let paths: [AIService: String] = [.grok: "c", .chatGPT: "c", .gemini: "app", .claude: "chat", .lumo: "lumo"]
        for site in AIService.defaultCases {
            #expect(site.destination(site.home) == .web)
            #expect(site.destination(site.signIn) == .account)
            #expect(SidebarLink(site.signIn, "Sign in") == nil)
            for other in AIService.allCases where site != other {
                #expect(site.destination(other.home) == .external)
            }
            let link = try #require(SidebarLink(URL(string: "https://\(site.host)/\(paths[site]!)/abcdef12?secret=value#hash"),
                                                  "Chat - \(site.rawValue)"))
            #expect(link.title == "Chat")
            #expect(link.url.query == nil && link.url.fragment == nil)
            #expect(AIService.matching(link.url) == site)
            library.toggle(link)
            library.visit(link)
            for host in ["\(site.host).example.net", "accounts.google.com.example.net", "auth.openai.com:8443"] {
                let target = try #require(URL(string: "https://\(host)/oauth/callback"))
                #expect(site.destination(target) == .external)
            }
        }
        #expect(Library(defaults: defaults).favorites.count == 4)
        library.clearRecent(for: .claude)
        #expect(library.recent.count == 3)
        #expect(AIService.chatGPT.destination(URL(string: "https://auth.openai.com/authorize")!) == .account)
        #expect(AIService.claude.destination(URL(string: "https://auth.openai.com/authorize")!) == .external)
        #expect(AIService.gemini.destination(URL(string: "https://accounts.google.com/ServiceLogin")!) == .account)
        #expect(SidebarLink(URL(string: "https://claude.ai/auth/callback?code=test"), "x") == nil)
        #expect(SidebarLink(URL(string: "https://gemini.google.com/c/12345678"), "x") == nil)
    }

    @Test func layoutStaysInsideTheWindow() {
        for count in 1...4 {
            for size in [CGSize(width: 810, height: 525), CGSize(width: 1600, height: 970)] {
                for stacked in [true, false] {
                    for split in [CGPoint(x: -1, y: 2), CGPoint(x: 0.5, y: 0.5), CGPoint(x: 1, y: 0)] {
                        let layout = PaneFrames(size: size, count: count, stacked: stacked, split: split)
                        #expect(layout.pages.count == count)
                        let bounds = CGRect(origin: .zero, size: size)
                        for (index, frame) in layout.pages.enumerated() {
                            #expect(bounds.contains(frame))
                            #expect(frame.width >= 340 && frame.height >= 218)
                            #expect(layout.pages.prefix(index).allSatisfy { !$0.intersects(frame) })
                        }
                        let total = (layout.pages + [layout.column, layout.row].compactMap { $0 })
                            .reduce(CGFloat.zero) { $0 + $1.width * $1.height }
                        let overlap: CGFloat = count == 4 ? 64 : 0
                        #expect(total - overlap == size.width * size.height)
                    }
                }
            }
        }
    }

    @Test func fourWebViewsKeepTheirDraftsAndFocus() async throws {
        _ = NSApplication.shared
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = WorkspaceModel(defaults: defaults, temporary: true)
        defer { for site in AIService.allCases { model.session(site).shutDown() } }
        #expect(model.visible == [.grok])
        #expect(AIService.allCases.allSatisfy { model.session($0).view == nil })
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1260, height: 820),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let host = NSHostingView(rootView: Workspace(model: model))
        var originals: [AIService: WKWebView] = [:]
        let paths: [AIService: String] = [.grok: "c", .chatGPT: "c", .gemini: "app", .claude: "chat"]
        let sidebars: [AIService: String] = [.grok: "<aside id=app-sidebar></aside>", .chatGPT: "<aside id=ds-sidebar></aside>",
                                             .gemini: "<mat-sidenav></mat-sidenav>", .claude: "<nav data-testid=menu-sidebar></nav>"]
        for site in AIService.defaultCases {
            let pane = model.session(site)
            pane.start(at: nil)
            let web = try #require(pane.view)
            originals[site] = web
            if site == .grok {
                window.contentView = host
                host.layoutSubtreeIfNeeded()
                try await wait { web.window === window }
                #expect(AIService.defaultCases.dropFirst().allSatisfy { model.session($0).view == nil })
            }
            web.loadHTMLString("""
                <title>Fixture \(site.rawValue)</title>
                \(sidebars[site]!)
                <textarea>Draft \(site.rawValue)</textarea><div role=menu>Menu</div>
                """, baseURL: URL(string: "https://\(site.host)/\(paths[site]!)/sample123")!)
            try await wait { pane.current != nil && !web.isLoading }
            #expect(pane.canToggleSidebar)
            #expect(pane.canSearchSidebar == (site == .grok))
            #expect(!web.configuration.websiteDataStore.isPersistent)
            #expect(web.configuration.preferences.inactiveSchedulingPolicy == .suspend)
        }
        model.showAll()
        model.add(.claude)
        #expect(model.visible.count == 4)
        try await wait {
            host.layoutSubtreeIfNeeded()
            return originals.values.allSatisfy { $0.window === window && $0.frame.width > 500 && $0.frame.width < 700 }
        }
        #expect(Set(originals.values.map { ObjectIdentifier($0.configuration.websiteDataStore) }).count == 4)
        #expect(model.library.recent.count == 4)
        let clicked = try #require(originals[.gemini])
        let point = clicked.convert(NSPoint(x: clicked.bounds.midX, y: clicked.bounds.midY), to: nil)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
            NSApp.sendEvent(event)
        }
        #expect(model.active.view === clicked)
        model.select(.chatGPT)
        #expect(model.active.view === originals[.chatGPT])
        #expect(model.visible == [.chatGPT])
        model.showAll()
        model.toggleExpand(.gemini)
        #expect(model.visible == [.gemini])
        try await wait {
            host.layoutSubtreeIfNeeded()
            return originals[.gemini]!.frame.width > 1000 && originals[.chatGPT]!.window == nil
        }
        model.toggleExpand(.gemini)
        model.moveFirst(.claude)
        #expect(model.order.first == .claude)
        model.remove(.grok)
        #expect(model.visible.count == 3)
        model.select(.grok)
        #expect(model.order == [.grok])
        model.add(.claude)
        #expect(model.visible == [.grok, .claude])
        model.showAll()
        try await wait {
            host.layoutSubtreeIfNeeded()
            return originals.values.allSatisfy { $0.window === window && $0.frame.width < 700 }
        }
        model.languageSelection = .japanese
        for (site, view) in originals {
            let pane = model.session(site)
            #expect(pane.view === view)
            #expect(pane.language == .japanese)
            let value = try await view.evaluateJavaScript("document.querySelector('textarea').value")
            #expect(value as? String == "Draft " + site.rawValue)
            let glass = try await view.evaluateJavaScript("""
                getComputedStyle(document.querySelector('[role=menu]')).boxShadow !== 'none' &&
                getComputedStyle(document.querySelector('nav,aside,mat-sidenav'),
                    location.host === 'grok.com' || (innerWidth >= 768 && location.host !== 'gemini.google.com') ? '::before' : null).backgroundImage !== 'none'
                """)
            #expect(glass as? Bool == true, "Missing glass in \(site.rawValue)")
        }
        model.usesGlassStyle = false
        for view in originals.values {
            let shadow = try await view.evaluateJavaScript("getComputedStyle(document.querySelector('[role=menu]')).boxShadow")
            #expect(shadow as? String == "none")
        }
        let favorite = try #require(model.session(.gemini).current)
        model.open(favorite)
        #expect(model.selected == .gemini)
        #expect(model.active.view === originals[.gemini])
        model.usesGlassStyle = true
        let web = try #require(model.active.view)
        _ = try await web.evaluateJavaScript("history.pushState({}, '', '/login')")
        try await wait { model.active.url?.path == "/login" }
        #expect(model.active.shareableURL == nil)
        #expect(!model.active.canToggleSidebar)
        #expect(model.library.recent.count == 3)
        #expect((try await web.evaluateJavaScript("!!document.getElementById('riai-glass-style')")) as? Bool == false)
        _ = try await web.evaluateJavaScript("history.pushState({}, '', '/app/sample123')")
        try await wait { model.active.url?.path == "/app/sample123" }
        #expect((try await web.evaluateJavaScript("!!document.getElementById('riai-glass-style')")) as? Bool == true)
    }
}

extension WorkspaceTests {
    @Test func persistLayoutAndResetWithoutErasingSites() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = WorkspaceModel(defaults: defaults, temporary: true)
        #expect(model.visible == [.grok])
        model.add(.claude)
        model.stacked = true
        model.split = CGPoint(x: 0.61, y: 0.43)
        model.swap(.grok, with: .claude)
        model.toggleExpand(.claude)
        model.languageSelection = .japanese
        model.usesGlassStyle = false
        model.active.pageZoom = 1.3
        defaults.set(true, forKey: "menuBar")
        defaults.set(true, forKey: "hotKey")
        let link = try #require(SidebarLink(URL(string: "https://claude.ai/chat/fixture12")!, "Fixture"))
        model.library.toggle(link)
        let restored = WorkspaceModel(defaults: defaults, temporary: true)
        #expect(restored.order == [.claude, .grok])
        #expect(restored.selected == .claude && restored.expanded && restored.stacked)
        #expect(restored.visible == [.claude])
        #expect(restored.split == model.split)
        #expect(restored.active.pageZoom == 1.3)
        #expect(restored.session(.grok).pageZoom == 1)
        #expect(restored.active.view == nil)
        restored.active.start(at: nil)
        let web = try #require(restored.active.view)
        defer { restored.session(.claude).shutDown() }
        #expect(web.pageZoom == 1.3)
        restored.resetWorkspace()
        #expect(restored.visible == [.grok])
        #expect(restored.session(.claude).view === web)
        #expect(web.pageZoom == 1)
        #expect(!restored.stacked && !restored.expanded && restored.split == CGPoint(x: 0.5, y: 0.5))
        #expect(restored.languageSelection == .japanese && !restored.usesGlassStyle)
        restored.select(.gemini)
        restored.resetSettings()
        let fresh = WorkspaceModel(defaults: defaults, temporary: true)
        #expect(fresh.order == [.grok])
        #expect(fresh.languageSelection == .automatic && fresh.usesGlassStyle)
        #expect(!defaults.bool(forKey: "menuBar") && !defaults.bool(forKey: "hotKey"))
        #expect(fresh.library.favorites.first?.url == link.url)
        defaults.set(Data([1, 2, 3]), forKey: "workspaceLayout.v1")
        #expect(WorkspaceModel(defaults: defaults, temporary: true).visible == [.grok])
    }

    @Test func localSidebarMotionAndCacheFollowTheVisibleDrawer() async throws {
        _ = NSApplication.shared
        for (site, toggle, close) in [
            (AIService.chatGPT, "aria-controls=ds-sidebar", "data-testid=close-sidebar-button"),
            (.claude, "data-testid=sidebar-toggle", "data-testid=close-sidebar"),
            (.gemini, "data-test-id=side-nav-menu-button", "data-test-id=side-nav-close-button")
        ] {
            let pane = BrowserSession(service: site, dataStore: .nonPersistent())
            defer { pane.shutDown() }
            pane.start(at: nil)
            let web = try #require(pane.view)
            web.frame = NSRect(x: 0, y: 0, width: 1080, height: 640)
            web.loadHTMLString("""
                <title>Ready</title>
                <header><button id=toggle \(toggle) onclick="document.body.classList.toggle('open')">Toggle</button></header>
                <aside id=ds-sidebar data-testid=menu-sidebar data-test-id=side-nav></aside>
                """, baseURL: site.home)
            try await wait { !web.isLoading && web.title == "Ready" }
            let result = try await web.callAsyncJavaScript("""
                const click = globalThis.riaiToggleSidebar;
                const panel = document.querySelector('aside');
                click();
                if (!panel.hasAttribute('data-riai-toggling') ||
                    document.documentElement.hasAttribute('data-riai-toggling')) return false;
                const query = document.querySelectorAll;
                let scans = 0;
                document.querySelectorAll = function(...args) { scans++; return query.apply(this, args); };
                try { click(); } finally { delete document.querySelectorAll; }
                if (scans || document.body.classList.contains('open')) return false;
                panel.innerHTML = '<button \(close)>Close</button>';
                let closed = false;
                panel.firstChild.onclick = () => closed = true;
                click();
                if (!closed) return false;
                panel.replaceChildren();
                click();
                const old = document.querySelector('header button');
                const replacement = old.cloneNode(true);
                let moved = false;
                replacement.onclick = () => moved = true;
                old.after(replacement);
                const style = document.createElement('style');
                style.textContent = 'header button:first-child { position:fixed; left:-500px }';
                document.head.append(style);
                click();
                return moved;
                """, arguments: [:], in: nil, contentWorld: .defaultClient)
            #expect(result as? Bool == true)
        }
    }

    @Test func popupLayersAndTransparencyFollowTheCurrentPreference() async throws {
        _ = NSApplication.shared
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let script = WebAppearance.install(for: .chatGPT, enabled: true, accent: "#007aff", reduceTransparency: true)
        config.userContentController.addUserScript(WKUserScript(source: script, injectionTime: .atDocumentStart,
                                                                forMainFrameOnly: true, in: .defaultClient))
        let web = WKWebView(frame: NSRect(x: 0, y: 0, width: 570, height: 450), configuration: config)
        web.loadHTMLString("""
            <title>Ready</title><div data-base-ui-portal>
              <div id=outer data-base-ui-focusable data-side=top>
                <div id=inner role=menu><button role=menuitem>Action</button></div>
              </div>
              <div id=blank data-base-ui-focusable data-side=top role=menu>   </div>
            </div>
            <div data-radix-popper-content-wrapper>
              <div id=positioner data-side=right>
                <div id=radix role=menu><button role=menuitem>Action</button></div>
              </div>
            </div>
            """, baseURL: AIService.chatGPT.home)
        try await wait { !web.isLoading && web.title == "Ready" }
        for (index, reduce) in [true, false, true].enumerated() {
            if index > 0 {
                _ = try await web.callAsyncJavaScript(WebAppearance.update(for: .chatGPT),
                    arguments: ["enabled": true, "color": "#007aff", "reduceTransparency": reduce],
                    in: nil, contentWorld: .defaultClient)
            }
            let valid = try await web.evaluateJavaScript("""
                (() => {
                    const css = id => getComputedStyle(document.getElementById(id));
                    const menu = css('inner');
                    const reduced = \(reduce) || matchMedia('(prefers-contrast: more), (prefers-reduced-transparency: reduce)').matches;
                    return ['outer','blank','positioner'].every(id => css(id).boxShadow === 'none' && css(id).backdropFilter === 'none') &&
                        css('radix').boxShadow !== 'none' &&
                        menu.boxShadow !== 'none' && (reduced ? menu.backdropFilter === 'none' && menu.backgroundImage === 'none'
                                                            : menu.backdropFilter.includes('blur(9px)'));
                })()
                """)
            #expect(valid as? Bool == true)
        }
        let cleared = try await web.evaluateJavaScript("""
            ['inner', 'radix'].every(id => {
                const menu = document.getElementById(id);
                menu.replaceChildren(' ');
                return [menu, menu.parentElement].every(el =>
                    getComputedStyle(el).boxShadow === 'none' && getComputedStyle(el).backdropFilter === 'none');
            })
            """)
        #expect(cleared as? Bool == true)
    }

    @Test func sidebarCacheSurvivesMotionAndRejectsReplacedControls() async throws {
        _ = NSApplication.shared
        let pane = BrowserSession(service: .chatGPT, dataStore: .nonPersistent())
        pane.start(at: nil)
        defer { pane.shutDown() }
        let web = try #require(pane.view)
        web.frame = NSRect(x: 0, y: 0, width: 1080, height: 600)
        web.loadHTMLString("""
            <title>Ready</title>
            <header><button aria-controls="ds-sidebar" onclick="document.title+='!'">Toggle</button></header>
            """, baseURL: pane.service.home)
        try await wait { pane.canToggleSidebar && web.title == "Ready" && !web.isLoading }
        pane.toggleSidebar()
        try await wait { web.title == "Ready!" }
        let scans = try await web.callAsyncJavaScript("""
            for (let i = 0; i < 100 && document.documentElement.hasAttribute('data-riai-toggling'); i++)
                await new Promise(resolve => setTimeout(resolve, 10));
            if (document.documentElement.hasAttribute('data-riai-toggling')) return -1;
            const query = document.querySelectorAll;
            let count = 0;
            document.querySelectorAll = function(...args) { count++; return query.apply(this, args); };
            try { globalThis.riaiToggleSidebar(); } finally { delete document.querySelectorAll; }
            return count;
            """, arguments: [:], in: nil, contentWorld: .defaultClient)
        #expect(scans as? Int == 0)
        try await wait { web.title == "Ready!!" }
        _ = try await web.evaluateJavaScript("""
            const old = document.querySelector('header button');
            const next = old.cloneNode(true);
            next.onclick = () => document.title = 'New';
            old.replaceWith(next);
            """)
        pane.toggleSidebar()
        try await wait { web.title == "New" }
    }

    @Test func rapidSidebarClicksReachCurrentButton() async throws {
        _ = NSApplication.shared
        let controls: [AIService: String] = [
            .grok: "aria-controls='app-sidebar' aria-keyshortcuts='Meta+B'",
            .chatGPT: "aria-controls='ds-sidebar'",
            .gemini: "data-test-id='side-nav-menu-button'",
            .claude: "data-testid='sidebar-toggle'"
        ]
        for service in AIService.defaultCases {
            let pane = BrowserSession(service: service, dataStore: .nonPersistent())
            pane.start(at: nil)
            defer { pane.shutDown() }
            let web = try #require(pane.view)
            web.frame = CGRect(x: 0, y: 0, width: 1080, height: 600)
            let control = try #require(controls[service])
            web.loadHTMLString("""
                <title>Ready</title><header data-app-shell><div data-leading-chrome>
                <button \(control) onclick="window.hits++;document.body.classList.toggle('open')">Toggle</button>
                </div></header><main></main>
                <script>window.hits=0;document.querySelector('main').innerHTML =
                  '<div><button aria-label="More">...</button></div>'.repeat(300)</script>
                """, baseURL: service.home)
            try await wait { pane.canToggleSidebar && web.title == "Ready" && !web.isLoading }
            for pass in 0..<4 {
                for _ in 0..<9 { pane.toggleSidebar() }
                let hits = try await web.evaluateJavaScript("window.hits")
                #expect(hits as? Int == (pass + 1) * 9)
                let open = try await web.evaluateJavaScript("document.body.classList.contains('open')")
                #expect(open as? Bool == pass.isMultiple(of: 2))
            }
            _ = try await web.evaluateJavaScript("""
                const old = document.querySelector('header button');
                const next = old.cloneNode(true);
                next.onclick = () => document.title = '123';
                old.after(next);
                old.style.display = 'none';
                void 0
                """)
            pane.toggleSidebar()
            try await wait { web.title == "123" }
        }
    }

    @Test func sidebarBurstsWhileDisabledKeepOnlyTheOutstandingToggle() async throws {
        _ = NSApplication.shared
        for (service, control, panel) in [
            (AIService.grok, "aria-controls=app-sidebar aria-keyshortcuts='Meta+B'", "id=app-sidebar"),
            (.chatGPT, "data-testid=sidebar-toggle-button", "id=ds-sidebar"),
            (.gemini, "data-test-id=side-nav-menu-button", "data-test-id=side-nav"),
            (.claude, "data-testid=sidebar-toggle", "data-testid=menu-sidebar")
        ] {
            let pane = BrowserSession(service: service, dataStore: .nonPersistent())
            pane.start(at: nil)
            defer { pane.shutDown() }
            let web = try #require(pane.view)
            web.frame = CGRect(x: 0, y: 0, width: 1100, height: 700)
            web.loadHTMLString("""
                <title>Ready</title>
                <style>body{margin:0;display:flex}aside{width:240px;height:100vh}main{flex:1}</style>
                <aside \(panel)><nav><a href="/">History</a></nav></aside>
                <main><header data-app-shell><div data-leading-chrome>
                <button \(control) onclick="hits++;document.body.classList.toggle('open');
                    if (hits === 1) this.setAttribute(lock, 'true')">Toggle</button>
                </div></header></main>
                """, baseURL: service.home)
            try await wait { pane.canToggleSidebar && web.title == "Ready" && !web.isLoading }
            func waitForUnlock() async throws {
                let settled = try await web.callAsyncJavaScript("""
                    for (let i = 0; i < 80 && globalThis.riaiCancelPendingSidebar; ++i)
                        await new Promise(resolve => setTimeout(resolve, 10));
                    return !globalThis.riaiCancelPendingSidebar && !document.querySelector('[data-riai-measure]');
                    """, arguments: [:], in: nil, contentWorld: .defaultClient)
                #expect(settled as? Bool == true)
            }
            for width in [540, 1100] {
                web.frame.size.width = CGFloat(width)
                for count in 1...6 {
                    _ = try await web.evaluateJavaScript("""
                        window.hits=0; window.lock='\(width == 540 ? "disabled" : "aria-disabled")';
                        document.body.classList.remove('open')
                        """)
                    for _ in 0..<count { pane.toggleSidebar() }
                    let before = try await web.evaluateJavaScript("""
                        hits === 1 && !document.querySelector('[data-riai-fold],[data-riai-drawer]')
                        """)
                    #expect(before as? Bool == true)
                    _ = try await web.evaluateJavaScript("""
                        { const old = document.querySelector('button');
                          const next = \(count > 3 ? "old.cloneNode(true)" : "old");
                          if (next !== old) old.replaceWith(next);
                          next.removeAttribute(lock); }
                        """)
                    try await waitForUnlock()
                    let result = try await web.evaluateJavaScript("""
                        hits === \(count.isMultiple(of: 2) ? 2 : 1) &&
                        document.body.classList.contains('open') === \(count % 2 == 1) &&
                        document.querySelector('button').offsetWidth === 0 &&
                        !document.querySelector('[data-riai-fold],[data-riai-drawer]')
                        """)
                    #expect(result as? Bool == true, "\(service) \(width) × \(count)")
                }
            }
            _ = try await web.evaluateJavaScript("hits=0; document.querySelector('button').disabled=true")
            pane.toggleSidebar()
            _ = try await web.evaluateJavaScript("""
                location.hash='another-chat'; document.querySelector('button').disabled=false
                """)
            try await waitForUnlock()
            #expect(try await web.evaluateJavaScript("hits") as? Int == 0)
        }
    }

    @Test func sidebarTargetsOnlyTheVisibleControlInItsOwnPane() async throws {
        _ = NSApplication.shared
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = WorkspaceModel(defaults: defaults, temporary: true)
        model.showAll()
        defer { for site in model.order { model.session(site).shutDown() } }
        let controls: [AIService: String] = [
            .grok: "aria-controls='app-sidebar' aria-keyshortcuts='Meta+B'",
            .chatGPT: "aria-controls='ds-sidebar'",
            .gemini: "data-test-id='side-nav-menu-button'",
            .claude: "data-testid='sidebar-toggle'"
        ]
        for site in model.order {
            let pane = model.session(site)
            pane.start(at: nil)
            let web = try #require(pane.view)
            web.frame = CGRect(x: 0, y: 0, width: 540, height: 440)
            let control = try #require(controls[site])
            web.loadHTMLString("""
                <title>Ready</title>
                <button hidden \(control) onclick="document.title='Hidden'"></button>
                <button aria-controls="composer" aria-expanded="true" onclick="document.title='Composer'">Other</button>
                <button aria-label="Search" id="search">Search</button>
                <button aria-label="Open right panel" id="right">Right</button>
                <header data-app-shell><div data-leading-chrome>
                <button \(control) onclick="document.title=document.title==='Ready'?'Toggled':'Ready'">Toggle</button>
                </div></header>
                """, baseURL: site.home)
            try await wait { pane.canToggleSidebar && web.title == "Ready" && !web.isLoading }
            let visibility = try await web.evaluateJavaScript("""
                document.querySelector('header button').offsetWidth === 0 &&
                ['search','right'].every(id=>document.getElementById(id).offsetWidth > 0)
                """)
            #expect(visibility as? Bool == true, "Unexpected sidebar controls in \(site.rawValue)")
        }
        for site in model.order {
            let pane = model.session(site)
            pane.toggleSidebar()
            try await wait { pane.view?.title == "Toggled" }
            #expect(model.order.filter { $0 != site }.allSatisfy { model.session($0).view?.title == "Ready" })
            pane.usesGlassStyle = false
            let width = try await pane.view?.evaluateJavaScript("document.querySelector('header button').offsetWidth")
            #expect(width as? Int == 0)
            pane.toggleSidebar()
            try await wait { pane.view?.title == "Ready" }
        }
        for _ in 0..<3 {
            for service in model.order { model.session(service).toggleSidebar() }
        }
        try await wait { model.order.allSatisfy { model.session($0).view?.title == "Toggled" } }
        for service in model.order { model.session(service).toggleSidebar() }
        try await wait { model.order.allSatisfy { model.session($0).view?.title == "Ready" } }
        let claude = model.session(.claude)
        let web = try #require(claude.view)
        _ = try await web.evaluateJavaScript("""
            document.querySelector('header').innerHTML = '<button aria-label="Close sidebar">Close</button>';
            document.querySelector('header button').onclick = () => document.title = 'Replaced'; void 0
            """)
        #expect((try await web.evaluateJavaScript("document.querySelector('header button').offsetWidth")) as? Int == 0)
        claude.toggleSidebar()
        try await wait { web.title == "Replaced" }
        let chat = model.session(.chatGPT)
        let drawer = try #require(chat.view)
        _ = try await drawer.evaluateJavaScript("""
            const toggle = document.querySelector('header button');
            toggle.disabled = true;
            setTimeout(() => { toggle.disabled = false }, 200); void 0
            """)
        chat.toggleSidebar()
        try await wait { drawer.title == "Toggled" }
    }
}

extension WorkspaceTests {
    private func mouse(_ type: NSEvent.EventType, at point: NSPoint, in window: NSWindow, clickCount: Int = 1) throws {
        let event = try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, eventNumber: 1, clickCount: clickCount, pressure: 1))
        NSApp.sendEvent(event)
    }

    @Test func directSwitcherRespondsEvenForCurrentPane() async throws {
        _ = NSApplication.shared
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = WorkspaceModel(defaults: defaults, temporary: true)
        let host = NSHostingView(rootView: ServiceSwitcher(model: model).fixedSize())
        let window = NSPanel(contentRect: NSRect(origin: .zero, size: host.fittingSize), styleMask: [.titled, .nonactivatingPanel],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = host
        window.setFrameOrigin(NSPoint(x: -30000, y: -30000))
        window.alphaValue = 0
        window.orderFront(nil)
        try await Task.sleep(for: .milliseconds(100))
        host.layoutSubtreeIfNeeded()
        let centers: [(AIService, CGFloat)] = [(.grok, 0.1), (.chatGPT, 0.34), (.gemini, 0.61), (.claude, 0.87)]
        for (index, pair) in (centers + centers.reversed()).enumerated() {
            let (service, fraction) = pair
            if index < centers.count {
                model.showAll()
                model.activate(service)
            }
            host.layoutSubtreeIfNeeded()
            let point = host.convert(CGPoint(x: host.bounds.width * fraction, y: host.bounds.midY), to: nil)
            // Resolve the actual hit at each point and exercise the native action.
            let parent = try #require(host.superview)
            let button = try #require(host.hitTest(parent.convert(point, from: nil)) as? NSButton)
            #expect(button.title == service.rawValue)
            try mouse(.leftMouseDown, at: point, in: window)
            if index < centers.count { #expect(model.visible.count == 4) }
            try mouse(.leftMouseUp, at: point, in: window)
            try await Task.sleep(for: .milliseconds(45))
            #expect(model.visible == [service])
        }
    }

    @Test func pickerClickKeepsItsSlideThroughPointerDriftAndRelease() async throws {
        _ = NSApplication.shared
        let strip = ServiceSwitcher.Strip()
        strip.frame.size = strip.intrinsicContentSize
        let window = NSPanel(contentRect: strip.bounds, styleMask: [.titled, .nonactivatingPanel],
                             backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.alphaValue = 0
        window.contentView = strip
        window.setFrameOrigin(NSPoint(x: -30000, y: -30000))
        window.orderFront(nil)
        strip.update(selected: .grok, enabled: true, reduceMotion: false, reduceTransparency: false)
        let buttons = strip.subviews.compactMap { $0 as? NSButton }
        let layer = try #require(strip.subviews.first?.layer)
        var changes: [AIService] = []
        strip.onSelect = { changes.append($0) }
        try await wait { layer.presentation()?.frame == buttons[0].frame }
        for (index, drift) in [(3, CGPoint(x: 0, y: 1)), (1, CGPoint(x: -1, y: 0)), (2, .zero)] {
            let target = buttons[index].frame
            let start = try #require(layer.presentation()?.frame.midX)
            let point = strip.convert(CGPoint(x: target.midX, y: target.midY), to: nil)
            let end = CGPoint(x: point.x + drift.x, y: point.y + drift.y)
            let count = changes.count
            try mouse(.leftMouseDown, at: point, in: window)
            try await wait(for: 1) {
                guard let x = layer.presentation()?.frame.midX else { return false }
                return min(start, target.midX) < x && x < max(start, target.midX)
            }
            let slide = try #require(layer.animation(forKey: "position"))
            if drift != .zero {
                try mouse(.leftMouseDragged, at: end, in: window)
                #expect(layer.animation(forKey: "position")?.beginTime == slide.beginTime)
            }
            #expect(changes.count == count)
            try mouse(.leftMouseUp, at: end, in: window)
            #expect(changes.count == count + 1 && changes.last == AIService.allCases[index])
            #expect(layer.animation(forKey: "position")?.beginTime == slide.beginTime)
            #expect(layer.animation(forKey: "dragPreview") == nil)
            try await wait(for: 1) { layer.presentation()?.frame == target }
        }

        // Two successive presses straddle the narrow gap between adjacent buttons.
        let edge = (buttons[2].frame.maxX + buttons[3].frame.minX) / 2
        let left = strip.convert(CGPoint(x: edge - 1, y: strip.bounds.midY), to: nil)
        let right = strip.convert(CGPoint(x: edge + 1, y: strip.bounds.midY), to: nil)
        try mouse(.leftMouseDown, at: left, in: window)
        try mouse(.leftMouseUp, at: left, in: window)
        try mouse(.leftMouseDown, at: right, in: window, clickCount: 2)
        #expect(layer.frame.midX == buttons[3].frame.midX)
        #expect(changes.last == .gemini)
        try mouse(.leftMouseUp, at: right, in: window, clickCount: 2)
        #expect(changes == [.claude, .chatGPT, .gemini, .gemini, .claude])
        try await wait(for: 1) { layer.presentation()?.frame == buttons[3].frame }
    }

    @Test func dragPreviewsThenCommitsExactlyOneService() async throws {
        _ = NSApplication.shared
        let strip = ServiceSwitcher.Strip()
        strip.frame.size = strip.intrinsicContentSize
        let window = NSPanel(contentRect: strip.bounds, styleMask: [.titled, .nonactivatingPanel],
                             backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.alphaValue = 0
        window.contentView = strip
        window.setFrameOrigin(NSPoint(x: -30000, y: -30000))
        window.orderFront(nil)
        let buttons = strip.subviews.compactMap { $0 as? NSButton }
        let capsules = strip.subviews.filter { !($0 is NSButton) }
        try #require(capsules.count == 1)
        let lens = try #require(capsules.first)
        let points = buttons.map { $0.convert(CGPoint(x: $0.bounds.midX, y: $0.bounds.midY), to: nil) }
        var changes: [AIService] = []
        strip.onSelect = { changes.append($0) }
        for reduced in [false, true] {
            strip.update(selected: .grok, enabled: true, reduceMotion: reduced, reduceTransparency: reduced)
            changes.removeAll()
            try mouse(.leftMouseDown, at: points[0], in: window)
            #expect(lens.alphaValue == 1 && lens.frame.height > buttons[0].frame.height)
            let glass = try #require(lens.layer)
            let originalSize = glass.bounds.size
            for index in [1, 3, 2] {
                try mouse(.leftMouseDragged, at: points[index], in: window)
                let target = buttons[index].frame.insetBy(dx: -2, dy: -3)
                try await wait(for: 1) {
                    guard let shown = glass.presentation()?.frame else { return false }
                    return abs(shown.minX - target.minX) < 0.01 && abs(shown.maxX - target.maxX) < 0.01 &&
                        shown.minY == target.minY && shown.height == target.height
                }
                #expect(glass.bounds.size == originalSize)
                #expect(glass.animation(forKey: "dragPreview")?.speed == 0)
                #expect(changes.isEmpty)
            }
            try mouse(.leftMouseUp, at: points[2], in: window)
            #expect(changes == [.gemini])
            #expect(glass.animation(forKey: "dragPreview") == nil)
            #expect(lens.frame == buttons[2].frame && lens.alphaValue == 1)
            try mouse(.leftMouseDown, at: points[1], in: window)
            try mouse(.leftMouseUp, at: CGPoint(x: points[1].x, y: -70), in: window)
            #expect(changes == [.gemini])
            #expect(lens.frame == buttons[2].frame)
            try mouse(.leftMouseDown, at: points[1], in: window)
            strip.update(selected: .gemini, enabled: false, reduceMotion: reduced, reduceTransparency: reduced)
            try mouse(.leftMouseUp, at: points[0], in: window)
            #expect(changes == [.gemini] && lens.frame == buttons[2].frame)
        }
        strip.update(selected: .gemini, enabled: true, reduceMotion: false, reduceTransparency: false)
        try mouse(.leftMouseDown, at: points[0], in: window)
        try mouse(.leftMouseDragged, at: points[1], in: window)
        strip.update(selected: .gemini, enabled: false, reduceMotion: true, reduceTransparency: false)
        #expect(lens.layer?.animationKeys()?.isEmpty ?? true)
        #expect(lens.frame == buttons[2].frame)
    }

    @Test func clickAndDragPaneTitles() async throws {
        _ = NSApplication.shared
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = WorkspaceModel(defaults: defaults, temporary: true)
        model.showAll()
        for site in model.order { model.session(site).start(at: nil) }
        defer { for site in model.order { model.session(site).shutDown() } }
        let host = NSHostingView(rootView: PaneGrid(model: model))
        let window = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 1240, height: 840),
                              styleMask: [.titled, .resizable, .nonactivatingPanel], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = host
        window.setFrameOrigin(NSPoint(x: -30000, y: -30000))
        window.alphaValue = 0
        window.orderFront(nil)
        try await Task.sleep(for: .milliseconds(100))
        try await wait {
            host.layoutSubtreeIfNeeded()
            return model.order.allSatisfy { model.session($0).view?.window === window }
        }
        func title(_ site: AIService) throws -> NSPoint {
            let view = try #require(model.session(site).view)
            let frame = view.convert(view.bounds, to: nil)
            return NSPoint(x: frame.midX, y: frame.maxY + 18)
        }
        for site in [AIService.claude, .chatGPT, .gemini, .grok] {
            let point = try title(site)
            try mouse(.leftMouseDown, at: point, in: window)
            try mouse(.leftMouseUp, at: point, in: window)
            try await Task.sleep(for: .milliseconds(40))
            #expect(model.selected == site)
        }
        let pane = model.session(.gemini)
        let web = try #require(pane.view)
        web.loadHTMLString("""
            <title>Loaded</title>
            <button data-test-id="side-nav-menu-button" onclick="document.title='Opened'">Menu</button>
            """, baseURL: pane.service.home)
        try await wait { pane.canToggleSidebar && pane.title == "Loaded" }
        let toggle = NSPoint(x: web.convert(web.bounds, to: nil).minX + 25, y: try title(.gemini).y)
        try mouse(.leftMouseDown, at: toggle, in: window)
        try await Task.sleep(for: .milliseconds(35))
        try mouse(.leftMouseUp, at: toggle, in: window)
        try await wait { pane.title == "Opened" }
        #expect(model.selected == .gemini)
        // Hit the padding on both sides of the glyph, including on an inactive pane.
        for (offset, target) in [(6.0,"Left"),(45.0,"Right")] {
            model.activate(.claude)
            _ = try await web.evaluateJavaScript("document.querySelector('button').onclick=()=>document.title='\(target)';void 0")
            let edge = NSPoint(x: web.convert(web.bounds, to: nil).minX + offset, y: toggle.y)
            try mouse(.leftMouseDown, at: edge, in: window)
            try mouse(.leftMouseUp, at: edge, in: window)
            try await wait { web.title == target }
            #expect(model.selected == .gemini)
        }
        let start = try title(.chatGPT)
        let end = try title(.gemini)
        try mouse(.leftMouseDown, at: start, in: window)
        try await Task.sleep(for: .milliseconds(40))
        try mouse(.leftMouseDragged, at: CGPoint(x: start.x - 16, y: start.y - 6), in: window)
        try await Task.sleep(for: .milliseconds(40))
        try mouse(.leftMouseDragged, at: end, in: window)
        try await Task.sleep(for: .milliseconds(40))
        try mouse(.leftMouseUp, at: end, in: window)
        try await Task.sleep(for: .milliseconds(250))
        #expect(model.selected == .chatGPT)
        #expect(model.order == [.grok, .gemini, .chatGPT, .claude])
        #expect(WorkspaceModel(defaults: defaults, temporary: true).order == model.order)
        #expect(model.order.allSatisfy { model.session($0).view?.window === window })
        let normal = web.frame.size
        for expand in [true, false] {
            model.toggleExpand(.gemini)
            let target = expand ? host.bounds.size : normal
            var widths = Set<CGFloat>()
            try await wait {
                host.layoutSubtreeIfNeeded()
                widths.insert(web.frame.width)
                return web.frame.size == target
            }
            print("Pane expand", expand, "widths sampled", widths.count)
            #expect(pane.view === web && web.window === window)
            if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
               window.isVisible, window.alphaValue > 0.01 {
                #expect(widths.contains { $0 > normal.width && $0 < host.bounds.width })
            }
        }
    }
}

extension WorkspaceTests {
    // Offscreen WebKit suspends its display clock. Seek the actual transition
    // and finish it explicitly so both intermediate and final geometry are tested.
    private func sampleSlide(_ web: WKWebView, edge: String, from: Int, to: Int) async throws {
        let half = try await web.evaluateJavaScript("""
            (() => {
                // Freeze the group before seeking. Reading timing between seeks
                // can let WebKit finish another element's reverse transition.
                const transitions = document.getAnimations().filter(a => a instanceof CSSTransition &&
                    a.effect.target.matches('[data-riai-fold],[data-riai-fold-content],[data-riai-drawer]'));
                const times = transitions.map(a => a.effect.getTiming().duration / 2);
                transitions.forEach(a => a.pause());
                transitions.forEach((a, i) => { a.currentTime = times[i] });
                return [\(edge), matchMedia('(prefers-reduced-motion:reduce)').matches ? 1 : 0];
            })()
            """) as? [Double]
        let values = try #require(half)
        if values[1] == 0 {
            #expect(values[0] > Double(min(from, to)) && values[0] < Double(max(from, to)))
        }
        let final = try await web.evaluateJavaScript("""
            document.getAnimations().forEach(a => { if(a instanceof CSSTransition) a.finish() });
            \(edge)
            """) as? Int
        #expect(final == to)
    }

    @Test func staticSidebarFoldsAndReturnsWithoutReplacingContent() async throws {
        _ = NSApplication.shared
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let pane = BrowserSession(service: .gemini, dataStore: .nonPersistent(), defaults: defaults)
        pane.start(at: nil)
        defer { pane.shutDown() }
        let web = try #require(pane.view)
        web.frame = NSRect(x: 0, y: 0, width: 1240, height: 740)
        web.loadHTMLString("""
            <title>Wide</title>
            <style>body{margin:0;display:flex}bard-sidenav{width:280px;height:100vh}main{flex:1}</style>
            <bard-sidenav>Navigation</bard-sidenav><main><textarea>My draft</textarea></main>
            <script>window.rail = document.querySelector('bard-sidenav')</script>
            """, baseURL: pane.service.home)
        try await wait { pane.canToggleSidebar && web.title == "Wide" }
        let width = "document.querySelector('main').offsetWidth"
        #expect((try await web.evaluateJavaScript(width)) as? Int == 960)
        pane.toggleSidebar()
        try await sampleSlide(web, edge: width, from: 960, to: 1240)
        pane.toggleSidebar()
        try await sampleSlide(web, edge: width, from: 1240, to: 960)
        // Reverse a running transition rather than waiting for its end.
        pane.toggleSidebar()
        let midpoint = try await web.evaluateJavaScript("""
            window.rail.getBoundingClientRect();
            for (const animation of window.rail.getAnimations()) {
                animation.pause();
                animation.currentTime = animation.effect.getTiming().duration / 2;
            }
            \(width)
            """)
        let partial = try #require(midpoint as? Int)
        pane.toggleSidebar()
        try await sampleSlide(web, edge: width, from: partial, to: 960)
        #expect((try await web.evaluateJavaScript("window.rail === document.querySelector('bard-sidenav')")) as? Bool == true)
        #expect((try await web.evaluateJavaScript("document.querySelector('textarea').value")) as? String == "My draft")
    }
}

extension WorkspaceTests {
    @Test func compactChatDrawerYieldsToTheWebsite() async throws {
        _ = NSApplication.shared
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let pane = BrowserSession(service: .chatGPT, dataStore: .nonPersistent(), defaults: defaults)
        pane.start(at: nil)
        defer { pane.shutDown() }
        let web = try #require(pane.view)
        web.frame = NSRect(x: 0, y: 0, width: 575, height: 640)
        web.loadHTMLString("""
            <title>Compact</title>
            <style>aside{position:fixed;inset:0 auto 0 0;width:300px;transform:translateX(-100%)}</style>
            <header><button disabled aria-controls="ds-sidebar" onclick="document.title='Native'">Toggle</button></header>
            <aside id="ds-sidebar"><a href="/">New</a></aside><main>Page</main>
            """, baseURL: pane.service.home)
        try await wait { pane.canToggleSidebar && web.title == "Compact" }
        let edge = "document.querySelector('aside').getBoundingClientRect().right"
        #expect((try await web.evaluateJavaScript(edge)) as? Int == 0)
        pane.toggleSidebar()
        try await sampleSlide(web, edge: edge, from: 0, to: 300)
        #expect((try await web.evaluateJavaScript("document.querySelector('button').disabled")) as? Bool == true)
        _ = try await web.evaluateJavaScript("document.querySelector('main').click()")
        try await sampleSlide(web, edge: edge, from: 300, to: 0)
        pane.toggleSidebar()
        try await sampleSlide(web, edge: edge, from: 0, to: 300)
        _ = try await web.evaluateJavaScript("document.querySelector('button').disabled = false")
        #expect((try await web.evaluateJavaScript(edge)) as? Int == 0)
        pane.toggleSidebar()
        try await wait { web.title == "Native" }
    }
}

extension WorkspaceTests {
    @Test func selectionSlidesUnderFixedReadableButtons() async throws {
        _ = NSApplication.shared
        let strip = ServiceSwitcher.Strip()
        strip.frame.size = strip.intrinsicContentSize
        let window = NSPanel(contentRect: strip.bounds, styleMask: [.titled, .nonactivatingPanel],
                             backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.alphaValue = 0
        window.setFrameOrigin(NSPoint(x: -30000, y: -30000))
        window.contentView = strip
        window.appearance = NSAppearance(named: .aqua)
        window.orderFront(nil)
        strip.update(selected: .grok, enabled: true, reduceMotion: false, reduceTransparency: false)
        strip.layoutSubtreeIfNeeded()
        let buttons = strip.subviews.compactMap { $0 as? NSButton }.sorted { $0.frame.minX < $1.frame.minX }
        let frames = buttons.map(\.frame)
        try #require(buttons.map(\.title) == AIService.defaultCases.map(\.rawValue))
        let indicator = try #require(strip.subviews.first)
        #expect(indicator.frame == frames[0])
        #expect(!buttons.contains { $0 === indicator })
        try await Task.sleep(for: .milliseconds(75))
        let glassLayer = try #require(indicator.layer)
        for button in buttons {
            let foreground = try #require(button.layer)
            #expect(foreground.zPosition > glassLayer.zPosition)
        }
        CATransaction.begin()
        CATransaction.setAnimationDuration(0)
        strip.update(selected: .claude, enabled: true, reduceMotion: false, reduceTransparency: false)
        CATransaction.commit()
        try await wait(for: 1) {
            guard let x = indicator.layer?.presentation()?.frame.minX else { return false }
            return x > frames[0].minX && x < frames[3].minX
        }
        let container = try #require(indicator as? NSGlassEffectContainerView)
        let glass = try #require(container.contentView as? NSGlassEffectView)
        #expect(buttons.allSatisfy { $0.superview === strip })
        #expect(glass.frame == container.bounds)
        #expect(indicator.layer?.animation(forKey: "position") is CABasicAnimation)
        #expect(indicator.layer?.animation(forKey: "bounds") is CABasicAnimation)
        // Reverse before the first transition finishes.
        strip.update(selected: .chatGPT, enabled: true, reduceMotion: false, reduceTransparency: false)
        try await wait(for: 1) {
            guard let frame = indicator.layer?.presentation()?.frame else { return false }
            return abs(frame.minX - frames[1].minX) < 0.5 && abs(frame.width - frames[1].width) < 0.5
        }
        #expect(buttons.map(\.frame) == frames)
        #expect(strip.hitTest(NSPoint(x: frames[1].midX, y: frames[1].midY)) === buttons[1])
        // Native glass samples the window appearance. Check the composited
        // label against its own background in both system appearances.
        for (index, service) in AIService.defaultCases.enumerated() {
            strip.update(selected: service, enabled: true, reduceMotion: false, reduceTransparency: false)
            // An offscreen panel can retain completed CA keys. Check the rendered edges.
            try await wait(for: 1) {
                guard let frame = glassLayer.presentation()?.frame else { return false }
                return abs(frame.minX - frames[index].minX) < 0.5 && abs(frame.maxX - frames[index].maxX) < 0.5
            }
            buttons[index].highlight(service == .gemini)
            defer { buttons[index].highlight(false) }
            for dark in [false, true] {
                window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                try await Task.sleep(for: .milliseconds(100))
                let bitmap = try #require(strip.bitmapImageRepForCachingDisplay(in: strip.bounds))
                strip.cacheDisplay(in: strip.bounds, to: bitmap)
                let scale = CGFloat(bitmap.pixelsWide) / strip.bounds.width
                let rect = frames[index]
                let sample = try #require(bitmap.colorAt(x: Int((rect.minX + 6) * scale),
                                                         y: Int(rect.midY * scale))?.usingColorSpace(.sRGB))
                let text = rect.insetBy(dx: 9, dy: 7)
                var contrastingPixels = 0
                for y in Int(text.minY * scale)..<Int(text.maxY * scale) {
                    for x in Int(text.minX * scale)..<Int(text.maxX * scale) {
                        guard let pixel = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                        let background = sample.alphaComponent * sample.brightnessComponent +
                            (1 - sample.alphaComponent) * (dark ? 0 : 1)
                        let delta = (pixel.brightnessComponent - background) * (dark ? 1 : -1)
                        if pixel.alphaComponent > 0.8 && delta > 0.45 { contrastingPixels += 1 }
                    }
                }
                #expect(contrastingPixels > 20)
            }
        }
        strip.update(selected: .gemini, enabled: true, reduceMotion: true, reduceTransparency: true)
        #expect(indicator.frame == frames[2])
        #expect(glass.tintColor == .controlBackgroundColor)
        #expect(indicator.layer?.animationKeys()?.isEmpty ?? true)
    }
}

extension WorkspaceTests {
    @Test func chatGPTDoesNotPaintInsideCompositeRows() async throws {
        _ = NSApplication.shared
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let pane = BrowserSession(service: .chatGPT, dataStore: .nonPersistent(), defaults: defaults)
        pane.start(at: nil)
        defer { pane.shutDown() }
        let web = try #require(pane.view)
        web.frame = NSRect(x: 0, y: 0, width: 1080, height: 720)
        web.loadHTMLString("""
            <title>Composite</title>
            <style>
            .row {display:flex;width:240px;background:rgb(238,238,238);border-radius:12px}
            .row a,.row button,.row [role=button] {background:transparent;border-radius:0}
            </style>
            <aside id="ds-sidebar"><nav>
              <div class="row" data-active="true"><a aria-current="page" href="/c/12345678">Learning</a>
              <button id="pin" onclick="document.title='Pin'">Pin</button>
              <button id="more" onclick="document.title='More'">More</button></div>
              <div class="row" role="button" aria-selected="true"><div role="button" data-active="true">Model</div></div>
            </nav></aside>
            <div role="menu"><div class="row" role="menuitem" data-highlighted>
              <button aria-selected="true">Model</button></div></div>
            """, baseURL: AIService.chatGPT.home)
        try await wait { !web.isLoading && web.title == "Composite" }
        let result = try await web.evaluateJavaScript("""
            [...document.querySelectorAll('.row')].every(row =>
                getComputedStyle(row).backgroundColor === 'rgb(238, 238, 238)' &&
                [...row.children].every(item => getComputedStyle(item).backgroundColor === 'rgba(0, 0, 0, 0)')) &&
            getComputedStyle(document.querySelector('[role=menu]')).boxShadow !== 'none' &&
            getComputedStyle(document.querySelector('aside'), '::before').backgroundImage !== 'none'
            """)
        #expect(result as? Bool == true)
        for id in ["pin", "more"] {
            _ = try await web.evaluateJavaScript("document.getElementById('\(id)').click()")
            try await wait { web.title == id.capitalized }
        }
    }

    @Test func chatGPTTitleAndClosingPopupLeaveOtherControlsIntact() async throws {
        _ = NSApplication.shared
        let pane = BrowserSession(service: .chatGPT, dataStore: .nonPersistent())
        pane.start(at: nil)
        defer { pane.shutDown() }
        let web = try #require(pane.view)
        web.frame = NSRect(x: 0, y: 0, width: 900, height: 640)
        web.loadHTMLString("""
            <title>Controls</title>
            <header><button id=duplicate aria-haspopup=menu><span data-testid=conversation-title>Title</span></button>
            <button id=model aria-haspopup=menu>Model</button><button id=share>Share</button></header>
            <article><header><span id=quote data-testid=conversation-title>Quote</span></header></article>
            <div data-base-ui-portal id=portal><div id=positioner>
              <div id=popup role=menu data-side=bottom data-base-ui-focusable>
                <button role=menuitem>Action</button>
              </div>
            </div></div>
            <div data-base-ui-portal><div role=menu id=otherMenu><button role=menuitem>Action</button></div></div>
            """, baseURL: AIService.chatGPT.home)
        try await wait { !web.isLoading && web.title == "Controls" }
        let result = try await web.evaluateJavaScript("""
            (() => {
                const glass = (node = popup) => getComputedStyle(node).boxShadow !== 'none';
                if (duplicate.offsetWidth || !model.offsetWidth || !share.offsetWidth || !quote.offsetWidth) return false;
                if (!glass() || !glass(otherMenu)) return false;
                for (const target of [popup, positioner, portal]) {
                    for (const attr of ['data-ending-style','data-closed','data-state']) {
                        target.setAttribute(attr, 'closed');
                        const style = getComputedStyle(popup);
                        if (glass() || style.backdropFilter !== 'none' || style.backgroundImage !== 'none') return false;
                        if (!glass(otherMenu)) return false;
                        target.removeAttribute(attr);
                        if (!glass()) return false;
                    }
                }
                popup.replaceChildren();
                return !glass();
            })()
            """)
        #expect(result as? Bool == true)
    }

    @Test func popupGlassStaysOffPositioningContainers() async throws {
        _ = NSApplication.shared
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        for service in AIService.allCases {
            let pane = BrowserSession(service: service, dataStore: .nonPersistent(), defaults: defaults)
            pane.start(at: nil)
            defer { pane.shutDown() }
            let web = try #require(pane.view)
            web.frame = NSRect(x: 0, y: 0, width: 1200, height: 800)
            web.loadHTMLString("""
                <title>Menu</title>
                <style>
                .wrap {position:fixed; inset:120px 0 0 280px; margin:0; padding:0; width:auto; height:auto;
                       background:transparent; border:none;box-shadow:none;backdrop-filter:none}
                [role=menu]{width:255px;height:132px}
                </style>
                <div class="wrap cdk-overlay-connected-position-bounding-box" popover="manual">
                  <div class="cdk-overlay-pane"><div role="menu"><button role="menuitem">More</button></div></div>
                </div>
                <div class="wrap" popover="manual"><div role="menu">Actions</div></div>
                <script>for (const e of document.querySelectorAll('[popover]')) e.showPopover()</script>
                """, baseURL: service.home)
            try await wait { !web.isLoading && web.title == "Menu" }
            let result = try await web.evaluateJavaScript("""
                [...document.querySelectorAll('.wrap')].every(el =>
                    getComputedStyle(el).backdropFilter === 'none' && getComputedStyle(el).boxShadow === 'none' &&
                    getComputedStyle(el).backgroundColor === 'rgba(0, 0, 0, 0)') &&
                [...document.querySelectorAll('[role=menu]')].every(el =>
                    getComputedStyle(el).boxShadow !== 'none' && el.offsetWidth === 255 && el.offsetHeight === 132)
                """)
            #expect(result as? Bool == true, "Extra glass on \(service.rawValue)")
        }
    }
}

extension WorkspaceTests {
    @Test func staggeredStartupReusesHiddenPages() async throws {
        _ = NSApplication.shared
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = WorkspaceModel(defaults: defaults, temporary: true)
        defer { for site in AIService.allCases { model.session(site).shutDown() } }
        var starts: [AIService] = []
        var times: [ContinuousClock.Instant] = []
        await model.startPages { pane in
            starts.append(pane.service)
            times.append(.now)
            pane.start(at: nil)
            if pane.service == .grok { pane.view?.setFrameSize(CGSize(width: 1100, height: 650)) }
            pane.view?.loadHTMLString("<title>Ready</title><textarea>draft</textarea>", baseURL: pane.service.home)
        }
        #expect(starts == AIService.defaultCases)
        for (a, b) in zip(times, times.dropFirst()) { #expect(a.duration(to: b) >= .seconds(1)) }
        #expect(model.visible == [.grok] && model.selected == .grok)
        try await wait { starts.allSatisfy { model.session($0).view?.title == "Ready" } }
        let host = BrowserSurface.Host(frame: CGRect(x: 0, y: 0, width: 1100, height: 650))
        for site in starts.dropFirst() {
            let web = try #require(model.session(site).view)
            #expect(web.isHidden && web.window == nil && web.frame.size == host.bounds.size)
            model.select(site)
            host.show(model.active.view, service: site, animate: false)
            #expect(model.active.view === web && !web.isHidden)
            #expect(try await web.evaluateJavaScript("document.querySelector('textarea').value") as? String == "draft")
        }
        await model.startPages { _ in Issue.record("Repeated startup loaded an existing page") }
    }

    @Test func startupPrioritizesSplitsAndSkipsManualSelections() async throws {
        _ = NSApplication.shared
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = WorkspaceModel(defaults: defaults, temporary: true)
        defer { for site in AIService.allCases { model.session(site).shutDown() } }
        model.add(.claude)
        var starts: [AIService] = []
        let queue = Task {
            await model.startPages { pane in
                starts.append(pane.service)
                pane.start(at: nil)
            }
        }
        defer { queue.cancel() }
        try await wait { starts.count >= 2 }
        #expect(starts == [.claude, .grok])
        model.select(.chatGPT)
        model.active.start(at: nil)
        let manual = try #require(model.active.view)
        await queue.value
        #expect(starts == [.claude, .grok, .gemini])
        #expect(model.active.view === manual && !manual.isHidden)
        model.session(.gemini).shutDown()
        let cancelled = Task { await model.startPages { $0.start(at: nil) } }
        await Task.yield()
        cancelled.cancel()
        await cancelled.value
        #expect(model.session(.gemini).view == nil)
    }

    @Test func clearingInvalidatesStartupQueue() async throws {
        _ = NSApplication.shared
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = WorkspaceModel(defaults: defaults, temporary: true)
        defer { for site in AIService.allCases { model.session(site).shutDown() } }
        let queue = Task { await model.startPages { $0.start(at: nil) } }
        defer { queue.cancel() }
        try await wait { model.active.view != nil }
        model.active.beginClearing()
        await model.active.removeWebsiteData()
        model.active.start(at: nil)
        await queue.value
        #expect(AIService.defaultCases.dropFirst().allSatisfy { model.session($0).view == nil })
    }

    @Test func foregroundLoadsOnlyVisiblePagesOnce() async throws {
        _ = NSApplication.shared
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = WorkspaceModel(defaults: defaults, temporary: true)
        defer { for site in AIService.allCases { model.session(site).shutDown() } }
        var starts: [AIService] = []
        func load(_ pane: BrowserSession) {
            starts.append(pane.service)
            pane.start(at: nil)
        }
        let cancelled = Task { model.startVisiblePages(load: load) }
        cancelled.cancel()
        await cancelled.value
        #expect(starts.isEmpty)
        model.startVisiblePages(load: load)
        #expect(starts == [.grok])
        #expect(AIService.defaultCases.dropFirst().allSatisfy { model.session($0).view == nil })
        let original = try #require(model.active.view)
        model.select(.chatGPT)
        model.startVisiblePages(load: load)
        model.select(.grok)
        model.startVisiblePages(load: load)
        #expect(starts == [.grok, .chatGPT])
        #expect(model.active.view === original)
        model.showAll()
        model.startVisiblePages(load: load)
        model.startVisiblePages(load: load)
        #expect(starts == AIService.defaultCases)
    }

    @Test func startupRestoresSplitsAndDefersCoveredPanes() throws {
        _ = NSApplication.shared
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let saved = WorkspaceModel(defaults: defaults, temporary: true)
        saved.add(.claude)
        for expanded in [false, true] {
            if expanded { saved.toggleExpand(.claude) }
            let model = WorkspaceModel(defaults: defaults, temporary: true)
            defer { for site in AIService.allCases { model.session(site).shutDown() } }
            var starts: [AIService] = []
            func load(_ pane: BrowserSession) {
                starts.append(pane.service)
                pane.start(at: nil)
            }
            model.startVisiblePages(load: load)
            #expect(starts == (expanded ? [.claude] : [.claude, .grok]))
            let original = try #require(model.active.view)
            if expanded { model.toggleExpand(.claude) }
            model.startVisiblePages(load: load)
            #expect(starts == [.claude, .grok])
            #expect(model.active.view === original)
            #expect(model.session(.chatGPT).view == nil && model.session(.gemini).view == nil)
        }
    }

    @Test func hiddenPagesDetachAfterGraceAndKeepDrafts() async throws {
        _ = NSApplication.shared
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = WorkspaceModel(defaults: defaults, temporary: true, suspensionDelay: .milliseconds(200))
        defer { for site in AIService.allCases { model.session(site).shutDown() } }
        let host = BrowserSurface.Host(frame: CGRect(x: 0, y: 0, width: 1100, height: 650))
        model.add(.claude)
        model.startVisiblePages { pane in
            pane.start(at: nil)
            pane.view?.loadHTMLString("<title>Ready</title><textarea></textarea>", baseURL: pane.service.home)
        }
        let grok = try #require(model.session(.grok).view)
        let claude = try #require(model.session(.claude).view)
        try await wait { grok.title == "Ready" && claude.title == "Ready" && !grok.isLoading && !claude.isLoading }
        _ = try await grok.evaluateJavaScript("document.querySelector('textarea').value = 'draft'")
        model.select(.grok)
        host.show(grok, service: .grok, animate: false)
        model.select(.claude)
        host.show(claude, service: .claude, animate: false)
        #expect(grok.superview === host && grok.isHidden)
        model.resetWorkspace()
        host.show(grok, service: .grok, animate: false)
        try await wait { claude.superview == nil }
        #expect(grok.superview === host && !grok.isHidden)
        model.select(.claude)
        host.show(claude, service: .claude, animate: false)
        try await wait { grok.superview == nil }
        #expect(!claude.isHidden && claude.superview === host)
        model.select(.grok)
        host.show(model.active.view, service: .grok, animate: false)
        #expect(model.active.view === grok && !grok.isHidden)
        #expect(try await grok.evaluateJavaScript("document.querySelector('textarea').value") as? String == "draft")
    }

    @Test func splitFocusAndClearingRespectPendingSuspension() async throws {
        _ = NSApplication.shared
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = WorkspaceModel(defaults: defaults, temporary: true, suspensionDelay: .milliseconds(150))
        defer { for site in AIService.allCases { model.session(site).shutDown() } }
        model.showAll()
        await model.startPages { $0.start(at: nil) }
        for site in AIService.allCases { model.activate(site) }
        model.toggleExpand(.claude)
        model.toggleExpand(.claude)
        model.remove(.gemini)
        model.remove(.chatGPT)
        let cleared = model.session(.chatGPT)
        let old = try #require(cleared.view)
        cleared.beginClearing()
        await cleared.removeWebsiteData()
        cleared.start(at: nil)
        let replacement = try #require(cleared.view)
        try await wait { model.session(.gemini).view?.isHidden == true }
        #expect(!old.isHidden && !replacement.isHidden && old !== replacement)
        for site in model.visible { #expect(model.session(site).view?.isHidden == false) }
        model.toggleExpand(.grok)
        try await wait { model.session(.claude).view?.isHidden == true }
        #expect(model.active.view?.isHidden == false)
    }

    @Test func expandedPaneReusesHostAndPreparesDetachedPages() async throws {
        _ = NSApplication.shared
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = WorkspaceModel(defaults: defaults, temporary: true)
        let window = NSPanel(contentRect: NSRect(x: -30000, y: -30000, width: 1180, height: 740),
                             styleMask: [.titled, .nonactivatingPanel], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        defer {
            window.close()
            for site in AIService.allCases { model.session(site).shutDown() }
        }
        let host = NSHostingView(rootView: PaneGrid(model: model))
        for site in [AIService.grok, .chatGPT, .claude] {
            let pane = model.session(site)
            pane.start(at: nil)
            let web = try #require(pane.view)
            web.loadHTMLString("<title>Ready</title><textarea>Draft</textarea>", baseURL: site.home)
            try await wait { !web.isLoading && web.title == "Ready" }
        }
        model.add(.chatGPT)
        window.contentView = host
        window.orderFront(nil)
        let left = try #require(model.session(.grok).view)
        let right = try #require(model.session(.chatGPT).view)
        func waitForSplit() async throws {
            try await wait {
                host.layoutSubtreeIfNeeded()
                return [left, right].allSatisfy {
                    $0.window === window && !$0.isHiddenOrHasHiddenAncestor && $0.frame.width == 586
                }
            }
        }
        try await waitForSplit()
        model.toggleExpand(.chatGPT)
        try await wait {
            host.layoutSubtreeIfNeeded()
            return right.frame.width == 1180 && left.window == nil
        }
        let container = try #require(right.superview)
        let parked = try #require(model.session(.claude).view)
        try await wait {
            host.layoutSubtreeIfNeeded()
            return left.frame.size == right.frame.size && parked.frame.size == right.frame.size
        }
        #expect(left.window == nil && parked.window == nil)
        #expect(model.session(.gemini).view == nil)
        model.select(.grok)
        try await wait { host.layoutSubtreeIfNeeded(); return left.window === window && !left.isHiddenOrHasHiddenAncestor }
        #expect(left.superview === container)
        #expect(right.superview === container && right.isHidden)
        #expect(model.order == [.grok] && !model.expanded)
        #expect(try await left.evaluateJavaScript("document.querySelector('textarea').value") as? String == "Draft")
        model.select(.claude)
        try await wait { host.layoutSubtreeIfNeeded(); return parked.window === window && !parked.isHiddenOrHasHiddenAncestor }
        model.select(.grok)
        try await wait { host.layoutSubtreeIfNeeded(); return left.superview === container && !left.isHiddenOrHasHiddenAncestor }
        model.add(.chatGPT)
        try await waitForSplit()
        #expect(parked.window == nil)
        model.toggleExpand(.grok)
        try await wait { host.layoutSubtreeIfNeeded(); return left.frame.width > host.bounds.width / 2 }
        model.toggleExpand(.grok)
        try await waitForSplit()
        try await Task.sleep(for: .milliseconds(350))
        host.layoutSubtreeIfNeeded()
        #expect(left.frame.width == 586 && right.frame.width == 586)
        model.toggleExpand(.grok)
        try await wait { host.layoutSubtreeIfNeeded(); return left.frame.width > 600 }
        model.select(.chatGPT)
        try await wait {
            host.layoutSubtreeIfNeeded()
            return right.window === window && right.frame.width == 1180 && !right.isHiddenOrHasHiddenAncestor
        }
        #expect(left.window == nil || left.isHiddenOrHasHiddenAncestor)
    }

    @Test func warmSinglePageSwitches() async throws {
        _ = NSApplication.shared
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = WorkspaceModel(defaults: defaults, temporary: true)
        let sites = AIService.allCases
        defer { for site in sites { model.session(site).shutDown() } }
        let window = NSPanel(contentRect: NSRect(x: -30000, y: -30000, width: 1180, height: 740),
                             styleMask: [.titled, .nonactivatingPanel], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        defer { window.close() }
        let host = NSHostingView(rootView: PaneGrid(model: model))
        var pages: [AIService: WKWebView] = [:]
        for site in sites {
            let pane = model.session(site)
            #expect(pane.view == nil)
            pane.start(at: nil)
            model.select(site)
            if window.contentView !== host {
                window.contentView = host
                window.orderFront(nil)
            }
            let web = try #require(pane.view)
            pages[site] = web
            web.loadHTMLString("<title>Ready</title><textarea></textarea>", baseURL: site.home)
            try await wait {
                host.layoutSubtreeIfNeeded()
                return web.window === window && !web.isHiddenOrHasHiddenAncestor && !web.isLoading && web.title == "Ready"
            }
            _ = try await web.evaluateJavaScript("document.querySelector('textarea').value = '\(site.rawValue)'")
        }

        let container = try #require(model.active.view?.superview)
        // A burst can complete before SwiftUI runs another layout pass.
        // Every warm selection must already own the single AppKit surface.
        for site in sites + sites.reversed() {
            BrowserSurface.select(site, in: model)
            let next = try #require(pages[site])
            #expect(next.superview === container && !next.isHiddenOrHasHiddenAncestor)
            #expect(pages.values.filter { !$0.isHiddenOrHasHiddenAncestor } == [next])
            #expect((window.firstResponder as? NSView)?.isDescendant(of: next) == true)
        }
        host.layoutSubtreeIfNeeded()
        #expect(model.active.view === pages[.grok])
        BrowserSurface.select(.claude, in: model)
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            try await wait(for: 1) {
                guard let opacity = container.layer?.presentation()?.opacity else { return false }
                return opacity > 0.86 && opacity < 1
            }
            BrowserSurface.select(.chatGPT, in: model)
            try await wait(for: 1) {
                guard let offset = container.layer?.presentation()?.transform.m41 else { return false }
                return offset < 0 && offset > -9
            }
            BrowserSurface.select(.claude, in: model)
            try await wait(for: 1) {
                guard let offset = container.layer?.presentation()?.transform.m41 else { return false }
                return offset > 0 && offset < 9
            }
        }
        var detachments = 0
        var durations: [Double] = []
        for _ in 0..<5 {
            for site in sites {
                let previous = try #require(model.active.view)
                let next = try #require(pages[site])
                let start = CACurrentMediaTime()
                model.select(site)
                host.layoutSubtreeIfNeeded()
                while next.window !== window || next.isHiddenOrHasHiddenAncestor ||
                      (previous.window != nil && !previous.isHiddenOrHasHiddenAncestor) {
                    guard CACurrentMediaTime() - start < 2 else { throw CocoaError(.coderValueNotFound) }
                    try await Task.sleep(for: .milliseconds(1))
                    host.layoutSubtreeIfNeeded()
                }
                durations.append((CACurrentMediaTime() - start) * 1000)
                if previous.window == nil { detachments += 1 }
                #expect(model.active.view === next)
                #expect(next.superview === container)
                if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                    #expect(container.layer?.animation(forKey: "pageChange") != nil)
                }
                #expect(pages.values.filter { $0.window === window && !$0.isHiddenOrHasHiddenAncestor } == [next])
                try await Task.sleep(for: .milliseconds(20))
            }
        }
        print("Single pane switches", durations.count, "detached", detachments,
              "median layout ms", durations.sorted()[durations.count / 2])
        #expect(detachments == 0)
        let front = try #require(model.active.view)
        let background = try #require(pages[.grok])
        let originalSize = background.frame.size
        window.setContentSize(NSSize(width: 910, height: 600))
        try await wait {
            host.layoutSubtreeIfNeeded()
            return front.frame.width == 910
        }
        #expect(background.frame.size == originalSize)
        model.select(.grok)
        try await wait {
            host.layoutSubtreeIfNeeded()
            return background.frame.size == front.frame.size && !background.isHiddenOrHasHiddenAncestor
        }
        try await wait { (window.firstResponder as? NSView)?.isDescendant(of: background) == true }
        model.session(.claude).focus()
        #expect((window.firstResponder as? NSView)?.isDescendant(of: background) == true)
        model.add(.gemini)
        try await wait {
            host.layoutSubtreeIfNeeded()
            return pages[.gemini]?.isHiddenOrHasHiddenAncestor == false &&
                pages[.gemini]?.window === window && background.frame.width < 500 && front.window == nil
        }
        for (site, web) in pages {
            let value = try await web.evaluateJavaScript("document.querySelector('textarea').value")
            #expect(value as? String == site.rawValue)
        }
    }
}

extension WorkspaceTests {
    @Test func oneSurfacePerSidebarAndOneHighlightPerHistoryRow() async throws {
        _ = NSApplication.shared
        for service in [AIService.claude, .chatGPT, .gemini] {
            let config = WKWebViewConfiguration()
            config.websiteDataStore = .nonPersistent()
            let script = WebAppearance.install(for: service, enabled: true, accent: "#ff3388")
            config.userContentController.addUserScript(WKUserScript(source: script, injectionTime: .atDocumentStart,
                                                                    forMainFrameOnly: true, in: .defaultClient))
            let web = WKWebView(frame: NSRect(x: 0, y: 0, width: 570, height: 430), configuration: config)
            web.loadHTMLString("""
                <title>History</title>
                <aside id="ds-sidebar" data-testid="menu-sidebar" data-test-id="side-nav">
                  <nav><div style="background:rgb(221,221,221)">
                    <a href="/chat/demo" aria-current="page" style="background:transparent">Title</a>
                    <button onclick="document.title='Opened'">More</button>
                  </div></nav>
                </aside>
                """, baseURL: service.home)
            try await wait { web.title == "History" && !web.isLoading }
            let ok = try await web.evaluateJavaScript("""
                (() => {
                    const css = s => getComputedStyle(document.querySelector(s));
                    document.querySelector('button').click();
                    return css('aside').backgroundImage !== 'none' &&
                        css('nav').backgroundImage === 'none' && css('nav').boxShadow === 'none' &&
                        css('div').backgroundColor === 'rgb(221, 221, 221)' &&
                        css('a').backgroundColor === 'rgba(0, 0, 0, 0)' &&
                        !css('aside').backgroundColor.includes('rgba');
                })()
                """)
            #expect(ok as? Bool == true, "Nested glass or highlight on \(service.rawValue)")
            try await wait { web.title == "Opened" }
        }
    }

    @Test func chatGPTSidebarResolvesReplacedIconsAndTranslatedControls() async throws {
        _ = NSApplication.shared
        let pane = BrowserSession(service: .chatGPT, dataStore: .nonPersistent())
        pane.start(at: nil)
        defer { pane.shutDown() }
        let web = try #require(pane.view)
        web.frame = NSRect(x: 0, y: 0, width: 540, height: 700)
        web.loadHTMLString("""
            <title>Ready</title>
            <header><button data-testid="open-sidebar-button" onclick="document.title='Wrong'">Open</button></header>
            <aside id="ds-sidebar">
              <button aria-label="Close sidebar" tabindex="-1" onclick="document.title='Wrong'"></button>
              <button id="close" onclick="document.title='Icon'"><svg><use href="#ds-minimize"></use></svg></button>
            </aside>
            <main></main>
            <script>document.querySelector('main').innerHTML =
                '<button aria-label="More"><svg><use href="#other"></use></svg></button>'.repeat(1000)</script>
            """, baseURL: pane.service.home)
        try await wait { pane.canToggleSidebar && web.title == "Ready" && !web.isLoading }
        pane.toggleSidebar()
        try await wait { web.title == "Icon" }
        _ = try await web.evaluateJavaScript("""
            const translated = document.createElement('button');
            translated.title = 'Seitenleiste schließen';
            translated.onclick = () => document.title = 'Translated';
            document.getElementById('close').replaceWith(translated);
            """)
        pane.toggleSidebar()
        try await wait { web.title == "Translated" }
        #expect(try await web.evaluateJavaScript("!document.querySelector('[data-riai-measure]')") as? Bool == true)
    }

    @Test func chatGPTFixedRailRespondsWhileGuestControlsAreDisabled() async throws {
        _ = NSApplication.shared
        let pane = BrowserSession(service: .chatGPT, dataStore: .nonPersistent())
        pane.start(at: nil)
        defer { pane.shutDown() }
        let web = try #require(pane.view)
        web.frame = NSRect(x: 0, y: 0, width: 1280, height: 700)
        web.loadHTMLString("""
            <title>Guest</title><style>
            body{margin:0} #rail{position:fixed;inset:0 auto 0 0;width:260px}
            aside,nav{position:absolute;inset:0} main,header{margin-left:260px;width:1020px}
            footer{position:fixed;left:260px;bottom:0;width:1020px}
            </style>
            <div id="rail">
              <nav data-slot="sidebar-rail"><button disabled aria-controls="ds-sidebar">Open</button></nav>
              <aside id="ds-sidebar"><button disabled aria-controls="ds-sidebar">Close</button>
                <a href="/">Chat</a><button data-mobile-auth-entry-point="sidebar_bottom_unit">Sign in</button>
              </aside>
            </div>
            <header><button disabled aria-controls="ds-sidebar" hidden>Toggle</button></header>
            <main>Page</main><footer><textarea>Draft</textarea></footer>
            """, baseURL: pane.service.home)
        try await wait { pane.canToggleSidebar && web.title == "Guest" && !web.isLoading }
        let x = """
            (() => {
                const edge = document.getElementById('rail').getBoundingClientRect().right;
                return ['header','main','footer'].every(tag =>
                    Math.abs(document.querySelector(tag).getBoundingClientRect().left - edge) < 1) ? edge : -1;
            })()
            """
        for _ in 0..<3 {
            pane.toggleSidebar()
            try await sampleSlide(web, edge: x, from: 260, to: 0)
            #expect(try await web.evaluateJavaScript("document.querySelector('#rail').getBoundingClientRect().right") as? Int == 0)
            pane.toggleSidebar()
            try await sampleSlide(web, edge: x, from: 0, to: 260)
        }
        pane.toggleSidebar()
        try await sampleSlide(web, edge: x, from: 260, to: 0)
        _ = try await web.evaluateJavaScript("""
            const toggle = document.querySelector('aside button');
            toggle.onclick = () => document.title = 'Website';
            toggle.disabled = false
            """)
        #expect(try await web.evaluateJavaScript("!document.querySelector('[data-riai-fold],[data-riai-fold-content]')") as? Bool == true)
        pane.toggleSidebar()
        try await wait { web.title == "Website" }
        #expect(try await web.evaluateJavaScript("document.querySelector('textarea').value") as? String == "Draft")
    }

    @Test func fixedComposerFollowsTheDesktopSidebar() async throws {
        let pane = BrowserSession(service: .chatGPT, dataStore: .nonPersistent())
        pane.start(at: nil)
        defer { pane.shutDown() }
        let web = try #require(pane.view)
        web.frame = NSRect(x: 0, y: 0, width: 1240, height: 740)
        web.loadHTMLString("""
            <title>Desktop</title><style>
            body{margin:0}aside{position:fixed;left:0;top:0;width:260px;height:100vh}
            main,header{margin-left:260px;width:980px} footer{position:fixed;left:260px;width:980px;bottom:0}
            </style><aside id="ds-sidebar">History</aside>
            <header>Title</header><main>Page</main><footer><textarea>Draft</textarea></footer>
            """, baseURL: pane.service.home)
        try await wait { pane.canToggleSidebar && web.title == "Desktop" }
        let x = "document.querySelector('footer').getBoundingClientRect().left"
        pane.toggleSidebar()
        try await sampleSlide(web, edge: x, from: 260, to: 0)
        let widths = try await web.evaluateJavaScript("[...document.querySelectorAll('main,header,footer')].map(e=>e.offsetWidth)")
        #expect(widths as? [Int] == [1240, 1240, 1240])
        pane.toggleSidebar()
        try await sampleSlide(web, edge: x, from: 0, to: 260)
    }
}

extension WorkspaceTests {
    @Test func compactChatDrawerUsesItsOwnCloseButton() async throws {
        _ = NSApplication.shared
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let pane = BrowserSession(service: .chatGPT, dataStore: .nonPersistent(), defaults: defaults)
        pane.start(at: nil)
        defer { pane.shutDown() }
        let web = try #require(pane.view)
        web.frame = NSRect(x: 0, y: 0, width: 530, height: 470)
        web.loadHTMLString("""
            <title>Drawer</title>
            <button aria-controls="ds-sidebar" onclick="document.title='Wrong'">Open</button>
            <button id="backdrop" tabindex="-1" aria-label="关闭边栏"></button>
            <div role="dialog">
              <button id="search" aria-label="搜索聊天" onclick="document.title='Search'">Search</button>
              <button id="close" aria-label="关闭" onclick="document.title='Closed'"><svg></svg></button>
            </div>
            <script>document.querySelector('[role=dialog]').insertAdjacentHTML('afterbegin',
              '<nav><a href="/c/1234">Chat</a></nav>')</script>
            """, baseURL: pane.service.home)
        try await wait { pane.canToggleSidebar && web.title == "Drawer" }
        for enabled in [true, false] {
            pane.usesGlassStyle = enabled
            let correct = try await web.evaluateJavaScript("""
                document.querySelector('#close').offsetWidth === 0 &&
                document.querySelector('#search').offsetWidth > 0 &&
                document.querySelector('#backdrop').offsetWidth > 0
                """)
            #expect(correct as? Bool == true)
            _ = try await web.evaluateJavaScript("document.getElementById('search').click()")
            try await wait { web.title == "Search" }
            pane.toggleSidebar()
            try await wait { web.title == "Closed" }
        }
    }

    @Test func menuBarUsesCharacterTemplate() {
        let mark = MenuBarMark.image
        #expect(mark.isTemplate)
        #expect(mark.size == NSSize(width: 18, height: 18))
        #expect(mark.representations.map(\.pixelsWide).sorted() == [18, 36])
        for case let rep as NSBitmapImageRep in mark.representations {
            let scale = rep.pixelsWide / 18
            func alpha(_ x: Int, _ y: Int) -> CGFloat {
                rep.colorAt(x: x * scale, y: y * scale)?.alphaComponent ?? -1
            }
            #expect(alpha(0, 0) == 0)
            #expect(alpha(9, 6) > 0.9)
            #expect(alpha(5, 11) == 0)
            #expect(alpha(12, 11) == 0)
        }
    }

    @Test func grokCandidateReturnStaysWithIME() async throws {
        _ = NSApplication.shared
        for service in [AIService.grok, .chatGPT] {
            let config = WKWebViewConfiguration()
            config.websiteDataStore = .nonPersistent()
            let script = WebAppearance.install(for: service, enabled: false, accent: "#ff3388")
            config.userContentController.addUserScript(WKUserScript(source: script, injectionTime: .atDocumentStart,
                                                                    forMainFrameOnly: true, in: .defaultClient))
            let web = WKWebView(frame: NSRect(x: 0, y: 0, width: 640, height: 480), configuration: config)
            web.loadHTMLString("""
                <title>Composition</title><main><form><textarea></textarea>
                <div contenteditable=true></div></form></main><aside><textarea></textarea></aside>
                """, baseURL: service.home)
            try await wait { web.title == "Composition" && !web.isLoading }
            let result = try await web.evaluateJavaScript("""
                (() => {
                    let received = 0;
                    window.addEventListener('keydown', () => received++, true);
                    const check = (target, extra, expected) => {
                        const before = received;
                        const key = new KeyboardEvent('keydown', {key:'Enter', code:'Enter',
                            bubbles:true, cancelable:true, ...extra});
                        return target.dispatchEvent(key) && received - before === Number(expected);
                    };
                    const pass = \(service != .grok);
                    return [...document.querySelectorAll('main textarea, [contenteditable]')].every(el =>
                        check(el, {isComposing:true}, pass) &&
                        check(el, {isComposing:false, keyCode:229}, pass) &&
                        check(el, {}, true) && check(el, {shiftKey:true}, true) &&
                        check(el, {key:'a', code:'KeyA', isComposing:true}, true)) &&
                        check(document.querySelector('aside textarea'), {isComposing:true}, true);
                })()
                """)
            #expect(result as? Bool == true)
        }
    }

    @Test func sliderMenusKeepWebsiteHighlight() async throws {
        _ = NSApplication.shared
        for service in AIService.allCases {
            let config = WKWebViewConfiguration()
            config.websiteDataStore = .nonPersistent()
            let script = WebAppearance.install(for: service, enabled: true, accent: "#ff3388")
            config.userContentController.addUserScript(WKUserScript(source: script, injectionTime: .atDocumentStart,
                                                                    forMainFrameOnly: true, in: .defaultClient))
            let web = WKWebView(frame: NSRect(x: 0, y: 0, width: 640, height: 480), configuration: config)
            web.loadHTMLString("""
                <title>Slider</title>
                <div role=menu id=panel><div role=menuitem data-highlighted id=model style="background:#eee">
                  <span>Model</span></div><div><span role=slider></span></div></div>
                <div role=menu><div role=menuitem data-highlighted id=ordinary>Item</div></div>
                """, baseURL: service.home)
            try await wait { web.title == "Slider" && !web.isLoading }
            let result = try await web.evaluateJavaScript("""
                (() => {
                    const bg = el => getComputedStyle(el).backgroundColor;
                    if (bg(model) !== 'rgb(238, 238, 238)' || getComputedStyle(panel).boxShadow === 'none' ||
                        bg(ordinary) === 'rgba(0, 0, 0, 0)') return false;
                    const track = panel.lastElementChild;
                    const matches = color => {
                        model.getAnimations().forEach(animation => animation.finish());
                        return bg(model) === color;
                    };
                    track.replaceChildren();
                    if (!matches(bg(ordinary))) return false;
                    for (const markup of ['<input type=range>', '<span data-slot=slider-track></span>']) {
                        track.innerHTML = markup;
                        if (!matches('rgb(238, 238, 238)')) return false;
                        track.replaceChildren();
                        if (!matches(bg(ordinary))) return false;
                    }
                    return true;
                })()
                """)
            #expect(result as? Bool == true)
        }
    }

    @Test func websiteOwnsControlAndPopupTransitions() async throws {
        _ = NSApplication.shared
        for service in AIService.allCases {
            let config = WKWebViewConfiguration()
            config.websiteDataStore = .nonPersistent()
            let script = WebAppearance.install(for: service, enabled: true, accent: "#ff3388")
            config.userContentController.addUserScript(WKUserScript(source: script, injectionTime: .atDocumentStart,
                                                                    forMainFrameOnly: true, in: .defaultClient))
            let web = WKWebView(frame: NSRect(x: 0, y: 0, width: 1080, height: 740), configuration: config)
            web.loadHTMLString("""
                <title>Ready</title>
                <style>
                #app-sidebar { transition: transform .3s linear }
                button, [role=dialog] { transition: transform .2s ease-in }
                </style>
                <aside id="app-sidebar"><header><button data-icon-button>Action</button></header></aside>
                <div role="dialog"><footer><button>Cancel</button></footer></div>
                <div role="menu"><button role="menuitem">Action</button></div>
                """, baseURL: service.home)
            try await wait { !web.isLoading && web.title == "Ready" }
            let result = try await web.evaluateJavaScript("""
                (() => {
                    const style = query => getComputedStyle(document.querySelector(query));
                    return style('#app-sidebar').transitionTimingFunction === 'linear' &&
                        style('[role=dialog]').transitionTimingFunction === 'ease-in' &&
                        style('footer button').transitionProperty === 'transform' &&
                        style('[role=menu]').transitionDuration === '0s' &&
                        style('[role=menu]').boxShadow !== 'none' &&
                        style('[role=dialog]').boxShadow !== 'none';
                })()
                """)
            #expect(result as? Bool == true, "Unexpected transition on \(service.rawValue)")
        }
    }

    @Test func webGlassReachesActualControlsAndOnlyTheInnerDialog() async throws {
        _ = NSApplication.shared
        let actions: [(AIService, String)] = [
            (.chatGPT, "<nav data-slot=sidebar-rail><a id=action data-octane-navigation-item=new_chat>New</a></nav>"),
            (.gemini, "<button id=action data-test-id=bard-mode-menu-button>Mode</button>"),
            (.claude, "<nav data-testid=menu-sidebar><a id=action href=/new>New</a></nav>")
        ]
        for (service, markup) in actions {
            let config = WKWebViewConfiguration()
            config.websiteDataStore = .nonPersistent()
            let script = WebAppearance.install(for: service, enabled: true, accent: "#ff3388")
            config.userContentController.addUserScript(WKUserScript(source: script, injectionTime: .atDocumentStart,
                                                                    forMainFrameOnly: true, in: .defaultClient))
            let web = WKWebView(frame: NSRect(x: 0, y: 0, width: 1140, height: 740), configuration: config)
            web.loadHTMLString("""
                <title>Materials</title>
                <div role=menu><div role=menuitem data-highlighted id=track><input type=range></div></div>
                <nav data-testid=menu-sidebar><a href=/new id=brand><svg></svg></a></nav>
                <header><button id=temp>Temporary chat</button></header>
                <script>document.querySelector('header').insertAdjacentHTML('afterbegin',
                    '<button id="getApp"><span>取得應用程式</span></button>')</script>
                <main><a id=article>取得應用程式</a></main>
                <style>button{box-shadow:none}</style>
                \(markup)
                <div role=dialog id=wrapper><div class=mat-mdc-dialog-surface id=panel>
                  <footer><button id=cancel>Cancel</button><button id=danger data-variant=destructive>Delete</button></footer>
                </div></div>
                <div data-slot=dropdown-menu-content id=popup></div>
                <main><button id=inline>Example</button></main>
                """, baseURL: service.home)
            try await wait { !web.isLoading && web.title == "Materials" }
            let ok = try await web.evaluateJavaScript("""
                (() => {
                    const shadow = id => getComputedStyle(document.getElementById(id)).boxShadow !== 'none';
                    const visible = id => document.getElementById(id).getClientRects().length > 0;
                    const track = document.getElementById('track');
                    return visible('temp') && visible('article') && visible('getApp') === \(service != .gemini) &&
                        (\(service != .chatGPT) || (getComputedStyle(track).backgroundColor === 'rgba(0, 0, 0, 0)' &&
                            getComputedStyle(track.firstChild).accentColor !== 'rgb(255, 51, 136)')) &&
                        !shadow('brand') && ['action','panel','popup','cancel'].every(shadow) &&
                        !['inline','wrapper','danger'].some(shadow);
                })()
                """)
            #expect(ok as? Bool == true, "Incorrect glass on \(service.rawValue)")
            if service == .gemini {
                _ = try await web.evaluateJavaScript("""
                    document.querySelector('header').outerHTML =
                        '<div><header><button id="late"><span>Get the app</span></button></header></div>';
                    document.querySelector('main').innerHTML =
                        '<model-response><header><button id="quote">Get the app</button></header></model-response>'
                    """)
                #expect(try await web.evaluateJavaScript("late.offsetWidth === 0 && quote.offsetWidth > 0") as? Bool == true)
                _ = try await web.evaluateJavaScript("late.querySelector('span').textContent = 'Changed'")
                #expect(try await web.evaluateJavaScript("late.offsetWidth > 0") as? Bool == true)
            }
        }
    }
}

extension WorkspaceTests {
    @Test func conversationTitleCentersBetweenVisibleToolbarGroups() async throws {
        _ = NSApplication.shared
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = WorkspaceModel(defaults: defaults, temporary: true)
        let window = NSWindow(contentViewController: NSHostingController(rootView: Workspace(model: model)))
        window.styleMask = [.titled, .resizable, .closable, .miniaturizable, .fullSizeContentView]
        window.toolbarStyle = .unified
        window.isReleasedWhenClosed = false
        window.setFrameOrigin(NSPoint(x: -30000, y: -30000))
        window.alphaValue = 0
        defer {
            window.close()
            for service in AIService.allCases { model.session(service).shutDown() }
        }
        let title = String(repeating: "长标题 ABC ", count: 12)
        for site in AIService.defaultCases {
            let session = model.session(site)
            session.start(at: nil)
            let web = try #require(session.view)
            web.loadHTMLString("<title>\(site.rawValue)</title>", baseURL: site.home)
        }
        window.orderFront(nil)
        for site in AIService.defaultCases {
            model.select(site)
            let web = try #require(model.active.view)
            try await wait { !web.isLoading && model.active.shareableURL != nil }
            try await Task.sleep(for: .milliseconds(100))
            let bar = try #require(window.toolbar)
            #expect(bar.visibleItems?.count == bar.items.count)
            #expect(!bar.items.contains { $0.itemIdentifier.rawValue == TitleBarDoubleClick.titleItemID })
            _ = try await web.evaluateJavaScript("document.title = '\(title)'")
            try await wait { model.active.title.hasPrefix("长标题") }
            for width in [1400, 1000, 999, 810, 1260] {
                if width == 1260 {
                    _ = try await web.evaluateJavaScript("document.title = 'Short'")
                    try await wait { model.active.title == "Short" }
                }
                window.setContentSize(NSSize(width: width, height: 600))
                try await Task.sleep(for: .milliseconds(100))
                let toolbar = try #require(window.toolbar)
                let items = try #require(toolbar.visibleItems)
                #expect(items.count == toolbar.items.count)
                let frames = items.compactMap { item -> CGRect? in
                    guard let view = item.view else { return nil }
                    return view.convert(view.bounds, to: nil)
                }.sorted { $0.minX < $1.minX }
                let titleItem = try #require(items.first { $0.itemIdentifier.rawValue == TitleBarDoubleClick.titleItemID })
                let view = try #require(titleItem.view)
                let frame = view.convert(view.bounds, to: nil)
                let left = try #require(frames.last { $0.maxX <= frame.minX })
                let right = try #require(frames.first { $0.minX >= frame.maxX })
                #expect(frames.filter { $0.minX >= frame.maxX }.count == 5)
                #expect(abs(frame.midX - (left.maxX + right.minX) / 2) <= 1)
                #expect(abs(left.width - ServiceSwitcher.Strip.size(compact: width < 1000).width) <= 1)
                #expect(frame.width > 44 && frame.width <= 405)
                if width == 1260 { #expect(frame.width < 150) }
            }
        }
        // Directly exercise the title-bar event filter on an unordered window.
        window.orderOut(nil)
        window.center()
        let receiver = TitleBarDoubleClick.Receiver()
        window.contentView?.addSubview(receiver)
        func doubleClick(_ view: NSView) throws -> Bool {
            let rect = view.convert(view.bounds, to: nil)
            let event = try #require(NSEvent.mouseEvent(with: .leftMouseDown,
                location: NSPoint(x: rect.midX, y: rect.midY), modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 2, pressure: 1))
            return receiver.handle(event)
        }
        let visible = try #require(window.toolbar?.visibleItems)
        let label = try #require(visible.first { $0.itemIdentifier.rawValue == TitleBarDoubleClick.titleItemID }?.view)
        let layoutButton = try #require(visible.last?.view)
        #expect(try !doubleClick(layoutButton))
        #expect(try doubleClick(label))
    }

    @Test func compactPickerKeepsVisibleMarksAndAccessibleNames() async throws {
        _ = NSApplication.shared
        let strip = ServiceSwitcher.Strip()
        strip.frame.size = strip.intrinsicContentSize
        let window = NSPanel(contentRect: strip.bounds, styleMask: [.titled, .nonactivatingPanel],
                             backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.alphaValue = 0
        window.contentView = strip
        window.setFrameOrigin(NSPoint(x: -30000, y: -30000))
        window.orderFront(nil)
        let services = AIService.defaultCases
        let buttons = strip.subviews.compactMap { $0 as? NSButton }
        let indicator = try #require(strip.subviews.first)
        var choices: [AIService] = []
        strip.onSelect = { choices.append($0) }
        func resize(compact: Bool) {
            strip.update(selected: .chatGPT, enabled: true, reduceMotion: true,
                         reduceTransparency: false, compact: compact)
            window.setContentSize(strip.intrinsicContentSize)
            strip.layoutSubtreeIfNeeded()
        }
        resize(compact: false)
        let wide = strip.intrinsicContentSize
        let originalFrames = buttons.map(\.frame)
        try #require(buttons.count == services.count)
        resize(compact: true)
        #expect(strip.intrinsicContentSize.width < wide.width)
        #expect(Set(buttons.map { $0.frame.width }).count == 1)
        for (index, button) in buttons.enumerated() {
            #expect(button.title.isEmpty && button.imagePosition == .imageOnly)
            #expect(button.accessibilityLabel() == services[index].rawValue)
            #expect(button.toolTip?.contains("⌘" + String(index + 1)) == true)
            let mark = try #require(button.image)
            let data = try #require(mark.tiffRepresentation)
            let bitmap = try #require(NSBitmapImageRep(data: data))
            // A valid NSImage can still be nearly blank if an SVG path fails to parse.
            var ink = 0
            for x in 0..<bitmap.pixelsWide {
                for y in 0..<bitmap.pixelsHigh {
                    if (bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.25 { ink += 1 }
                }
            }
            #expect(ink > bitmap.pixelsWide * bitmap.pixelsHigh / 10, "Missing mark for \(services[index])")
        }
        let points = buttons.map { $0.convert(CGPoint(x: $0.bounds.midX, y: $0.bounds.midY), to: nil) }
        try mouse(.leftMouseDown, at: points[1], in: window)
        try mouse(.leftMouseDragged, at: points[3], in: window)
        try mouse(.leftMouseUp, at: points[3], in: window)
        #expect(choices == [.claude] && indicator.frame == buttons[3].frame)
        try mouse(.leftMouseDown, at: points[0], in: window)
        resize(compact: false)
        try mouse(.leftMouseUp, at: points[0], in: window)
        #expect(choices == [.claude] && indicator.frame == buttons[1].frame)
        #expect(buttons.map(\.frame) == originalFrames)
        #expect(buttons.map(\.title) == services.map(\.rawValue))
    }
}

extension WorkspaceTests {
    @Test func rapidResizeAndReparentKeepOnlyTheCurrentHostInControl() async throws {
        _ = NSApplication.shared
        let host = BrowserSurface.Host(frame: CGRect(x: 0, y: 0, width: 980, height: 700))
        host.wantsLayer = true
        let web = WKWebView()
        host.show(web, service: .grok, animate: false)
        host.draggingDivider = true
        for width in 981...1100 {
            let original = web.frame
            host.setFrameSize(CGSize(width: CGFloat(width) - 0.5, height: 700))
            host.setFrameSize(CGSize(width: width, height: 700))
            #expect(web.frame == original)
            host.layoutSubtreeIfNeeded()
            #expect(web.frame == host.bounds)
        }
        host.setFrameSize(CGSize(width: 1120, height: 720))
        host.draggingDivider = false
        #expect(web.frame == host.bounds)
        let other = BrowserSurface.Host(frame: CGRect(x: 0, y: 0, width: 540, height: 470))
        other.show(web, service: .grok, animate: false)
        host.setFrameSize(CGSize(width: 420, height: 370))
        host.show(nil, service: .claude, animate: true)
        #expect(web.frame == other.bounds && !web.isHidden)
        host.show(WKWebView(), service: .claude, animate: true)
        #expect(host.layer?.animation(forKey: "pageChange") != nil)
        host.show(WKWebView(), service: .gemini, animate: false)
        #expect(host.layer?.animation(forKey: "pageChange") == nil)
        host.show(WKWebView(), service: .claude, animate: true)
        host.show(nil, service: .grok, animate: true)
        #expect(host.layer?.animation(forKey: "pageChange") == nil)
    }

    @Test func claudeGlassStaysBehindScrollingHistory() async throws {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let script = WebAppearance.install(for: .claude, enabled: true, accent: "#ee44aa")
        config.userContentController.addUserScript(WKUserScript(source: script, injectionTime: .atDocumentStart,
                                                                forMainFrameOnly: true, in: .defaultClient))
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 1060, height: 680), configuration: config)
        web.loadHTMLString("""
            <title>Scroll</title>
            <aside data-testid="menu-sidebar" style="width:280px;height:640px;overflow-y:auto">
              <header style="position:sticky;top:0">
                <a href="/new" id="wordmark" onclick="event.preventDefault();document.title='Home'">Claude</a>
              </header>
              <nav><a href="/new" id="newChat">New</a><div style="height:1600px"></div></nav>
            </aside>
            """, baseURL: AIService.claude.home)
        try await wait { web.title == "Scroll" && !web.isLoading }
        let checks = try await web.evaluateJavaScript("""
            (() => {
                const panel = document.querySelector('aside');
                const brand = document.getElementById('wordmark');
                panel.scrollTop = 220;
                const css = getComputedStyle(panel);
                const title = getComputedStyle(brand);
                const result = [
                    panel.scrollTop === 220 && css.backgroundImage.includes('gradient')
                      && !css.backgroundAttachment.includes('local') && getComputedStyle(panel,'::before').content === 'none',
                    title.boxShadow === 'none' && title.backgroundColor === 'rgba(0, 0, 0, 0)',
                    getComputedStyle(document.getElementById('newChat')).boxShadow !== 'none'
                ];
                brand.click();
                return result;
            })()
            """)
        #expect(checks as? [Bool] == [true, true, true])
        try await wait { web.title == "Home" }
    }

    @Test func chatGPTComposerEditsAndReplyUpdatesStayLocal() async throws {
        _ = NSApplication.shared
        let css = ##"""
            @layer utilities {
                :is(:where(.group\/home-composer-layout):has(#pending-home-preview:not(:empty)) .group-has-\[\#pending-home-preview\:not\(\:empty\)\]\/home-composer-layout\:invisible) { visibility: hidden }
                :is(.keep, .other) { color: green }
            }
            """##
        for (glass, late) in [(true, false), (false, false), (true, true)] {
            let config = WKWebViewConfiguration()
            config.websiteDataStore = .nonPersistent()
            let script = WebAppearance.install(for: .chatGPT, enabled: glass, accent: "#ff3388")
            config.userContentController.addUserScript(WKUserScript(source: script, injectionTime: .atDocumentStart,
                                                                    forMainFrameOnly: true, in: .defaultClient))
            let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 1080, height: 700), configuration: config)
            web.loadHTMLString("""
                \(late ? "" : "<style id=site>\(css)</style>")
                <div class="group/home-composer-layout">
                    <div id="pending-home-preview"></div>
                    <span id="hint" class="group-has-[#pending-home-preview:not(:empty)]/home-composer-layout:invisible"></span>
                </div>
                <main><div id="history"></div><article id="reply"></article>
                    <form><div id="prompt-textarea" contenteditable="true"><p><br></p></div></form>
                </main><title>Ready</title>
                """, baseURL: AIService.chatGPT.home)
            try await wait { !web.isLoading && web.title == "Ready" }
            if late {
                _ = try await web.callAsyncJavaScript("""
                    const url = URL.createObjectURL(new Blob([css], {type:'text/css'}));
                    const link = document.createElement('link');
                    link.id = 'site';
                    link.rel = 'stylesheet';
                    link.href = url;
                    try {
                        await new Promise((resolve, reject) => {
                            link.onload = () => resolve();
                            link.onerror = () => reject();
                            document.head.append(link);
                        });
                    } finally { URL.revokeObjectURL(url); }
                    """, arguments: ["css": css], in: nil, contentWorld: .page)
            }
            let result = try await web.evaluateJavaScript("""
                (() => {
                    const site = document.querySelector('#site').sheet.cssRules[0].cssRules;
                    if (!site[0].selectorText.startsWith(':where(') || site[1].selectorText !== ':is(.keep, .other)') return [];
                    const preview = document.querySelector('#pending-home-preview');
                    const hidden = () => getComputedStyle(document.querySelector('#hint')).visibility === 'hidden';
                    if (hidden()) return [];
                    preview.textContent = 'x';
                    if (!hidden()) return [];
                    preview.replaceChildren();
                    if (hidden()) return [];
                    const editor = document.querySelector('#prompt-textarea');
                    const reply = document.querySelector('#reply');
                    const log = document.querySelector('#history');
                    const block = '<article><pre>' + '<span>x</span>'.repeat(32) + '</pre></article>';
                    editor.focus();
                    getSelection().collapse(editor.firstChild, 0);
                    let inputs = 0;
                    editor.oninput = () => inputs++;
                    const measure = () => {
                        void log.offsetHeight;
                        const times = [];
                        for (let i = 0; i < 5; i++) {
                            const t = performance.now();
                            document.execCommand('insertText', false, '中');
                            if (editor.textContent !== '中') return -1;
                            document.execCommand('delete');
                            if (editor.textContent !== '') return -1;
                            reply.innerHTML = '<p><strong>' + i + '</strong></p>';
                            void reply.offsetHeight;
                            times.push(performance.now() - t);
                        }
                        return times.sort((a, b) => a - b)[2];
                    };
                    const short = measure();
                    log.innerHTML = block.repeat(200);
                    const long = measure();
                    if (inputs !== 20 || reply.textContent !== '4' || document.activeElement !== editor) return [];
                    return [short, long];
                })()
                """)
            let medians = try #require(result as? [Double])
            try #require(medians.count == 2 && medians.allSatisfy { $0 >= 0 })
            #expect(medians[1] < max(20, medians[0] * 10))

            _ = try await web.evaluateJavaScript("history.pushState({}, '', '/login')")
            _ = try await web.callAsyncJavaScript(WebAppearance.remove(for: .chatGPT), arguments: [:],
                                                   in: nil, contentWorld: .defaultClient)
            let restored = try await web.evaluateJavaScript("""
                document.querySelector('#site').sheet.cssRules[0].cssRules[0].selectorText.startsWith(':is(')
                """)
            #expect(restored as? Bool == true)
        }
    }

    @Test func chatGPTStreamingActionsStayLocalToTheReply() async throws {
        _ = NSApplication.shared
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let script = WebAppearance.install(for: .chatGPT, enabled: true, accent: "#ff3388")
        config.userContentController.addUserScript(WKUserScript(source: script, injectionTime: .atDocumentStart,
                                                                forMainFrameOnly: true, in: .defaultClient))
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 1080, height: 700), configuration: config)
        web.loadHTMLString("""
            <main><div id="history"></div><article><div id="actions"></div></article></main>
            <div role="dialog"><button data-w-component="button">Cancel</button></div>
            <script>
              const block = '<pre><code>' + '<span>x</span>'.repeat(32) + '</code></pre>';
              document.getElementById('history').innerHTML = ('<article>' + block + '</article>').repeat(200);
              document.title = 'Ready';
            </script>
            """, baseURL: AIService.chatGPT.home)
        try await wait { !web.isLoading && web.title == "Ready" }
        let samples = try await web.evaluateJavaScript("""
            (() => {
                const row = document.getElementById('actions');
                const dialog = document.querySelector('[role=dialog]');
                if (getComputedStyle(dialog).boxShadow === 'none') return [];
                // None of these markers in a reply should invalidate the whole
                // history. Compare to an unmarked button on the same page.
                function batch(marker, reuse = false) {
                    const html = '<button ' + marker + '>Copy</button><button>Share</button>';
                    row.innerHTML = html;
                    void row.offsetHeight;
                    const start = performance.now();
                    for (let i = 0; i < 3; i++) {
                        if (!reuse) row.innerHTML = html;
                        else if (i % 2) row.firstChild.setAttribute('data-w-component', 'button');
                        else row.firstChild.removeAttribute('data-w-component');
                        void row.offsetHeight;
                    }
                    return performance.now() - start;
                }
                const markers = ['', 'data-w-component="button"', 'role="slider"', 'data-testid="login-button"'];
                const batches = markers.map(() => []);
                const reused = [];
                for (let i = 0; i < 5; i++) {
                    markers.forEach((marker, j) => batches[j].push(batch(marker)));
                    reused.push(batch('data-w-component="button"', true));
                }
                if (row.children.length !== 2 || getComputedStyle(dialog).boxShadow === 'none') return [];
                return [...batches, reused].map(times => times.sort((a, b) => a - b)[2]);
            })()
            """)
        let medians = try #require(samples as? [Double])
        try #require(medians.count == 5)
        // Allow timer rounding and scheduling noise, but catch repeated full-history restyles.
        for median in medians.dropFirst() {
            #expect(median < max(15, medians[0] * 10))
        }
    }

    @Test func chatGPTAccountAndHistoryKeepSeparateMaterials() async throws {
        _ = NSApplication.shared
        for (width, theme) in [(570, "light"), (570, "dark"), (1080, "light"), (1080, "dark")] {
            let config = WKWebViewConfiguration()
            config.websiteDataStore = .nonPersistent()
            let script = WebAppearance.install(for: .chatGPT, enabled: true, accent: "#ff3388")
            config.userContentController.addUserScript(WKUserScript(source: script, injectionTime: .atDocumentStart,
                                                                    forMainFrameOnly: true, in: .defaultClient))
            let web = WKWebView(frame: CGRect(x: 0, y: 0, width: width, height: 700), configuration: config)
            web.loadHTMLString("""
                <html class="\(theme)"><title>Ready</title><style>
                  button,a { box-shadow:none } button { transition:none !important } .back {background:white}
                </style>
                <aside id=ds-sidebar><nav><a href="/">New</a><a href="/settings">Settings</a></nav>
                  <button data-mobile-auth-entry-point=sidebar_bottom_unit>Login</button></aside>
                <div role=dialog><button data-w-component=button><img alt="">Account</button>
                  <button data-w-component=button aria-label=Close></button>
                  <button data-testid=login-button data-w-component=button>Login</button></div>
                <div role=dialog id=normal><footer><button>Cancel</button></footer></div>
                """, baseURL: AIService.chatGPT.home)
            try await wait { !web.isLoading && web.title == "Ready" }
            let result = try await web.evaluateJavaScript("""
                (() => {
                    const css = s => getComputedStyle(document.querySelector(s));
                    const glass = () => getComputedStyle(document.querySelector('aside'),
                        innerWidth >= 768 ? '::before' : null).backgroundImage.includes('gradient');
                    if (!glass() || css('#normal button').boxShadow === 'none' ||
                        [...document.querySelectorAll('aside a,aside button,[role=dialog]:first-of-type,[data-w-component]')]
                            .some(el => getComputedStyle(el).boxShadow !== 'none')) return false;
                    const picker = document.querySelector('[role=dialog]');
                    const account = picker.firstElementChild;
                    const close = account.nextElementSibling;
                    const plain = () => getComputedStyle(account).boxShadow === 'none' &&
                        getComputedStyle(picker).boxShadow === 'none';
                    const avatar = account.querySelector('img');
                    avatar.remove();
                    if (!plain()) return false;
                    account.prepend(avatar);
                    picker.querySelector('[data-testid="login-button"]').remove();
                    if (!plain()) return false;
                    close.remove();
                    if (getComputedStyle(account).boxShadow === 'none' ||
                        getComputedStyle(picker).boxShadow === 'none') return false;
                    picker.append(close);
                    if (!plain()) return false;
                    account.removeAttribute('data-w-component');
                    if (getComputedStyle(picker).boxShadow === 'none') return false;
                    account.setAttribute('data-w-component', 'button');
                    if (!plain()) return false;
                    picker.remove();
                    const login = document.querySelector('aside button');
                    const styled = () => {
                        document.querySelector('aside a').getAnimations().forEach(a => a.finish());
                        return css('aside a').boxShadow !== 'none';
                    };
                    login.removeAttribute('data-mobile-auth-entry-point');
                    if (!styled()) return false;
                    login.dataset.testid = 'login-button';
                    if (styled()) return false;
                    login.remove();
                    if (!styled()) return false;
                    document.querySelector('aside').innerHTML =
                        '<div class=back><div class=back><nav><div class="back overflow-y-auto">' +
                        '<div id=row style="background:rgb(20, 30, 40)"><a href="/c/demo">Chat</a></div>' +
                        '</div></nav></div></div><footer>Profile</footer>';
                    return glass() && [...document.querySelectorAll('.back')].every(el =>
                        getComputedStyle(el).backgroundColor === 'rgba(0, 0, 0, 0)') &&
                        css('#row').backgroundColor === 'rgb(20, 30, 40)';
                })()
                """)
            #expect(result as? Bool == true)
        }
    }

    @Test func desktopGlassRecoversWhenPageStylesAreReplaced() async throws {
        for service in [AIService.chatGPT, .claude] {
            let config = WKWebViewConfiguration()
            config.websiteDataStore = .nonPersistent()
            let script = WebAppearance.install(for: service, enabled: true, accent: "#ee44aa")
            config.userContentController.addUserScript(WKUserScript(source: script, injectionTime: .atDocumentStart,
                                                                     forMainFrameOnly: true, in: .defaultClient))
            let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 1060, height: 680), configuration: config)
            let label = service == .chatGPT ? "id=ds-sidebar" : "data-testid=menu-sidebar"
            web.loadHTMLString("""
                <title>Sidebar</title><aside \(label)><div class="h-full bg-bg-100 bg-token-sidebar-surface-primary"
                style="background:red"><nav><a href="/new">New</a></nav></div></aside>
                """, baseURL: service.home)
            try await wait { web.title == "Sidebar" && !web.isLoading }
            let result = try await web.evaluateJavaScript("""
                (() => {
                  document.querySelector('#riai-glass-style').remove();
                  window.dispatchEvent(new Event('pageshow'));
                  const panel = document.querySelector('aside');
                  const layer = getComputedStyle(panel, '::before');
                  const direct = \(service == .claude);
                  const glass = direct ? getComputedStyle(panel) : layer;
                  return glass.backgroundImage.includes('gradient') && glass.borderRadius === '23px'
                    && glass.boxShadow !== 'none'
                    && (direct ? layer.content === 'none' && glass.pointerEvents !== 'none' : layer.pointerEvents === 'none')
                    && getComputedStyle(document.querySelector('aside > div')).backgroundColor === 'rgba(0, 0, 0, 0)'
                    && document.querySelectorAll('#riai-sidebar-controls').length === 1;
                })()
                """)
            #expect(result as? Bool == true, "Glass recovery for \(service.rawValue)")
        }
    }
}

extension WorkspaceTests {
    @Test func hiddenGenerationGetsBoundedGrace() async throws {
        let pane = BrowserSession(service: .chatGPT, dataStore: .nonPersistent())
        pane.start(at: nil)
        defer { pane.shutDown() }
        let web = try #require(pane.view)
        let host = NSView(frame: CGRect(x: 0, y: 0, width: 800, height: 600))
        web.frame = host.bounds
        host.addSubview(web)
        web.loadHTMLString("<button data-testid='stop-button'>Stop</button><textarea>draft</textarea>",
                           baseURL: pane.service.home)
        try await wait { pane.canToggleSidebar && !web.isLoading }
        web.isHidden = true
        pane.scheduleSuspension(after: .milliseconds(80), extensionLimit: .seconds(4), checkInterval: .milliseconds(60))
        try await Task.sleep(for: .milliseconds(340))
        #expect(web.superview === host)
        _ = try await web.evaluateJavaScript("document.querySelector('button').disabled=true")
        try await wait(for: 2) { web.superview == nil }
        host.addSubview(web)
        _ = try await web.evaluateJavaScript("document.querySelector('button').disabled=false")
        pane.scheduleSuspension(after: .milliseconds(80), extensionLimit: .milliseconds(300), checkInterval: .seconds(1))
        try await wait(for: 2) { web.superview == nil }
        #expect(try await web.evaluateJavaScript("document.querySelector('textarea').value") as? String == "draft")
    }

    @Test func sidebarLeavesEmbeddedControlsAlone() async throws {
        for service in AIService.allCases {
            let pane = BrowserSession(service: service, dataStore: .nonPersistent())
            pane.start(at: nil)
            defer { pane.shutDown() }
            let web = try #require(pane.view)
            web.frame = CGRect(x: 0, y: 0, width: 900, height: 600)
            web.loadHTMLString("""
                <article><div class="markdown"><button aria-label="Open sidebar"
                onclick="this.dataset.clicked=1"><svg width="16" height="16"></svg></button></div></article>
                """, baseURL: service.home)
            try await wait { pane.canToggleSidebar && !web.isLoading }
            pane.toggleSidebar()
            let safe = try await web.evaluateJavaScript("""
                const control = document.querySelector('button');
                !control.dataset.clicked && getComputedStyle(control).display !== 'none'
                """)
            #expect(safe as? Bool == true)
        }
    }
}

extension WorkspaceTests {
    @MainActor private final class NavigationCapture: NSObject, WKNavigationDelegate {
        var urls: [URL] = []
        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            if let url = action.request.url { urls.append(url) }
            return .cancel
        }
    }

    @Test func openingFavoriteSupersedesDiscardRecoveryAndCoalescesClicks() async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = WorkspaceModel(defaults: defaults, temporary: true)
        let pane = model.session(.chatGPT)
        defer { pane.shutDown() }
        pane.start(at: nil)
        let web = try #require(pane.view)
        let source = try #require(URL(string: "https://chatgpt.com/c/source1"))
        let target = try #require(URL(string: "https://chatgpt.com/c/target1"))
        let favorite = try #require(SidebarLink(target, "B"))
        web.loadHTMLString("<title>A</title>", baseURL: source)
        try await wait { !web.isLoading && pane.current?.url == source }
        pane.webViewWebContentProcessDidTerminate(web)
        #expect(pane.discardedPageURL == source)
        let capture = NavigationCapture()
        web.navigationDelegate = capture
        for _ in 0..<6 { model.open(favorite) }
        try await wait { !capture.urls.isEmpty && !web.isLoading }
        #expect(capture.urls == [target])
        #expect(model.selected == .chatGPT)
    }
}
