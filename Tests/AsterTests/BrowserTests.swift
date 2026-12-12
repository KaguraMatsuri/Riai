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
        view.frame = NSRect(x: 0, y: 0, width: 1050, height: 700)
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
        _ = try await view.evaluateJavaScript("document.querySelector('aside a').textContent='Renamed'; void 0")
        try await waitFor("rename") { session.library.loaded.first?.title == "Renamed" }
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
        for _ in 0..<40 {
            if try await view.evaluateJavaScript("!!document.querySelector('textarea, [contenteditable=true], [role=textbox]')") as? Bool == true {
                print("Public composer ready in \(start.duration(to: .now))")
                return
            }
            try await Task.sleep(for: .milliseconds(250))
        }
        Issue.record("No public composer found in WKWebView. Page title: \(view.title ?? "-")")
    }
}
