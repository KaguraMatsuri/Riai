import Foundation
import Testing
@testable import Aster

struct LibraryTests {
    @Test func sharedSignInRedirectsStayInsideWebKit() throws {
        // Representative redirects, with no live credentials or dependency on the order of providers.
        for route in [
            "x.com/i/oauth2/authorize", "accounts.x.ai/oauth/callback", "accounts.spacexsi.com/",
            "auth.x.ai/", "auth.x.ai/oauth/callback", "auth.spacexsi.com/callback",
            "github.com/login/oauth/authorize", "github.com/sessions/two-factor", "grok.com/consent-bridge",
            "auth.grok.com/", "auth.grokipedia.com/", "auth.grokusercontent.com/"
        ] {
            let url = try #require(URL(string: "https://\(route)?state=fixture"))
            #expect(Site.destination(url) == .account, "Rejected sign-in route: \(route)")
            #expect(SidebarLink(url, "Sign in") == nil)
        }
        for bad in ["http://auth.grokipedia.com/", "https://auth.grokipedia.com:8443/",
                    "https://auth.grokipedia.com.example.org/", "https://grokipedia.com/",
                    "https://other.grokipedia.com/", "https://name@auth.grokipedia.com/"] {
            let url = try #require(URL(string: bad))
            #expect(Site.destination(url) != .account)
        }
    }

    @Test func identityHostsAreScopedToTheirService() throws {
        for (service, host) in [(AIService.grok, "auth.x.ai"), (.grok, "login.grok.com"),
                                (.chatGPT, "accounts.openai.com"), (.chatGPT, "setup.auth.openai.com"),
                                (.claude, "login.anthropic.com"), (.claude, "accounts.claude.ai"),
                                (.gemini, "consent.google.com")] {
            let callback = try #require(URL(string: "https://\(host):443/return?code=fixture"))
            #expect(service.destination(callback) == .account)
            #expect(AIService.matching(callback) == nil)
            for other in AIService.allCases where other != service && service != .gemini {
                #expect(other.destination(callback) == .external)
            }
            for invalid in ["http://\(host)/", "https://\(host):444/", "https://user@\(host)/",
                            "https://\(host).example.org/", "https://untrusted.\(host)/"] {
                #expect(service.destination(try #require(URL(string: invalid))) != .account)
            }
        }
        for host in ["other.x.ai", "authx.ai", "accounts.x.ai.evil.org", "login.grokusercontent.com"] {
            #expect(Site.destination(try #require(URL(string: "https://\(host)/"))) == .external)
        }
    }

    @Test func routes() throws {
        for address in ["https://grok.com.attacker.example", "https://grok.com:8443", "http://grok.com/", "https://x.com/post",
                        "https://github.com/KaguraMatsuri/Riai", "https://github.com/login-fake", "https://x.com/login-fake"] {
            #expect(Site.destination(try #require(URL(string: address))) == .external)
        }
        for address in ["javascript:alert(1)", "file:///tmp/demo", "https://name:secret@grok.com/c/987654"] {
            #expect(Site.destination(try #require(URL(string: address))) == .block)
        }
        for address in ["https://accounts.x.ai/sign-in", "https://accounts.spacexsi.com", "https://grok.com/auth/callback"] {
            let url = try #require(URL(string: address))
            #expect(Site.destination(url) == .account)
        }
        #expect(Site.destination(Site.home) == .web)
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
}
