import SwiftUI

struct Preferences: View {
    @Bindable var model: WorkspaceModel
    let shortcut: HotKey
    let updater: SoftwareUpdate
    @Environment(\.openWindow) private var openWindow
    @AppStorage("automaticUpdates") private var automaticUpdates = true
    @AppStorage("menuBar") private var menuBar = false
    @AppStorage("hotKey") private var hotKey = false
    @ViewState private var confirmReset = false

    var body: some View {
        let language = model.language
        Form {
            Section {
                Picker(language.text(.language), selection: $model.languageSelection) {
                    Text(language.text(.followSystem)).tag(AppLanguage.automatic)
                    ForEach(AppLanguage.allCases.filter { $0 != .automatic }) { option in
                        Text(option.nativeName).tag(option)
                    }
                }
            }
            Section(language.text(.quickAccess)) {
                Toggle(language.text(.showInMenuBar), isOn: $menuBar)
                Toggle(language.text(.useHotKey), isOn: $hotKey)
                if hotKey && shortcut.unavailable {
                    Text(language.text(.hotKeyUnavailable)).foregroundStyle(.orange)
                }
            }
            Section {
                Toggle(language.text(.useGlass), isOn: $model.usesGlassStyle)
            } header: { Text(language.text(.webAppearance)) }
            Section {
                Toggle(AIService.lumo.rawValue, isOn: Binding(
                    get: { model.isEnabled(.lumo) },
                    set: { model.setEnabled(.lumo, $0) }
                ))
                List {
                    ForEach(model.serviceOrder) { service in
                        Text(service.rawValue)
                    }
                    .onMove { offsets, destination in
                        model.moveService(from: offsets, to: destination)
                    }
                }
                .listStyle(.inset)
                .frame(height: 180)
            }
            Section(language.text(.workspace)) {
                Button(language.text(.resetWorkspace)) { model.resetWorkspace() }
                Button(language.text(.resetSettings)) { model.resetSettings() }
            }.disabled(model.clearing)
            Section(language.text(.softwareUpdate)) {
                Toggle(language.text(.autoUpdates), isOn: $automaticUpdates)
                LabeledContent("Riai \(updater.version)") {
                    Button(language.text(.checkUpdates)) {
                        updater.check { openWindow(id: "software-update") }
                    }
                }
            }
            Section(language.text(.localData)) {
                LabeledContent(language.text(.recentVisits), value: model.library.recent.count.formatted(.number.locale(language.locale)))
                Button(language.text(.clearRecent)) { model.library.clearRecent() }
                    .disabled(model.library.recent.isEmpty)
                Button(language.text(.resetSiteData), role: .destructive) { confirmReset = true }
                    .disabled(model.clearing || model.downloading)
            }
        }
        .formStyle(.grouped)
        .frame(width: 500, height: 800)
        .alert(language.text(.confirmReset), isPresented: $confirmReset) {
            Button(language.text(.cancel), role: .cancel) {}
            Button(language.text(.clear), role: .destructive) { Task { await model.clearData() } }
        } message: {
            Text(language.text(.resetDetail))
        }
    }
}
