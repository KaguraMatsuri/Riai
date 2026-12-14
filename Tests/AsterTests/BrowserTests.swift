import Foundation
import Testing
import WebKit
@testable import Aster

@Suite(.serialized) @MainActor
struct BrowserTests {
    private func waitFor(_ description: String, seconds: Int = 8,
                         until condition: @MainActor () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(seconds)
        while !condition() {
            guard ContinuousClock.now < deadline else {
                throw NSError(domain: "AsterTests", code: 1, userInfo: [NSLocalizedDescriptionKey: "Timed out: \(description)"])
            }
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    @Test func externalLinksUseDefaultBrowserOnce() async throws {
        _ = NSApplication.shared
        for service in AIService.allCases {
            let session = BrowserSession(service: service, dataStore: .nonPersistent())
            var opened: [URL] = []
            session.openExternalURL = { opened.append($0) }
            session.start(at: nil)
            defer { session.shutDown() }
            let web = try #require(session.view)
            web.loadHTMLString("""
                <title>Links</title>
                <a id="same" href="https://example.org/source?q=1#note">Source</a>
                <a id="blank" href="http://example.org/article" target="_blank" rel="noopener">Article</a>
                <button id="script" onclick="window.open('https://example.org/citation','_blank')">Cite</button>
                """, baseURL: service.home)
            try await waitFor("links") { !web.isLoading && web.title == "Links" }
            for (index, id) in ["same", "blank", "script"].enumerated() {
                _ = try await web.evaluateJavaScript("document.getElementById('\(id)').click()")
                try await waitFor("\(service) \(id)") { opened.count >= index + 1 }
            }
            #expect(opened.map(\.absoluteString) == ["https://example.org/source?q=1#note",
                "http://example.org/article", "https://example.org/citation"])
            #expect(web.url == service.home)

            web.loadHTMLString("""
                <title>Login</title>
                <a id="callback" href="https://example.org/callback?code=test" target="_blank">Continue</a>
                """, baseURL: service.signIn)
            try await waitFor("login") { !web.isLoading && web.title == "Login" }
            _ = try await web.evaluateJavaScript("document.getElementById('callback').click()")
            try await waitFor("blocked callback") { session.blockedLoginHost == "example.org" }
            #expect(opened.count == 3)
        }
    }

    @Test func actualWebKit() async throws {
        _ = NSApplication.shared
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = BrowserSession(dataStore: .nonPersistent(), defaults: defaults)
        session.start(at: nil)
        defer { session.shutDown() }
        let view = try #require(session.view)
        #expect(!view.configuration.websiteDataStore.isPersistent)
        #expect(session.responds(to: NSSelectorFromString("webView:runOpenPanelWithParameters:initiatedByFrame:completionHandler:")))
        #expect(session.responds(to: NSSelectorFromString("webView:requestMediaCapturePermissionForOrigin:initiatedByFrame:type:decisionHandler:")))
        #expect(session.files.responds(to: NSSelectorFromString("download:decideDestinationUsingResponse:suggestedFilename:completionHandler:")))

        view.loadHTMLString("<title>Fixture</title><main><textarea>draft</textarea></main>", baseURL: Site.home)
        try await waitFor("first load") { session.title == "Fixture" }
        _ = try await view.evaluateJavaScript("history.pushState({}, '', '/c/abcdef');document.title='Renamed - Grok';void 0")
        try await waitFor("client-side navigation") { session.current?.title == "Renamed" }
        #expect(session.library.recent.count == 1)
        _ = try await view.evaluateJavaScript("history.pushState({}, '', '/c/second')")
        try await waitFor("same name on a new route") { session.current?.url.lastPathComponent == "second" }
        #expect(session.current?.title == "Renamed")
        _ = try await view.evaluateJavaScript("""
            history.pushState({}, '', '/c/third1');
            setTimeout(() => { document.title = 'Third - Grok' }, 15);
            void 0
            """)
        try await waitFor("title after route change") { session.current?.title == "Third" }
        #expect(session.current?.url.lastPathComponent == "third1")
        #expect(session.library.recent.map(\.title) == ["Third", "Renamed", "Renamed"])
        _ = try await view.evaluateJavaScript("history.replaceState({}, '', '/c/third1#anchor')")
        try await waitFor("same conversation") { session.url?.fragment == "anchor" }
        #expect(session.current?.title == "Third")
        #expect(session.view === view)
        session.webViewWebContentProcessDidTerminate(view)
        #expect(session.failure != nil)
        #expect(session.discardedPageURL?.absoluteString == "https://grok.com/c/third1")
        session.shutDown()
        #expect(session.view == nil)
        #expect(view.navigationDelegate == nil)
        #expect(view.uiDelegate == nil)
    }

