import Foundation
import SwiftUI
import Testing
import WebKit
@testable import Riai

// Send a Finder-style drag to WebKit without moving the pointer, showing a
// window or writing to the user's clipboard. Only the local fixture gets files.
private final class FileDrag: NSObject, NSDraggingInfo {
    @MainActor var draggingDestinationWindow: NSWindow?
    @MainActor let draggingPasteboard = NSPasteboard.withUniqueName()
    @MainActor var draggingLocation = NSPoint.zero
    @MainActor var draggedImageLocation: NSPoint { draggingLocation }
    @MainActor var draggingSourceOperationMask: NSDragOperation { .copy }
    @MainActor var draggingSource: Any? { nil }
    @MainActor var draggingSequenceNumber: Int { ObjectIdentifier(self).hashValue }
    var numberOfValidItemsForDrop = 0
    var draggingFormation: NSDraggingFormation = .default
    var animatesToDestination = false
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }
    var draggedImage: NSImage? { nil }
    func resetSpringLoading() {}
    @MainActor func slideDraggedImage(to point: NSPoint) {}
    @MainActor func enumerateDraggingItems(options: NSDraggingItemEnumerationOptions, for view: NSView?,
        classes: [AnyClass], searchOptions: [NSPasteboard.ReadingOptionKey: Any],
        using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
}

