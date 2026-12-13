import Foundation
import WebKit

enum AIService: String, CaseIterable, Identifiable, Codable, Sendable {
    case grok = "Grok"
    case chatGPT = "ChatGPT"
    case gemini = "Gemini"
    case claude = "Claude"

    var id: Self { self }
    var host: String {
        switch self {
        case .grok: "grok.com"
        case .chatGPT: "chatgpt.com"
        case .gemini: "gemini.google.com"
        case .claude: "claude.ai"
        }
    }

    var home: URL {
        switch self {
        case .grok: Site.home
        case .chatGPT: URL(string: "https://chatgpt.com/")!
        case .gemini: URL(string: "https://gemini.google.com/app")!
        case .claude: URL(string: "https://claude.ai/new")!
        }
    }

    var signIn: URL {
        switch self {
        case .grok: Site.signIn
        case .chatGPT: URL(string: "https://chatgpt.com/auth/login")!
        case .gemini: URL(string: "https://accounts.google.com/ServiceLogin?continue=https%3A%2F%2Fgemini.google.com%2Fapp")!
        case .claude: URL(string: "https://claude.ai/login")!
        }
    }

    // Never rotate these identifiers on upgrade. Grok keeps the original profile.
    @MainActor func websiteDataStore() -> WKWebsiteDataStore {
        let identifier: String
        switch self {
        case .grok: return .default()
        case .chatGPT: identifier = "1EE82A65-38F2-4961-92A5-24DC4EC44D8D"
        case .gemini: identifier = "997A747B-58D9-40FA-9D38-574C5966AE9A"
        case .claude: identifier = "3AEA954F-62E1-466A-8CA1-B531432E0E45"
        }
        return WKWebsiteDataStore(forIdentifier: UUID(uuidString: identifier)!)
    }

    static func matching(_ url: URL) -> Self? {
        let host = url.host()?.lowercased()
        return allCases.first { $0.host == host && $0.destination(url) == .web }
    }

    // A regional suffix describes a possible redirect, not proof of ownership.
    // BrowserSession also requires a Google login in this particular web view.
    static func isRegionalGoogleAccount(_ host: String) -> Bool {
        host.wholeMatch(of: /accounts\.google\.(?:cat|(?:(?:co|com)\.)?[a-z]{2})/) != nil
    }

    // A shared identity provider never becomes a conversation or media origin.
    func destination(_ url: URL) -> Site.Destination {
        guard let scheme = url.scheme?.lowercased(), ["https", "http"].contains(scheme),
              let host = url.host()?.lowercased(), !host.isEmpty, url.user == nil, url.password == nil
        else { return .block }
        guard scheme == "https", url.port == nil || url.port == 443 else { return .external }
        if host == self.host {
            let path = url.path.lowercased()
            let first = url.pathComponents.dropFirst().first?.lowercased() ?? ""
            if ["login", "sign-in", "signin", "sign-up", "signup", "auth", "oauth", "logout", "callback",
                "sso", "verify", "magic-link"].contains(first) || path.hasPrefix("/api/auth/") {
                return .account
            }
            return .web
        }
        if host == "accounts.google.com" || Self.isRegionalGoogleAccount(host) { return .account }
        if self != .gemini, ["appleid.apple.com", "account.apple.com"].contains(host) {
            return .account
        }
        switch self {
        case .grok:
            if ["accounts.x.ai", "accounts.spacexsi.com", "auth.grok.com", "auth.grokusercontent.com",
                "auth.grokipedia.com"].contains(host) { return .account }
            if ["x.com", "api.x.com", "twitter.com", "api.twitter.com"].contains(host),
               ["/i/oauth", "/oauth/", "/i/flow/login", "/login"].contains(where: url.path.hasPrefix) {
                return .account
            }
        case .chatGPT:
            if ["auth.openai.com", "auth0.openai.com", "setup.auth.openai.com", "login.microsoftonline.com",
                "login.live.com", "account.live.com", "auth.chatgpt.com"].contains(host) { return .account }
        case .gemini:
            if host == "consent.google.com" { return .account }
        case .claude:
            if ["auth.anthropic.com", "accounts.anthropic.com", "auth.claude.ai"].contains(host) { return .account }
        }
        return .external
    }
}
