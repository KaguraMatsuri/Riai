import Foundation
import Observation

enum Site {
    static let home = URL(string: "https://grok.com/")!
    static let signIn = URL(string: "https://grok.com/sign-in?return_to=%2F")!
    static let imagine = URL(string: "https://grok.com/imagine")!

    enum Destination { case web, account, external, block }

    static func destination(_ url: URL) -> Destination {
        guard let scheme = url.scheme?.lowercased(), ["https", "http"].contains(scheme),
              let host = url.host()?.lowercased(), !host.isEmpty, url.user == nil, url.password == nil
        else { return .block }
        guard scheme == "https", url.port == nil || url.port == 443 else { return .external }
        switch host {
        case "grok.com":
            let first = url.pathComponents.dropFirst().first?.lowercased()
            if let first, ["login", "sign-in", "sign-up", "auth", "oauth", "logout", "callback"].contains(first) {
                return .account
            }
            return .web
        // Shared sign-in can visit each service's authentication host before returning to Grok.
        // https://docs.grok.com/x-subscription/sign-in-domains
        case "accounts.x.ai", "accounts.spacexsi.com", "auth.grok.com",
             "auth.grokusercontent.com", "auth.grokipedia.com", "appleid.apple.com", "account.apple.com":
            return .account
        case "x.com", "api.x.com", "twitter.com", "api.twitter.com":
            if ["/i/oauth", "/oauth/", "/i/flow/login", "/login"].contains(where: url.path.hasPrefix) {
                return .account
            }
            return .external
        default: return .external
        }
    }

    static func canEnhance(_ url: URL) -> Bool {
        guard destination(url) == .web, url.fragment == nil else { return false }
        let parameters = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        guard parameters.allSatisfy({ ["rid", "ref", "model", "tab"].contains($0.name) }) else { return false }
        return url.path == "/" || url.path.isEmpty || ["/imagine", "/library", "/projects", "/history", "/files", "/tasks"].contains(url.path) || item(url) != nil
    }

    // Only retain known resource paths. Never persist authentication queries or fragments.
    static func item(_ url: URL) -> (url: URL, kind: SidebarLink.Kind)? {
        guard destination(url) == .web else { return nil }
        let parts = url.pathComponents
        guard parts.count == 3, parts[2].wholeMatch(of: /[a-zA-Z0-9_-]{6,128}/) != nil else { return nil }
        let kind: SidebarLink.Kind
        switch parts[1] {
        case "c", "chat": kind = .chat
        case "project", "projects": kind = .project
        default: return nil
        }
        let clean = home.appending(path: parts[1]).appending(path: parts[2])
        guard url.path == clean.path else { return nil }
        return (clean, kind)
    }

    static func title(_ source: String?) -> String {
        let plain = (source ?? "").split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        let cleaned = plain.replacing(/\s+[-–—|]\s+Grok$/, with: "")
        return String(cleaned.prefix(150))
    }
}

struct SidebarLink: Identifiable, Equatable, Codable, Sendable {
    enum Kind: String, Codable { case chat, project }
    let url: URL
    let title: String
    let kind: Kind
    var id: URL { url }

    init?(_ url: URL?, _ title: String?) {
        guard let url, let item = Site.item(url) else { return nil }
        self.url = item.url
        kind = item.kind
        let name = Site.title(title)
        self.title = name.isEmpty || name == "Grok" ? (item.kind == .chat ? "未命名对话" : "未命名项目") : name
    }
}

@MainActor @Observable
final class Library {
    private(set) var recent: [SidebarLink] = []
    private(set) var favorites: [SidebarLink] = []
    private(set) var loaded: [NavigationRow] = []
    @ObservationIgnored private let defaults: UserDefaults
    private static let key = "favorites.v1"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.key), let saved = try? JSONDecoder().decode([SidebarLink].self, from: data) {
            favorites = saved.compactMap { SidebarLink($0.url, $0.title) }
        }
    }

    func visit(_ link: SidebarLink) {
        guard recent.first != link else { return }
        recent.removeAll { $0.id == link.id }
        recent.insert(link, at: 0)
        if recent.count > 100 { recent.removeLast() }
    }

    func toggle(_ link: SidebarLink) {
        if favorites.contains(where: { $0.id == link.id }) {
            favorites.removeAll { $0.id == link.id }
        } else {
            favorites.insert(link, at: 0)
        }
        defaults.set(try? JSONEncoder().encode(favorites), forKey: Self.key)
    }

    func replaceLoaded(_ links: [NavigationRow]) {
        if loaded != links { loaded = links }
    }

    func clearRecent() { recent.removeAll() }

    func clearAll() {
        recent.removeAll()
        loaded.removeAll()
        favorites.removeAll()
        defaults.removeObject(forKey: Self.key)
    }
}
