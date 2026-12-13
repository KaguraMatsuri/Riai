import AppKit
import SwiftUI
import Testing
import WebKit
@testable import Aster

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
        #expect(Set(stores.compactMap(\.identifier)).count == 3)
        #expect(stores.map(\.identifier) == AIService.allCases.map { $0.websiteDataStore().identifier })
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
        for suffix in ["com", "co.jp", "com.sg"] {
            let url = try #require(URL(string: "https://accounts.google.\(suffix)/ServiceLogin"))
            view.loadHTMLString("<title>\(suffix)</title>", baseURL: url)
            try await wait { !view.isLoading && view.title == suffix }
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
        let paths: [AIService: String] = [.grok: "c", .chatGPT: "c", .gemini: "app", .claude: "chat"]
        for site in AIService.allCases {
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
        for site in AIService.allCases {
            let pane = model.session(site)
            pane.start(at: nil)
            let web = try #require(pane.view)
            originals[site] = web
            if site == .grok {
                window.contentView = host
                host.layoutSubtreeIfNeeded()
                try await wait { web.window === window }
                #expect(AIService.allCases.dropFirst().allSatisfy { model.session($0).view == nil })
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
            #expect(web.configuration.preferences.inactiveSchedulingPolicy == .throttle)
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
                    location.host === 'grok.com' ? '::before' : null).backgroundImage !== 'none'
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
                <header data-app-shell><div data-leading-chrome>
                <button \(control) onclick="document.title=document.title==='Ready'?'Toggled':'Ready'">Toggle</button>
                </div></header>
                """, baseURL: site.home)
            try await wait { pane.canToggleSidebar && web.title == "Ready" && !web.isLoading }
        }
        for site in model.order {
            let pane = model.session(site)
            pane.toggleSidebar()
            try await wait { pane.view?.title == "Toggled" }
            #expect(model.order.filter { $0 != site }.allSatisfy { model.session($0).view?.title == "Ready" })
            pane.usesGlassStyle = false
            pane.toggleSidebar()
            try await wait { pane.view?.title == "Ready" }
        }
        let claude = model.session(.claude)
        let web = try #require(claude.view)
        _ = try await web.evaluateJavaScript("""
            document.querySelector('header').innerHTML = '<button aria-label="Close sidebar">Close</button>';
            document.querySelector('header button').onclick = () => document.title = 'Replaced'; void 0
            """)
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
    private func mouse(_ type: NSEvent.EventType, at point: NSPoint, in window: NSWindow) throws {
        let event = try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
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
            try mouse(.leftMouseDown, at: point, in: window)
            try await Task.sleep(for: .milliseconds(40))
            try mouse(.leftMouseUp, at: point, in: window)
            try await Task.sleep(for: .milliseconds(35))
            #expect(model.visible == [service])
        }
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
    }
}

extension WorkspaceTests {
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
        #expect((try await web.evaluateJavaScript(width)) as? Int == 1240)
        pane.toggleSidebar()
        #expect((try await web.evaluateJavaScript(width)) as? Int == 960)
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
        #expect((try await web.evaluateJavaScript(edge)) as? Int == 300)
        #expect((try await web.evaluateJavaScript("document.querySelector('button').disabled")) as? Bool == true)
        _ = try await web.evaluateJavaScript("document.querySelector('main').click()")
        #expect((try await web.evaluateJavaScript(edge)) as? Int == 0)
        pane.toggleSidebar()
        #expect((try await web.evaluateJavaScript(edge)) as? Int == 300)
        _ = try await web.evaluateJavaScript("document.querySelector('button').disabled = false")
        #expect((try await web.evaluateJavaScript(edge)) as? Int == 0)
        pane.toggleSidebar()
        try await wait { web.title == "Native" }
    }
}
