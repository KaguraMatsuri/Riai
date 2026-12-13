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
            #expect(pane.canToggleSidebar == (site == .grok))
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
        #expect(model.order == [.grok, .chatGPT, .gemini])
        model.add(.claude)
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
        #expect(model.library.recent.count == 3)
        #expect((try await web.evaluateJavaScript("!!document.getElementById('riai-glass-style')")) as? Bool == false)
        _ = try await web.evaluateJavaScript("history.pushState({}, '', '/app/sample123')")
        try await wait { model.active.url?.path == "/app/sample123" }
        #expect((try await web.evaluateJavaScript("!!document.getElementById('riai-glass-style')")) as? Bool == true)
    }
}
