import Foundation

enum AppLanguage: String, CaseIterable, Identifiable {
    case automatic
    case simplifiedChinese = "zh-Hans"
    case traditionalChinese = "zh-Hant"
    case english = "en"
    case americanEnglish = "en-US"
    case britishEnglish = "en-GB"
    case japanese = "ja"
    case german = "de"
    case spanish = "es"
    case swedish = "sv"
    case greek = "el"

    var id: Self { self }

    var nativeName: String {
        switch self {
        case .automatic: return ""
        case .simplifiedChinese: return "简体中文"
        case .traditionalChinese: return "繁體中文"
        case .english: return "English"
        case .americanEnglish: return "English (US)"
        case .britishEnglish: return "English (UK)"
        case .japanese: return "日本語"
        case .german: return "Deutsch"
        case .spanish: return "Español"
        case .swedish: return "Svenska"
        case .greek: return "Ελληνικά"
        }
    }

    static func detect(from preferredLanguages: [String]) -> Self {
        for tag in preferredLanguages {
            let language = Locale.Language(identifier: tag)
            switch language.languageCode?.identifier {
            case "zh": return language.script == .hanTraditional ? .traditionalChinese : .simplifiedChinese
            case "en":
                switch language.region?.identifier {
                case "US": return .americanEnglish
                case "GB": return .britishEnglish
                default: return .english
                }
            case "ja": return .japanese
            case "de": return .german
            case "es": return .spanish
            case "sv": return .swedish
            case "el": return .greek
            default: continue
            }
        }
        return .english
    }

    var locale: Locale { Locale(identifier: localizationIDForFormatting) }

    private var localizationIDForFormatting: String {
        self == .automatic ? Self.english.rawValue : rawValue
    }

    private var stringsID: String {
        self == .americanEnglish ? Self.english.rawValue : localizationIDForFormatting
    }

    private static let bundles: [String: Bundle] = {
        // The .app carries standard .lproj folders. SwiftPM builds use its resource bundle.
        let main = Bundle.main
        let root = main.path(forResource: "App", ofType: "strings", inDirectory: nil,
                             forLocalization: "en") == nil ? Bundle.module : main
        return Dictionary(uniqueKeysWithValues: Set(allCases.map(\.stringsID)).compactMap { id in
            for name in [id, id.lowercased()] {
                if let url = root.url(forResource: name, withExtension: "lproj"),
                   let bundle = Bundle(url: url) { return (id, bundle) }
            }
            return nil
        })
    }()

    func text(_ key: AppText) -> String {
        let fallback = Self.bundles["en"]?.localizedString(forKey: key.rawValue, value: nil, table: "App")
        return Self.bundles[stringsID]?.localizedString(forKey: key.rawValue, value: fallback, table: "App")
            ?? fallback ?? key.rawValue
    }

    func text(_ key: AppText, inserting argument: String) -> String {
        String(format: text(key), locale: locale, arguments: [argument])
    }
}

enum AppText: String, CaseIterable {
    case language, followSystem
    case workspace, splitView, addPane, showAll, stack, sideBySide, moveFirst, expand, restoreLayout, hidePane
    case newChat, browse, searchGrok, back, forward, reload, toggleSidebar, useGlass
    case openInBrowser, zoomIn, zoomOut, actualSize, localFavorites, noFavorites
    case showApp, settings, quit, opening, clearingSiteData, signInBlocked, signInBlockedDetail
    case returnHome, signInAgain, pageUnavailable, removeFavorite, addFavorite, shareAddress, shareHelp
    case activeDownloads, showInFinder, close, savedFile, saveFailed, downloadFailed
    case quickAccess, showInMenuBar, useHotKey, hotKeyUnavailable
    case webAppearance, localData, recentVisits, clearRecent
    case resetWorkspace, resetSettings, dragPane
    case resetSiteData, confirmReset, cancel, clear, resetDetail
    case signIn, signInFailed, continueSignIn, pageProcessExited, ok, untitledChat, untitledProject
    case softwareUpdate, autoUpdates, checkUpdates, checkingUpdates, downloadingUpdate, verifyingUpdate
    case updateReady, updatingApp, currentVersion, updateFailed, tryAgain, installRestart, later, openInstaller
}