    @Test func stylingKeepsTheOriginalSidebarAndItsControls() async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(false, forKey: "useNativeNavigation")
        let session = BrowserSession(dataStore: .nonPersistent(), defaults: defaults)
        session.start(at: nil)
        defer { session.shutDown() }
        let view = try #require(session.view)
        view.frame = NSRect(x: 0, y: 0, width: 1180, height: 740)
        view.loadHTMLString("""
            <title>Sidebar fixture</title>
            <style>
            body { margin:0 } [data-app-shell] { display:flex }
            aside { width:254px; background:rgb(255,0,0) } main { flex:1 }
            </style>
            <div data-app-shell>
              <aside id="app-sidebar">
                <button aria-keyshortcuts="Meta+J" onclick="document.title='New chat '+(++window.chats)">
                  <span data-sidebar-item-label>New chat</span>
                </button>
                <button id="menu" onclick="document.getElementById('actions').hidden=false">Menu</button>
              </aside>
              <main>
                <textarea>draft</textarea>
                <button aria-keyshortcuts="Meta+J" onclick="document.title='Wrong button'">Unrelated</button>
                <button aria-keyshortcuts="Meta+B" onclick="document.title='Bold'">Bold</button>
              </main>
              <span data-leading-chrome>
                <span id="toggleWrapper"><button aria-keyshortcuts="Meta+B" aria-controls="app-sidebar" aria-expanded="true" onclick="
                  const panel = document.getElementById('app-sidebar');
                  panel.hidden = !panel.hidden;
                  if (panel.hidden) this.removeAttribute('aria-controls');
                  else this.setAttribute('aria-controls', 'app-sidebar');
                  this.setAttribute('aria-expanded', String(!panel.hidden));
                  document.title = panel.hidden ? 'Sidebar closed' : 'Sidebar open';
                ">Sidebar</button></span>
                <button aria-keyshortcuts="Meta+K" onclick="document.title='Search opened'">Search</button>
              </span>
            </div>
            <div id="actions" role="menu" hidden><button onclick="document.title='Action handled'">Action</button></div>
            <script>
              window.chats = 0;
              window.initialSidebar = document.getElementById('app-sidebar');
              window.initialSidebarColor = getComputedStyle(window.initialSidebar).backgroundColor;
            </script>
            """, baseURL: Site.home)
        try await waitFor("web sidebar ready") { session.title == "Sidebar fixture" }
        #expect(session.usesGlassStyle)
        let sidebarStyle = "getComputedStyle(document.getElementById('app-sidebar')).backgroundColor"
        let styled = try await view.evaluateJavaScript(sidebarStyle) as? String
        #expect(styled != nil && styled != "rgb(255, 0, 0)")
        #expect((try await view.evaluateJavaScript("window.initialSidebarColor")) as? String == styled)
        let glassApplied = """
            (() => {
                const panel = window.initialSidebar;
                const glass = getComputedStyle(panel, '::before');
                return glass.content !== 'none' && glass.pointerEvents === 'none' &&
                    parseFloat(glass.width) < panel.offsetWidth && parseFloat(glass.borderRadius) > 0 &&
                    getComputedStyle(panel.querySelector('button')).boxShadow !== 'none' &&
                    getComputedStyle(document.querySelector('main button')).boxShadow === 'none';
            })()
            """
        #expect((try await view.evaluateJavaScript(glassApplied)) as? Bool == true)
        let webToggleWidth = "document.getElementById('toggleWrapper').getBoundingClientRect().width"
        #expect((try await view.evaluateJavaScript(webToggleWidth)) as? Int == 0)
        #expect((try await view.evaluateJavaScript("document.querySelector('main').offsetLeft")) as? Int == 254)

