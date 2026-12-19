import Foundation
import WebKit

enum AIService: String, CaseIterable, Identifiable, Codable, Sendable {
    case grok = "Grok"
    case chatGPT = "ChatGPT"
    case gemini = "Gemini"
    case claude = "Claude"
    case lumo = "Lumo"

    // Lumo is opt-in. Existing installations keep the same four-service
    // experience until it is enabled in Settings.
    static let defaultCases: [AIService] = [.grok, .chatGPT, .gemini, .claude]

    var id: Self { self }
    var host: String {
        switch self {
        case .grok: "grok.com"
        case .chatGPT: "chatgpt.com"
        case .gemini: "gemini.google.com"
        case .claude: "claude.ai"
        case .lumo: "lumo.proton.me"
        }
    }

    var home: URL {
        switch self {
        case .grok: Site.home
        case .chatGPT: URL(string: "https://chatgpt.com/")!
        case .gemini: URL(string: "https://gemini.google.com/app")!
        case .claude: URL(string: "https://claude.ai/new")!
        case .lumo: URL(string: "https://lumo.proton.me/")!
        }
    }

    var signIn: URL {
        switch self {
        case .grok: Site.signIn
        case .chatGPT: URL(string: "https://chatgpt.com/auth/login")!
        case .gemini: URL(string: "https://accounts.google.com/ServiceLogin?continue=https%3A%2F%2Fgemini.google.com%2Fapp")!
        case .claude: URL(string: "https://claude.ai/login")!
        case .lumo: URL(string: "https://account.proton.me/lumo")!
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
        case .lumo: identifier = "C4D1D39E-1A0E-4A7B-8F94-5E2C7A1F6B20"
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
        host.wholeMatch(of: /(?:accounts|consent)\.google\.(?:cat|(?:(?:co|com)\.)?[a-z]{2})/) != nil
    }

    // Match an identity service label on an exact provider domain. Never trust
    // arbitrary subdomains, user content, or a URL just because it carries a code.
    private func isIdentityHost(_ host: String) -> Bool {
        if host == "accounts.google.com" || host == "consent.google.com" || Self.isRegionalGoogleAccount(host) {
            return true
        }
        if self != .gemini, ["appleid.apple.com", "account.apple.com"].contains(host) {
            return true
        }
        let domains: [String]
        switch self {
        case .grok:
            if host == "auth.grokusercontent.com" { return true }
            domains = ["x.ai", "spacexsi.com", "grok.com", "grokipedia.com"]
        case .chatGPT:
            if ["auth0.openai.com", "setup.auth.openai.com", "login.microsoftonline.com",
                "login.live.com", "account.live.com"].contains(host) { return true }
            domains = ["openai.com", "chatgpt.com"]
        case .claude:
            domains = ["anthropic.com", "claude.ai"]
        case .gemini:
            return false
        case .lumo:
            if host == "account.proton.me" { return true }
            domains = ["proton.me", "lumo.proton.me"]
        }
        let labels = host.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false)
        return labels.count == 2 && ["auth", "accounts", "login", "signin", "sso", "oauth"].contains(labels[0])
            && domains.contains(String(labels[1]))
    }

    // Shared with the document-start guard so an intermediate consent page
    // cannot be styled or mistaken for the end of an authentication flow.
    static let accountPaths = [
        "login", "sign-in", "signin", "sign-up", "signup", "auth", "oauth", "logout",
        "callback", "sso", "verify", "magic-link", "consent-bridge", "api/auth"
    ]

    // A shared identity provider never becomes a conversation or media origin.
    func destination(_ url: URL) -> Site.Destination {
        guard let scheme = url.scheme?.lowercased(), ["https", "http"].contains(scheme),
              let host = url.host()?.lowercased(), !host.isEmpty, url.user == nil, url.password == nil
        else { return .block }
        guard scheme == "https", url.port == nil || url.port == 443 else { return .external }
        let path = url.path.lowercased()
        func matches(_ routes: [String]) -> Bool {
            routes.contains { path == "/" + $0 || path.hasPrefix("/" + $0 + "/") }
        }
        if host == self.host { return matches(Self.accountPaths) ? .account : .web }
        if isIdentityHost(host) { return .account }
        if self == .grok {
            if ["x.com", "api.x.com", "twitter.com", "api.twitter.com"].contains(host),
               matches(["i/oauth", "i/oauth2", "oauth", "oauth2", "i/flow/login", "account/access", "login"]) {
                return .account
            }
            if host == "github.com", matches(["login", "session", "sessions"]) { return .account }
        }
        return .external
    }
}
