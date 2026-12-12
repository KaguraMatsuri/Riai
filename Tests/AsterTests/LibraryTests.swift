import Foundation
import Testing
@testable import Aster

struct LibraryTests {
    @Test func sharedSignInRedirectsStayInsideWebKit() throws {
        // Representative redirects, with no live credentials or dependency on the order of providers.
        for route in [
            "x.com/i/oauth2/authorize", "accounts.x.ai/oauth/callback", "accounts.spacexsi.com/",
            "auth.grok.com/", "auth.grokipedia.com/", "auth.grokusercontent.com/"
        ] {
            let url = try #require(URL(string: "https://\(route)?state=fixture"))
            #expect(Site.destination(url) == .account, "Rejected sign-in route: \(route)")
            #expect(!Site.canEnhance(url))
            #expect(SidebarLink(url, "Sign in") == nil)
        }
        for bad in ["http://auth.grokipedia.com/", "https://auth.grokipedia.com:8443/",
                    "https://auth.grokipedia.com.example.org/", "https://grokipedia.com/",
                    "https://other.grokipedia.com/", "https://name@auth.grokipedia.com/"] {
            let url = try #require(URL(string: bad))
            #expect(Site.destination(url) != .account)
        }
    }

    @Test func routes() throws {
        for address in ["https://grok.com.attacker.example", "https://grok.com:8443", "http://grok.com/", "https://x.com/post"] {
            #expect(Site.destination(try #require(URL(string: address))) == .external)
        }
        for address in ["javascript:alert(1)", "file:///tmp/demo", "https://name:secret@grok.com/c/987654"] {
            #expect(Site.destination(try #require(URL(string: address))) == .block)
        }
        for address in ["https://accounts.x.ai/sign-in", "https://accounts.spacexsi.com", "https://grok.com/auth/callback"] {
            let url = try #require(URL(string: address))
            #expect(Site.destination(url) == .account)
            #expect(!Site.canEnhance(url))
        }
        #expect(Site.destination(Site.home) == .web)
        #expect(!Site.canEnhance(try #require(URL(string: "https://grok.com/?code=example"))))
        #expect(SidebarLink(URL(string: "https://grok.com/share/abcdef"), "shared") == nil)
        #expect(SidebarLink(URL(string: "https://grok.com/c/abcdef/settings"), "invalid") == nil)
        let link = try #require(SidebarLink(URL(string: "https://grok.com/project/abcdef?secret=data#foo"), " Project - Grok "))
        #expect(link.title == "Project")
        #expect(link.kind == .project)
        #expect(link.url.absoluteString == "https://grok.com/project/abcdef")
    }

    @Test @MainActor func localLibrary() throws {
        let suite = UUID().uuidString
        let store = try #require(UserDefaults(suiteName: suite))
        defer { store.removePersistentDomain(forName: suite) }
        let library = Library(defaults: store)
        for index in 0...100 {
            library.visit(try #require(SidebarLink(Site.home.appending(path: "c/convo-\(index)"), "Title")))
        }
        #expect(library.recent.count == 100)
        let last = try #require(library.recent.last)
        library.visit(last)
        #expect(library.recent.first == last)
        #expect(library.recent.count == 100)
        library.toggle(last)
        let reopened = Library(defaults: store)
        #expect(reopened.recent.isEmpty)
        #expect(reopened.favorites == [last])
        reopened.clearAll()
        #expect(Library(defaults: store).favorites.isEmpty)
    }

    @Test @MainActor func adapterValidation() {
        let row: [String: Any] = ["id": 1, "kind": "chat", "title": "Demo", "path": "/c/123456"]
        #expect(WebAdapter.decode([row])?.count == 1)
        #expect(WebAdapter.decode([row, row]) == nil)
        #expect(WebAdapter.decode([row, ["id": 2, "kind": "chat", "path": "//evil.example/c/123456", "title": "link"]]) == nil)
        #expect(WebAdapter.decode([["id": 1, "kind": "chat", "title": "auth", "path": "/auth/sign-in"]]) == nil)
        #expect(WebAdapter.decode(Array(repeating: row, count: 201)) == nil)
        #expect(WebAdapter.decode([]) == nil)
    }
}