        session.usesGlassStyle = false
        #expect(!BrowserSession(dataStore: .nonPersistent(), defaults: defaults).usesGlassStyle)
        #expect((try await view.evaluateJavaScript(webToggleWidth)) as? Int == 0)
        #expect((try await view.evaluateJavaScript(sidebarStyle)) as? String == "rgb(255, 0, 0)")
        #expect((try await view.evaluateJavaScript("getComputedStyle(window.initialSidebar, '::before').content")) as? String == "none")
        session.usesGlassStyle = true
        #expect((try await view.evaluateJavaScript(glassApplied)) as? Bool == true)
        #expect((try await view.evaluateJavaScript(sidebarStyle)) as? String == styled)
        #expect((try await view.evaluateJavaScript("window.initialSidebar === document.getElementById('app-sidebar')")) as? Bool == true)
        #expect((try await view.evaluateJavaScript("document.querySelector('textarea').value")) as? String == "draft")

        _ = try await view.evaluateJavaScript("document.querySelector('#menu').click();document.querySelector('#actions button').click();void 0")
        try await waitFor("original item action") { session.title == "Action handled" }
        session.searchSidebar()
        try await waitFor("original search") { session.title == "Search opened" }
        session.toggleSidebar()
        try await waitFor("original sidebar closes") { session.title == "Sidebar closed" }
        #expect((try await view.evaluateJavaScript(webToggleWidth)) as? Int == 0)
        session.toggleSidebar()
        try await waitFor("original sidebar opens") { session.title == "Sidebar open" }
        session.newChat()
        try await waitFor("new chat without reloading") { session.title == "New chat 1" }
        #expect((try await view.evaluateJavaScript("window.initialSidebar === document.getElementById('app-sidebar')")) as? Bool == true)
        #expect((try await view.evaluateJavaScript("document.querySelector('textarea').value")) as? String == "draft")
        session.usesGlassStyle = false
        session.newChat()
        try await waitFor("new chat with no styling") { session.title == "New chat 2" }
        #expect(session.view === view)
    }

    @Test func glassFollowsPopupRolesAndExcludesOverlaysAndInlineLists() async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = BrowserSession(dataStore: .nonPersistent(), defaults: defaults)
        session.start(at: nil)
        defer { session.shutDown() }
        let view = try #require(session.view)
        view.loadHTMLString("""
            <title>Popup fixture</title>
            <main><div role="listbox"></div></main>
            <div data-base-ui-portal>
              <div role="presentation" data-dialog-overlay></div>
              <div role="dialog"><div role="listbox" data-open></div></div>
            </div>
            """, baseURL: Site.home)
        try await waitFor("popup fixture") { session.title == "Popup fixture" }
        _ = try await view.evaluateJavaScript("""
            document.body.insertAdjacentHTML('beforeend', `
              <div role="menu"><button role="menuitem">Item</button></div>
              <div role="alertdialog"></div><dialog open></dialog>
              <div role="tooltip"></div><div popover></div>
              <div data-base-ui-portal><div role="listbox"></div></div>
            `);
            """)
        let matches = """
            (() => {
                const glass = el => getComputedStyle(el).boxShadow !== 'none';
                const surfaces = document.querySelectorAll(
                    'dialog,[role=dialog],[role=alertdialog],[role=menu],[role=tooltip],[popover],[data-base-ui-portal] > [role=listbox]'
                );
                const containers = document.querySelectorAll(
                    '[data-base-ui-portal],[data-dialog-overlay],main [role=listbox],[role=dialog] [role=listbox]'
                );
                return [...surfaces].every(glass) && ![...containers].some(glass);
            })()
            """
        #expect((try await view.evaluateJavaScript(matches)) as? Bool == true)
        session.usesGlassStyle = false
        #expect((try await view.evaluateJavaScript("getComputedStyle(document.querySelector('[role=menu]')).boxShadow")) as? String == "none")
    }

    @Test func tintedChatRowsStayInsideTheSidebarDuringResize() async throws {
        _ = NSApplication.shared
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = BrowserSession(dataStore: .nonPersistent(), defaults: defaults)
        session.start(at: nil)
        defer { session.shutDown() }
        let view = try #require(session.view)
        view.loadHTMLString("""
            <title>Resize</title>
            <style>body{margin:0;display:flex}aside{width:254px}main{flex:1}</style>
            <aside id="app-sidebar"><div data-scroll-fade-viewport>
              <button draggable="true"><span data-sidebar-item-label>Chat</span></button>
              <button draggable="true"><svg></svg>Project</button>
            </div></aside>
            <main><button draggable="true">Outside</button><textarea>中文 draft</textarea></main>
            """, baseURL: Site.home)
        try await waitFor("resize fixture") { session.title == "Resize" && !view.isLoading }
        for width in [1260, 810, 1440] {
            view.frame = NSRect(x: 0, y: 0, width: width, height: 720)
            let valid = try await view.callAsyncJavaScript(#"""
                const [chat, project, outside] = document.querySelectorAll('button');
                const icon = el => getComputedStyle(el, '::before').backgroundImage;
                const image = new Image();
                image.src = icon(chat).slice(5, -2);
                await image.decode();
                const color = document.documentElement.style.getPropertyValue('--riai-system-accent');
                return image.naturalWidth > 0 && color.length > 0 &&
                    decodeURIComponent(image.src).includes(color) &&
                    icon(project) === 'none' && icon(outside) === 'none' &&
                    document.querySelector('main').offsetLeft === 254 &&
                    document.querySelector('textarea').value === '中文 draft';
                """#, arguments: [:], in: nil, contentWorld: .defaultClient)
            #expect(valid as? Bool == true)
        }
    }

    @Test func sidebarStyleAppliesToLateWebElementsAndLeavesDeletionInPlace() async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = BrowserSession(dataStore: .nonPersistent(), defaults: defaults)
        session.start(at: nil)
        defer { session.shutDown() }
        let view = try #require(session.view)
        view.frame = NSRect(x: 0, y: 0, width: 1100, height: 720)
        view.loadHTMLString("""
            <title>Loading sidebar</title>
            <style>
              body { margin:0 }
              [data-app-shell] { display:flex }
              aside { width:254px; background:rgb(255,0,0) }
              main { flex:1 }
              [role=dialog] { position:fixed; left:50%; top:50%; width:280px; transform:translate(-50%,-50%) }
            </style>
            <div data-app-shell><main>Conversation</main></div>
            <div data-base-ui-portal><div role="dialog" hidden><button id="confirm">Delete</button></div></div>
            <script>
              setTimeout(() => {
                  const panel = document.createElement('aside');
                  panel.id = 'app-sidebar';
                  panel.innerHTML = '<button id="chat">Fixture conversation</button>';
                  document.querySelector('[data-app-shell]').prepend(panel);
                  document.title = 'Sidebar inserted';
              }, 120);
              window.showFixtureConfirmation = () => {
                  document.getElementById('app-sidebar').setAttribute('aria-hidden','true');
                  document.querySelector('[role=dialog]').hidden = false;
              };
              document.getElementById('confirm').onclick = () => {
                  document.querySelector('[role=dialog]').remove();
                  document.getElementById('chat').remove();
                  document.getElementById('app-sidebar').removeAttribute('aria-hidden');
                  document.title = 'Conversation deleted';
              };
            </script>
            """, baseURL: Site.home)
        try await waitFor("late sidebar") { session.title == "Sidebar inserted" }
        #expect((try await view.evaluateJavaScript("getComputedStyle(document.querySelector('aside')).backgroundColor")) as? String != "rgb(255, 0, 0)")
        _ = try await view.evaluateJavaScript("showFixtureConfirmation();void 0")
        let centered = try await view.evaluateJavaScript("""
            (() => {
                const bounds = document.querySelector('[role=dialog]').getBoundingClientRect();
                return bounds.x + bounds.width / 2 === innerWidth / 2 && document.querySelector('main').offsetLeft === 254;
            })()
            """)
        #expect(centered as? Bool == true)
        _ = try await view.evaluateJavaScript("document.getElementById('confirm').click();void 0")
        try await waitFor("website deletes fixture row") { session.title == "Conversation deleted" }
        #expect((try await view.evaluateJavaScript("document.querySelector('main').offsetLeft")) as? Int == 254)
        #expect(session.view === view)
    }

    @Test func xAuthorizationReturnsToGrokInTheSameView() async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = BrowserSession(dataStore: .nonPersistent(), defaults: defaults)
        session.start(at: nil)
        defer { session.shutDown() }
        let view = try #require(session.view)
        for (index, route) in ["grok.com/sign-in", "grok.com/consent-bridge",
                               "accounts.x.ai/sign-in", "x.com/i/oauth2/authorize",
                               "auth.x.ai/oauth/callback?code=fixture&state=test", "auth.grok.com/",
                               "grok.com/auth/callback"].enumerated() {
            let url = try #require(URL(string: "https://\(route)"))
            view.loadHTMLString("<title>Hop \(index)</title>", baseURL: url)
            try await waitFor("login at \(route)") {
                session.blockedLoginHost != nil || (!view.isLoading && view.title == "Hop \(index)")
            }
            try #require(session.blockedLoginHost == nil)
            #expect(view.url == url)
            #expect(session.current == nil && session.shareableURL == nil && !session.canToggleSidebar)
            #expect(session.library.recent.isEmpty)
            #expect(try await view.evaluateJavaScript("!!document.getElementById('riai-glass-style')") as? Bool == false)
        }
        view.loadHTMLString("<title>Signed in</title>", baseURL: Site.home)
        try await waitFor("Grok home") { session.canToggleSidebar && session.title == "Signed in" }
        #expect(session.view === view && session.failure == nil && session.blockedLoginHost == nil)
    }

    @Test func failedSignInIsNotReportedAsAPolicyBlock() async throws {
        let session = BrowserSession(dataStore: .nonPersistent())
        session.start(at: nil)
        defer { session.shutDown() }
        let view = try #require(session.view)
        view.loadHTMLString("<title>Signing in</title>", baseURL: Site.signIn)
        try await waitFor("account page") { view.title == "Signing in" && !view.isLoading }
        session.webView(view, didFailProvisionalNavigation: nil, withError: URLError(.timedOut))
        #expect(session.blockedLoginHost == nil)
        #expect(session.failure == session.language.text(.signInFailed))
        #expect(session.shareableURL == nil)
    }

    @Test func blockedSignInIsRecoverable() async throws {
        _ = NSApplication.shared
        let suite = UUID().uuidString
        let store = try #require(UserDefaults(suiteName: suite))
        defer { store.removePersistentDomain(forName: suite) }
        let session = BrowserSession(dataStore: .nonPersistent(), defaults: store)
        session.start(at: nil)
        defer { session.shutDown() }
        let view = try #require(session.view)
        let hop = try #require(URL(string: "https://auth.grokipedia.com/"))
        view.loadHTMLString("<title>Test sign-in</title>", baseURL: hop)
        try await waitFor("shared login host") { !view.isLoading && view.url == hop && view.title == "Test sign-in" }
        _ = try? await view.evaluateJavaScript("location.replace('https://unknown.invalid/return?code=fixture&state=test')")
        try await waitFor("blocked login notice") { session.blockedLoginHost == "unknown.invalid" }
        #expect(session.shareableURL == nil)
        #expect(session.library.recent.isEmpty)
        #expect(view.url == hop)
        view.loadHTMLString("<title>Welcome</title>", baseURL: Site.home)
        try await waitFor("return to site") { session.title == "Welcome" }
        #expect(session.blockedLoginHost == nil)
        #expect(session.failure == nil)
        #expect(view === session.view)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["ASTER_LIVE_TEST"] == "1"))
    func publicGrokXEntry() async throws {
        // Empty, ephemeral store. Only follow the public provider button, then stop
        // at X without entering credentials or approving an authorization request.
        let session = BrowserSession(dataStore: .nonPersistent())
        session.start(at: nil)
        defer { session.shutDown() }
        let view = try #require(session.view)
        view.frame = NSRect(x: 0, y: 0, width: 1100, height: 760)
        session.restartSignIn()
        let provider = """
        (() => {
          if (location.origin !== 'https://accounts.x.ai' || location.pathname !== '/sign-in') return false;
          const button = [...document.querySelectorAll('button')].find(el =>
            /𝕏|with X\\b/i.test(el.innerText) && el.offsetWidth > 0 && !el.disabled);
          if (!button) return false;
          button.click();
          return true;
        })()
        """
        for _ in 0..<120 {
            if !view.isLoading, (try? await view.evaluateJavaScript(provider)) as? Bool == true { break }
            try await Task.sleep(for: .milliseconds(250))
        }
        try await waitFor("X public authorization entry", seconds: 25) {
            session.blockedLoginHost != nil || ["x.com", "twitter.com", "api.x.com"].contains(view.url?.host())
        }
        #expect(session.blockedLoginHost == nil && session.failure == nil)
        #expect(session.current == nil && session.shareableURL == nil)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["ASTER_LIVE_TEST"] == "1"))
    func publicHome() async throws {
        _ = NSApplication.shared
        let suite = UUID().uuidString
        let store = try #require(UserDefaults(suiteName: suite))
        defer { store.removePersistentDomain(forName: suite) }
        let session = BrowserSession(dataStore: .nonPersistent(), defaults: store)
        defer { session.shutDown() }
        let start = ContinuousClock.now
        session.start()
        let view = try #require(session.view)
        view.frame = NSRect(x: 0, y: 0, width: 1100, height: 760)
        try await waitFor("network", seconds: 40) { session.failure != nil || (!view.isLoading && view.title != nil) }
        print("Public WebKit page finished in \(start.duration(to: .now)), host=\(view.url?.host() ?? "-"), title=\(view.title ?? "-"), error=\(session.failure ?? "-")")
        try #require(session.failure == nil)
        #expect(view.url?.host() == "grok.com")
        let hasComposer = """
        [...document.querySelectorAll('textarea, [contenteditable=true], [role=textbox]')].some(el => {
            const rect = el.getBoundingClientRect();
            return rect.width > 80 && rect.height > 8 && rect.bottom > 0 && rect.top < innerHeight &&
                   !el.disabled && getComputedStyle(el).visibility === "visible";
        })
        """
        for _ in 0..<60 {
            if !view.isLoading, view.url?.host() == "grok.com",
               (try? await view.evaluateJavaScript(hasComposer)) as? Bool == true {
                print("Public composer ready in \(start.duration(to: .now)), title=\(view.title ?? "-")")
                return
            }
            try await Task.sleep(for: .milliseconds(250))
        }
        Issue.record("No public composer found in WKWebView. Page title: \(view.title ?? "-")")
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["ASTER_LIVE_TEST"] == "1"))
    func emailSignInLanding() async throws {
        _ = NSApplication.shared
        let suite = UUID().uuidString
        let store = try #require(UserDefaults(suiteName: suite))
        defer { store.removePersistentDomain(forName: suite) }
        let session = BrowserSession(dataStore: .nonPersistent(), defaults: store)
        defer { session.shutDown() }
        session.start(at: nil)
        let view = try #require(session.view)
        view.frame = NSRect(x: 0, y: 0, width: 1100, height: 760)
        session.restartSignIn()
        // Public landing screen only. Never fill or submit the form, or inspect field values.
        let hasEmailOption = """
        [...document.querySelectorAll('input[type=email],input[autocomplete=username],button,a')].some(el =>
            el.getBoundingClientRect().width > 0 && (el.matches('input') || /e-?mail|邮箱|邮件|電郵|電子郵/.test(el.innerText.toLowerCase())))
        """
        for _ in 0..<90 {
            if !view.isLoading, let url = view.url, Site.destination(url) == .account,
               (try? await view.evaluateJavaScript(hasEmailOption)) as? Bool == true {
                print("Email sign-in option found on \(url.host() ?? "-")")
                #expect(session.library.recent.isEmpty)
                return
            }
            try await Task.sleep(for: .milliseconds(250))
        }
        Issue.record("No email sign-in control at \(view.url?.host() ?? "-"), title=\(view.title ?? "-")")
    }
}
