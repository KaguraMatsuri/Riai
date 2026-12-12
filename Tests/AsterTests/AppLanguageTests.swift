import Foundation
import Testing
@testable import Aster

struct AppLanguageTests {
    @Test func detectsPreferredLanguageAndRegionalVariant() {
        #expect(AppLanguage.detect(from: ["fr-FR", "zh-Hant-HK", "en-US"]) == .traditionalChinese)
        #expect(AppLanguage.detect(from: ["zh-TW"]) == .traditionalChinese)
        #expect(AppLanguage.detect(from: ["zh-Hans-TW"]) == .simplifiedChinese)
        #expect(AppLanguage.detect(from: ["zh-CN"]) == .simplifiedChinese)
        #expect(AppLanguage.detect(from: ["en-GB"]) == .britishEnglish)
        #expect(AppLanguage.detect(from: ["en_US"]) == .americanEnglish)
        #expect(AppLanguage.detect(from: ["en-CA"]) == .english)
        #expect(AppLanguage.detect(from: ["es-419"]) == .spanish)
        #expect(AppLanguage.detect(from: ["sv-SE"]) == .swedish)
        #expect(AppLanguage.detect(from: ["fr-FR"]) == .english)
    }

    @Test(arguments: [
        (AppLanguage.simplifiedChinese, "语言"), (.traditionalChinese, "語言"),
        (.english, "Language"), (.americanEnglish, "Language"), (.britishEnglish, "Language"),
        (.japanese, "言語"), (.german, "Sprache"), (.spanish, "Idioma"),
        (.swedish, "Språk"), (.greek, "Γλώσσα")
    ])
    func loadsLanguageResources(_ sample: (AppLanguage, String)) {
        let (language, label) = sample
        #expect(language.text(.language) == label)
        #expect(language.text(.savedFile, inserting: "100% α.txt").contains("100% α.txt"))
        #expect(language.text(.signInBlockedDetail, inserting: "example.com").contains("example.com"))
    }

    @Test @MainActor func overridePersistsAndAutomaticFollowsPreferences() throws {
        let name = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set(["en-GB"], forKey: "AppleLanguages")
        let session = BrowserSession(dataStore: .nonPersistent(), defaults: defaults)
        #expect(session.language == .britishEnglish)
        #expect(session.language.text(.localFavorites) == "Local Favourites")
        session.start(at: nil)
        defer { session.shutDown() }
        let webView = try #require(session.view)
        session.languageSelection = .german
        #expect(session.view === webView)
        #expect(session.language.text(.language) == "Sprache")
        #expect(defaults.stringArray(forKey: "AppleLanguages") == ["en-GB"])
        let reopened = BrowserSession(dataStore: .nonPersistent(), defaults: defaults)
        #expect(reopened.language == .german)
        reopened.languageSelection = .automatic
        #expect(reopened.language == .britishEnglish)
        defaults.set(["el-GR"], forKey: "AppleLanguages")
        reopened.refreshAutomaticLanguage()
        #expect(reopened.language == .greek)
    }
}
