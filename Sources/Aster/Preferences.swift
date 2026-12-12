import SwiftUI

struct Preferences: View {
    @Bindable var session: BrowserSession
    let shortcut: HotKey
    @AppStorage("menuBar") private var menuBar = false
    @AppStorage("hotKey") private var hotKey = false
    @ViewState private var confirmReset = false

    var body: some View {
        let language = session.language
        Form {
            Section {
                Picker(language.text(.language), selection: $session.languageSelection) {
                    Text(language.text(.followSystem)).tag(AppLanguage.automatic)
                    ForEach(AppLanguage.allCases.filter { $0 != .automatic }) { option in
                        Text(option.nativeName).tag(option)
                    }
                }
                Text(language.text(.languageScope)).font(.callout).foregroundStyle(.secondary)
            }
            Section(language.text(.quickAccess)) {
                Toggle(language.text(.showInMenuBar), isOn: $menuBar)
                Toggle(language.text(.useHotKey), isOn: $hotKey)
                if hotKey && shortcut.unavailable {
                    Text(language.text(.hotKeyUnavailable)).foregroundStyle(.orange)
                }
            }
            Section {
                Toggle(language.text(.useGlass), isOn: $session.usesGlassStyle)
                Text(language.text(.glassDetail))
                    .font(.callout).foregroundStyle(.secondary)
                Link(language.text(.usageRules), destination: URL(string: "https://spacexsi.com/legal/acceptable-use-policy")!)
            } header: { Text(language.text(.webAppearance)) }
            Section(language.text(.localData)) {
                LabeledContent(language.text(.recentVisits), value: session.library.recent.count.formatted(.number.locale(language.locale)))
                Button(language.text(.clearRecent)) { session.library.clearRecent() }
                    .disabled(session.library.recent.isEmpty)
                Button(language.text(.resetSiteData), role: .destructive) { confirmReset = true }
                    .disabled(session.clearing || session.files.active > 0)
                Text(language.text(.localDataDetail))
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 500, height: 620)
        .alert(language.text(.confirmReset), isPresented: $confirmReset) {
            Button(language.text(.cancel), role: .cancel) {}
            Button(language.text(.clear), role: .destructive) { Task { await session.clearData() } }
        } message: {
            Text(language.text(.resetDetail))
        }
    }
}
