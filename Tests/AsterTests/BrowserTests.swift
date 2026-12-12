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

    @Test func actualWebKit() async throws {
        _ = NSApplication.shared
        let suite = UUID().uuidString
        let store = try #require(UserDefaults(suiteName: suite))
        defer { store.removePersistentDomain(forName: suite) }
        let session = BrowserSession(dataStore: .nonPersistent(), defaults: store)
        session.start(at: nil)
        defer { session.shutDown() }
        let view = try #require(session.view)
        #expect(session.responds(to: NSSelectorFromString("webView:requestMediaCapturePermissionForOrigin:initiatedByFrame:type:decisionHandler:")))
        #expect(session.responds(to: NSSelectorFromString("webView:runOpenPanelWithParameters:initiatedByFrame:completionHandler:")))
        #expect(session.files.responds(to: NSSelectorFromString("download:decideDestinationUsingResponse:suggestedFilename:completionHandler:")))
        #expect(!view.configuration.websiteDataStore.isPersistent)
        view.frame = NSRect(x: 0, y: 0, width: 1050, height: 700)
        #expect(session.enhanced)
        session.enhanced = false
        let html = """
        <title>Fixture - Grok</title><style>body { display:flex; margin:0 } aside {width:240px;height:100vh} main {flex:1}</style>
        <aside><a href="/c/abcdef">Chat</a><a href="/project/xyz123">Project</a></aside>
        <main><textarea>draft</textarea><a href="/c/ignored">Other text</a></main>
        """
        view.loadHTMLString(html, baseURL: Site.home)
        try await waitFor("first load") { session.title == "Fixture" }
        #expect(session.library.loaded.isEmpty)
        session.enhanced = true
        try await waitFor("native sidebar") { session.library.loaded.count == 2 }
        #expect(session.library.loaded.map(\.title) == ["Chat", "Project"])
        let width = try await view.evaluateJavaScript("document.querySelector('main').clientWidth")
        #expect(width as? Int == 1050)
        _ = try await view.evaluateJavaScript("document.querySelector('aside a').textContent='Renamed'; void 0")
        try await waitFor("rename") { session.library.loaded.first?.title == "Renamed" }
        _ = try await view.evaluateJavaScript("history.pushState({}, '', '/c/abcdef');document.title='Renamed - Grok';void 0")
        try await waitFor("client-side navigation") { session.current?.title == "Renamed" }
        #expect(session.library.recent.count == 1)
        #expect(session.library.loaded.count == 2)
        session.websiteOnly = true
        #expect(session.library.loaded.isEmpty)
        let display = try await view.evaluateJavaScript("getComputedStyle(document.querySelector('aside')).display")
        #expect(display as? String != "none")
        session.websiteOnly = false
        try await waitFor("restore") { session.library.loaded.count == 2 }
        _ = try await view.evaluateJavaScript("document.querySelector('aside').remove(); void 0")
        try await waitFor("layout drift") { session.library.loaded.isEmpty }
        let text = try await view.evaluateJavaScript("document.querySelector('textarea').value")
        #expect(text as? String == "draft")
        #expect(session.view === view)
        session.webViewWebContentProcessDidTerminate(view)
        #expect(session.failure != nil)
        session.shutDown()
        #expect(session.view == nil)
        #expect(view.navigationDelegate == nil)
        #expect(view.uiDelegate == nil)
    }

    @Test func replacesGrokButtonSidebarWithoutDuplicatingIt() async throws {
        _ = NSApplication.shared
        let suite = UUID().uuidString
        let store = try #require(UserDefaults(suiteName: suite))
        defer { store.removePersistentDomain(forName: suite) }
        let session = BrowserSession(dataStore: .nonPersistent(), defaults: store)
        session.start(at: nil)
        defer { session.shutDown() }
        let view = try #require(session.view)
        view.frame = NSRect(x: 0, y: 0, width: 1180, height: 740)
        #expect(session.showsSidebar)
        #expect(session.isPreparingSidebar)
        #expect(!session.canPresentSidebar)
        view.loadHTMLString("""
        <title>App shell</title>
        <style>
          body{margin:0} [data-app-shell]{display:flex} aside{width:254px;height:100vh}
          aside button{display:block;width:220px;height:36px} section{flex:1}
        </style>
        <div data-app-shell>
            <div><aside id="app-sidebar">
                <button aria-keyshortcuts="Meta+J">New chat</button>
                <div data-reorder-item>
                    <button aria-expanded="true" aria-controls="group" aria-keyshortcuts="Alt+ArrowUp Alt+ArrowDown"
                      onclick="this.removeAttribute('aria-controls');this.setAttribute('aria-expanded','false')">Projects</button>
                    <button data-icon-button>Ignore menu</button>
                </div>
                <div data-reorder-item><button data-project-row>Design</button></div>
                <div data-reorder-item><div><div>
                    <button id="entry" draggable="true" onclick="document.title='Opened'">Today</button>
                    <button data-icon-button aria-haspopup="menu" onclick="
                        document.getElementById('manage-menu').hidden = false;
                        document.title = 'Manage opened';
                    "><svg width="12" height="12"><use href="#fixture-ellipsis"></use></svg></button>
                </div></div></div>
                <button data-account-trigger>Private account name</button>
            </aside></div>
            <section>
                <header><div data-testid="conversation-title">Fixture title</div><button>Other control</button></header>
                <div role="main"><textarea>draft</textarea><button>Not a row</button></div>
                <div role="menu" id="manage-menu" hidden>
                    <button role="menuitem" onclick="
                        const row = document.getElementById('entry').parentElement;
                        const field = document.createElement('input');
                        field.type = 'text';
                        field.setAttribute('aria-label', 'Conversation title');
                        row.replaceWith(field);
                        this.parentElement.hidden = true;
                    ">Rename</button>
                </div>
            </section>
            <span><button id="sidebar-toggle" aria-controls="app-sidebar" aria-expanded="true" onclick="
                const panel = document.querySelector('#app-sidebar');
                panel.hidden = !panel.hidden;
                panel.toggleAttribute('inert', panel.hidden);
                if (panel.hidden) this.removeAttribute('aria-controls');
                else this.setAttribute('aria-controls', 'app-sidebar');
                this.setAttribute('aria-expanded', String(!panel.hidden));
                document.title = panel.hidden ? 'Web sidebar closed' : 'Web sidebar open';
            "><svg width="12" height="12"><use href="#fixture-layout-sidebar-left"></use></svg>Sidebar</button></span>
        </div>
        """, baseURL: Site.home)
        try await waitFor("Grok sidebar") { session.canPresentSidebar }
        #expect(session.showsSidebar)
        #expect(!session.isPreparingSidebar)
        #expect(session.library.loaded.map(\.kind) == [.newChat, .group, .project, .chat, .account])
        #expect(session.library.loaded.last?.title == "账户与设置")
        let geometry = """
        [getComputedStyle(document.querySelector('#app-sidebar')).visibility,
         document.querySelector('section').offsetLeft,
         document.querySelector('#sidebar-toggle').offsetWidth].join(',')
        """
        let native = try await view.evaluateJavaScript(geometry)
        #expect(native as? String == "hidden,0,0")
        let header = try await view.evaluateJavaScript("""
            [...document.querySelector('header').children].map(e => getComputedStyle(e).visibility).join(',')
            """)
        #expect(header as? String == "hidden,visible")
        session.activate(try #require(session.library.loaded.first(where: { $0.kind == .group })))
        try await waitFor("group button") { session.library.loaded.first(where: { $0.kind == .group })?.expanded == false }
        session.activate(try #require(session.library.loaded.first(where: { $0.kind == .chat })))
        try await waitFor("chat button") { session.title == "Opened" }
        let chat = try #require(session.library.loaded.first(where: { $0.kind == .chat }))
        #expect(chat.manageable)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1260, height: 740),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let host = try #require(window.contentView)
        view.frame.origin.x = 80
        host.addSubview(view)
        let anchor = NSView(frame: NSRect(x: 30, y: 480, width: 20, height: 20))
        host.addSubview(anchor)
        session.manage(chat, from: anchor)
        try await waitFor("management menu") { session.title == "Manage opened" }
        let triggerPosition = try await view.evaluateJavaScript("""
            (()=>{
                const trigger = document.querySelector('button[data-aster-menu-anchor]');
                if (!trigger) return false;
                const rect = trigger.getBoundingClientRect();
                return Math.abs(rect.left - 8) < 1 && Math.abs(rect.top - 240) < 2 && Math.abs(rect.height - 20) < 2;
            })()
            """)
        #expect(triggerPosition as? Bool == true)
        _ = try await view.evaluateJavaScript("document.querySelector('[role=menuitem]').click();void 0")
        for _ in 0..<15 {
            if (try await view.evaluateJavaScript("!!document.querySelector('input[data-aster-rename]')")) as? Bool == true { break }
            try await Task.sleep(for: .milliseconds(40))
        }
        let editor = try await view.evaluateJavaScript("""
            (()=>{
                const field = document.querySelector('input[data-aster-rename]');
                if (!field) return false;
                const rect = field.getBoundingClientRect();
                return getComputedStyle(field).visibility === 'visible' &&
                       document.elementFromPoint(rect.x + 10, rect.y + 10) === field;
            })()
            """)
        #expect(editor as? Bool == true)
        _ = try await view.evaluateJavaScript("document.querySelector('input[data-aster-rename]').remove();void 0")
        session.toggleSidebar()
        #expect(!session.showsSidebar)
        let collapsed = try await view.evaluateJavaScript(geometry)
        #expect(collapsed as? String == "hidden,0,0")
        session.toggleSidebar()
        #expect(session.showsSidebar)
        session.showWebsite()
        #expect(!session.showsSidebar)
        let original = try await view.evaluateJavaScript(geometry)
        #expect((original as? String)?.hasPrefix("visible,254,") == true)
        #expect(session.canToggleSidebar)
        session.toggleSidebar()
        try await waitFor("web sidebar closed") { session.title == "Web sidebar closed" }
        let websiteCollapsed = try await view.evaluateJavaScript(geometry)
        #expect((websiteCollapsed as? String)?.hasPrefix("visible,0,") == true)
        #expect(session.websiteOnly)
        session.toggleSidebar()
        try await waitFor("web sidebar opened") { session.title == "Web sidebar open" }
        #expect(!session.showsSidebar)
        session.websiteOnly = false
        try await waitFor("native restoration") { session.canPresentSidebar }
        _ = try await view.evaluateJavaScript("document.querySelector('aside').replaceWith(document.createElement('nav'));void 0")
        try await waitFor("unknown layout") { !session.showsSidebar }
        let draft = try await view.evaluateJavaScript("document.querySelector('textarea').value")
        #expect(draft as? String == "draft")
    }

    @Test func sidebarPreparationEndsWhenTheWebsiteLayoutIsUnknown() async throws {
        _ = NSApplication.shared
        let suite = UUID().uuidString
        let store = try #require(UserDefaults(suiteName: suite))
        defer { store.removePersistentDomain(forName: suite) }
        let session = BrowserSession(dataStore: .nonPersistent(), defaults: store)
        session.start(at: nil)
        defer { session.shutDown() }
        let view = try #require(session.view)
        view.frame = NSRect(x: 0, y: 0, width: 1180, height: 740)
        #expect(session.showsSidebar)
        #expect(session.isPreparingSidebar)
        view.loadHTMLString("<title>Unknown layout</title><main><textarea>draft</textarea></main>", baseURL: Site.home)
        try await waitFor("unknown layout fallback") { !session.isPreparingSidebar && session.title == "Unknown layout" }
        #expect(!session.showsSidebar)
        #expect(session.view === view)
        let draft = try await view.evaluateJavaScript("document.querySelector('textarea').value")
        #expect(draft as? String == "draft")
    }

    @Test func deleteDialogKeepsTheSidebarAndContentInPlace() async throws {
        _ = NSApplication.shared
        let suite = UUID().uuidString
        let store = try #require(UserDefaults(suiteName: suite))
        defer { store.removePersistentDomain(forName: suite) }
        let session = BrowserSession(dataStore: .nonPersistent(), defaults: store)
        session.start(at: nil)
        defer { session.shutDown() }
        let view = try #require(session.view)
        view.frame = NSRect(x: 0, y: 0, width: 1100, height: 720)
        view.loadHTMLString("""
            <title>Current conversation</title>
            <style>
              body { margin:0 }
              [data-app-shell] { display:flex }
              aside { width:254px;height:100vh }
              aside button { width:220px;height:36px }
              section { flex:1 }
              [role=dialog] { position:fixed;left:50%;top:50%;width:280px;transform:translate(-50%,-50%) }
            </style>
            <div data-app-shell>
                <div><aside id="app-sidebar">
                    <button aria-keyshortcuts="Meta+J">New chat</button>
                    <div data-reorder-item><button id="chat" draggable="true">Fixture conversation</button></div>
                </aside></div>
                <section><main>Conversation</main></section>
            </div>
            <div data-base-ui-portal>
                <div role="dialog" hidden>
                    <button id="confirm">Delete</button>
                </div>
            </div>
            <script>
              const panel = document.getElementById('app-sidebar');
              const dialog = document.querySelector('[role=dialog]');
              window.showFixtureConfirmation = () => {
                  panel.setAttribute('aria-hidden','true');
                  dialog.hidden = false;
                  dialog.setAttribute('data-open','');
              };
              document.getElementById('confirm').onclick = () => {
                  dialog.remove();
                  document.getElementById('chat').remove();
                  history.replaceState(null, '', '/');
                  setTimeout(() => panel.removeAttribute('aria-hidden'), 250);
              };
            </script>
            """, baseURL: try #require(URL(string: "https://grok.com/c/abcdef")))
        try await waitFor("initial sidebar") { session.canPresentSidebar && session.library.loaded.count == 2 }
        _ = try await view.evaluateJavaScript("showFixtureConfirmation();void 0")
        try await Task.sleep(for: .milliseconds(1050))
        #expect(session.showsSidebar)
        let dialogCentered = try await view.evaluateJavaScript("""
            (()=>{
                const r = document.querySelector('[role=dialog]').getBoundingClientRect();
                return r.x + r.width / 2 === innerWidth / 2 && document.querySelector('section').offsetLeft === 0;
            })()
            """)
        #expect(dialogCentered as? Bool == true)
        _ = try await view.evaluateJavaScript("document.getElementById('confirm').click();void 0")
        try await Task.sleep(for: .milliseconds(150))
        #expect(session.showsSidebar)
        try await waitFor("sidebar after deletion") { session.library.loaded.count == 1 }
        #expect(session.showsSidebar)
        let webSidebar = try await view.evaluateJavaScript("getComputedStyle(document.getElementById('app-sidebar')).visibility")
        #expect(webSidebar as? String == "hidden")
        #expect(session.view === view)
    }

    @Test func sidebarStaysReservedWhenTheWebsiteMountsItsNavigationLate() async throws {
        _ = NSApplication.shared
        let suite = UUID().uuidString
        let store = try #require(UserDefaults(suiteName: suite))
        defer { store.removePersistentDomain(forName: suite) }
        let session = BrowserSession(dataStore: .nonPersistent(), defaults: store)
        session.start(at: nil)
        defer { session.shutDown() }
        let view = try #require(session.view)
        view.frame = NSRect(x: 0, y: 0, width: 1180, height: 740)
        view.loadHTMLString("""
            <title>Late navigation</title>
            <style>body{display:flex;margin:0} aside{width:254px;height:100vh} main{flex:1}</style>
            <main>Page</main>
            <script>
            setTimeout(() => {
                const aside = document.createElement('aside');
                aside.innerHTML = '<a href="/c/123456">Conversation</a>';
                document.body.prepend(aside);
            }, 3200);
            </script>
            """, baseURL: Site.home)
        try await waitFor("document ready") { session.title == "Late navigation" }
        #expect(session.showsSidebar)
        #expect(session.isPreparingSidebar)
        try await waitFor("late sidebar") { session.canPresentSidebar }
        #expect(session.showsSidebar)
        #expect(!session.isPreparingSidebar)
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
                #expect(session.library.loaded.isEmpty)
                #expect(session.library.recent.isEmpty)
                return
            }
            try await Task.sleep(for: .milliseconds(250))
        }
        Issue.record("No email sign-in control at \(view.url?.host() ?? "-"), title=\(view.title ?? "-")")
    }
}