@Suite(.serialized) @MainActor
struct BrowserTests {
    private func waitFor(_ description: String, seconds: Int = 8,
                         until condition: @MainActor () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(seconds)
        while !condition() {
            guard ContinuousClock.now < deadline else {
                throw NSError(domain: "RiaiTests", code: 1, userInfo: [NSLocalizedDescriptionKey: "Timed out: \(description)"])
            }
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    @Test func attachmentDownloadsUseWebKitAndHonorSaveSelection() async throws {
        _ = NSApplication.shared
        let manager = FileManager.default
        let folder = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try manager.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? manager.removeItem(at: folder) }
        let session = BrowserSession(service: .chatGPT, dataStore: .nonPersistent())
        session.start(at: nil)
        defer { session.shutDown() }
        let web = try #require(session.view)
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.contentView = web
        defer { panel.close() }
        web.loadHTMLString("""
            <title>Attachment</title><a download="sample.mp4">Video</a>
            <script>
            const link = document.querySelector('a');
            link.href = URL.createObjectURL(new Blob([new Uint8Array([0,1,2,128,255])], {type:'video/mp4'}));
            </script>
            """, baseURL: session.service.home)
        try await waitFor("attachment") { web.title == "Attachment" && !web.isLoading }
        let output = folder.appendingPathComponent("video.mp4")
        let files = session.files
        var selections = 0
        files.chooseOutput = { _, name in
            #expect(name == "sample.mp4")
            selections += 1
            if selections == 1 { return nil }
            if selections == 4 { return folder.appendingPathComponent("missing/video.mp4") }
            return output
        }
        for attempt in 1...4 {
            files.message = nil
            if attempt == 3 { try Data([99]).write(to: output) }
            _ = try await web.evaluateJavaScript("link.click()")
            try await waitFor("destination") { selections == attempt }
            if attempt == 1 {
                #expect(files.active == 0 && files.message == nil && !manager.fileExists(atPath: output.path))
                continue
            }
            try await waitFor("transfer") { files.active == 0 && files.message != nil }
            if attempt == 4 {
                guard case .saveFailed = files.message else { Issue.record("Expected failed save"); return }
                #expect(files.lastSaved == nil)
            } else {
                #expect(files.lastSaved == output)
            }
            #expect(try Data(contentsOf: output) == Data([0,1,2,128,255]))
            #expect(try manager.contentsOfDirectory(atPath: folder.path) == ["video.mp4"])
        }
    }

    private func dropFiles(in web: WKWebView, names: [String]) async throws -> [String] {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let files = try names.map { name in
            let url = folder.appendingPathComponent(name)
            try Data("contents of \(name)".utf8).write(to: url)
            return url as NSURL
        }
        let drag = FileDrag()
        defer { drag.draggingPasteboard.releaseGlobally() }
        let window = try #require(web.window)
        drag.draggingDestinationWindow = window
        drag.draggingLocation = web.convert(NSPoint(x: web.bounds.midX, y: web.bounds.midY), to: nil)
        let content = try #require(window.contentView)
        let location = content.superview?.convert(drag.draggingLocation, from: nil) ?? drag.draggingLocation
        let hit = try #require(content.hitTest(location))
        try #require(hit === web || hit.isDescendant(of: web))
        drag.numberOfValidItemsForDrop = files.count
        try #require(drag.draggingPasteboard.writeObjects(files))
        _ = web.draggingEntered(drag)
        // WebKit replies to draggingUpdated asynchronously from its web process.
        for _ in 0..<2 {
            _ = web.draggingUpdated(drag)
            _ = try await web.evaluateJavaScript("document.readyState")
        }
        guard !web.draggingUpdated(drag).isEmpty, web.prepareForDragOperation(drag) else {
            web.draggingExited(drag)
            return []
        }
        // The native drop can return before WebKit grants the page file access.
        let title = UUID().uuidString
        _ = try await web.evaluateJavaScript("""
            window.addEventListener('drop', () => document.title = '\(title)', {capture:true, once:true})
            """)
        try #require(web.performDragOperation(drag))
        try await waitFor("WebKit file delivery") { web.title == title }
        let contents = try await web.callAsyncJavaScript("""
            return await Promise.all(window.received.map(f => f.text()))
            """, arguments: [:], in: nil, contentWorld: .page)
        return try #require(contents as? [String])
    }

    @Test func fileDropReachesOnlyTheTargetComposer() async throws {
        _ = NSApplication.shared
        let frame = NSRect(x: 0, y: 0, width: 1080, height: 600)
        let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        defer { panel.close() }
        let fixtures: [(AIService, String)] = [
            (.grok, """
                <main id="grok-content-area"><div role="presentation">
                    <form><textarea>draft</textarea></form><input hidden id="attach" type="file" multiple>
                </div></main>
                """),
            (.chatGPT, """
                <main data-slot="conversation"></main><footer><form>
                    <textarea id="mobile-composer-prompt">draft</textarea>
                    <input hidden type="file" accept="image/*" multiple>
                    <input hidden id="attach" type="file" multiple>
                    <input hidden type="file" accept="image/*" capture>
                </form></footer>
                """),
            (.gemini, """
                <main><chat-window><input-area-v2><rich-textarea><div contenteditable="true">draft</div></rich-textarea>
                    <uploader><images-files-uploader><input id="attach" type="file" accept=".txt,text/csv,.csv" multiple>
                    </images-files-uploader><input type="file" accept="image/*,video/*" multiple>
                    <input type="file" accept=".txt,text/csv,.csv" multiple></uploader>
                </input-area-v2></chat-window></main>
                """),
            (.claude, """
                <main><form><div class="ProseMirror" contenteditable="true">draft</div>
                    <input type="file" id="attach" multiple hidden>
                </form></main>
                """)
        ]
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = WorkspaceModel(defaults: defaults, temporary: true)
        model.showAll()
        let sessions = model.visible.map { model.session($0) }
        defer { sessions.forEach { $0.shutDown() } }
        sessions.forEach { $0.start(at: nil) }
        let host = NSHostingView(rootView: PaneGrid(model: model))
        panel.contentView = host
        try await waitFor("four panes") {
            host.layoutSubtreeIfNeeded()
            return sessions.count == 4 && sessions.allSatisfy { $0.view?.window === panel && $0.view?.bounds.isEmpty == false }
        }
        for (service, html) in fixtures {
            let web = try #require(model.session(service).view)
            web.loadHTMLString("""
                <title>Ready</title><style>body{margin:0}main{height:70vh}</style>
                <aside><input type="file" multiple hidden></aside>
                \(html)
                <script>
                window.received=[]; window.actions=[];
                document.addEventListener('submit', e=>{e.preventDefault(); actions.push('submit')});
                document.addEventListener('change', e=>{
                    actions.push(e.target.id); received.push(...e.target.files)
                });
                </script>
                """, baseURL: service.home)
            try await waitFor("drop fixture") { !web.isLoading && web.title == "Ready" }
        }
        for (index, session) in sessions.enumerated() {
            let web = try #require(session.view)
            let files = ["第一份.txt", "second.csv"]
            let received = try await dropFiles(in: web, names: files)
            #expect(received == files.map { "contents of \($0)" })
            let state = try await web.evaluateJavaScript("""
                const editor = document.querySelector('textarea,[contenteditable]');
                [editor.value ?? editor.textContent,...actions,...received.map(file=>file.name)]
                """)
            #expect(state as? [String] == ["draft", "attach"] + files)
            for (otherIndex, other) in sessions.enumerated() {
                let changes = try await other.view?.evaluateJavaScript("actions.length") as? Int
                #expect(changes == (otherIndex <= index ? 1 : 0))
            }
        }
    }

    @Test func fileDropDefersToTheSiteAndChecksTheCurrentInput() async throws {
        _ = NSApplication.shared
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(false, forKey: "styleSidebar")
        let session = BrowserSession(service: .chatGPT, dataStore: .nonPersistent(), defaults: defaults)
        session.start(at: nil)
        defer { session.shutDown() }
        let web = try #require(session.view)
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 900, height: 640),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.contentView = web
        defer { panel.close() }
        web.loadHTMLString("""
            <title>Ready</title><style>body{margin:0} main{height:90vh}</style>
            <main><form><textarea id="prompt-textarea">draft</textarea>
                <input hidden type="file" multiple>
            </form></main>
            <script>
            window.received=[]; window.actions=[];
            document.addEventListener('change', e=>{
                actions.push('fallback'); received.push(...e.target.files)
            });
            // A site can mount its own listeners on window after document start.
            window.addEventListener('dragover', e=>e.preventDefault(), {once:true});
            window.addEventListener('drop', e=>{
                e.preventDefault(); actions.push('native'); received.push(...e.dataTransfer.files)
            }, {once:true});
            </script>
            """, baseURL: session.service.home)
        try await waitFor("site drop handler") { web.title == "Ready" && !web.isLoading }
        let native = try await dropFiles(in: web, names: ["native.txt"])
        #expect(native == ["contents of native.txt"])
        #expect(try await web.evaluateJavaScript("actions") as? [String] == ["native"])

        // Re-render the form as a single-file picker. Neither an unsupported
        // extension nor a batch may be handed to that input even in part.
        _ = try await web.evaluateJavaScript("""
            received.length = 0;
            document.querySelector('input').outerHTML = '<input hidden type="file" accept=".txt">';
            """)
        #expect(try await dropFiles(in: web, names: ["one.txt","two.txt"]).isEmpty)
        #expect(try await dropFiles(in: web, names: ["one.csv"]).isEmpty)
        let single = try await dropFiles(in: web, names: ["one.TXT"])
        #expect(single == ["contents of one.TXT"])
        #expect(try await web.evaluateJavaScript("actions") as? [String] == ["native","fallback"])

        for change in [
            "document.querySelector('input').disabled = true",
            "document.querySelector('input').outerHTML = '<input type=file hidden><input type=file hidden>'",
            "document.querySelector('input').remove(); document.querySelector('main').role = 'dialog'",
            "document.querySelector('main').removeAttribute('role'); history.pushState({},'', '/auth/login')"
        ] {
            _ = try await web.evaluateJavaScript("received.length = 0; \(change)")
            #expect(try await dropFiles(in: web, names: ["skip.txt"]).isEmpty)
            #expect(try await web.evaluateJavaScript("actions") as? [String] == ["native","fallback"])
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

    @Test(.enabled(if: ProcessInfo.processInfo.environment["RIAI_LIVE_TEST"] == "1"))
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

    @Test(.enabled(if: ProcessInfo.processInfo.environment["RIAI_LIVE_TEST"] == "1"))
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

    @Test(.enabled(if: ProcessInfo.processInfo.environment["RIAI_LIVE_TEST"] == "1"))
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

extension BrowserTests {
    @Test func retryTargetsAreCanonicalAndLocal() throws {
        for site in AIService.allCases {
            let session = BrowserSession(service: site, dataStore: .nonPersistent())
            #expect(session.canRetryPage(site.home))
            #expect(!session.canRetryPage(site.signIn))
            for suffix in ["?code=1", "#callback", "/auth/callback", "/api/download", "/c/123456?token=1"] {
                let target = try #require(URL(string: "https://\(site.host)\(suffix)"))
                #expect(!session.canRetryPage(target))
            }
            #expect(session.canRetryPage(Site.imagine) == (site == .grok))
        }
    }

    @Test func lateNavigationFailureCannotCoverNewDocument() async throws {
        let session = BrowserSession(dataStore: .nonPersistent())
        session.start(at: nil)
        defer { session.shutDown() }
        let web = try #require(session.view)
        let first = try #require(web.loadHTMLString("<title>A</title>", baseURL: Site.home))
        try await waitFor("A") { session.title == "A" && !web.isLoading }
        web.loadHTMLString("<title>B</title>", baseURL: Site.home)
        try await waitFor("B") { session.title == "B" && !web.isLoading }
        session.webView(web, didFailProvisionalNavigation: first, withError: URLError(.networkConnectionLost))
        #expect(session.failure == nil && session.canToggleSidebar)
    }
}
