import SwiftUI

struct Preferences: View {
    @Bindable var session: BrowserSession
    let shortcut: HotKey
    @AppStorage("menuBar") private var menuBar = false
    @AppStorage("hotKey") private var hotKey = false
    @ViewState private var confirmReset = false

    var body: some View {
        Form {
            Section("快捷访问") {
                Toggle("在菜单栏显示 Riai", isOn: $menuBar)
                Toggle("使用 ⌥⌘G 唤起 Riai", isOn: $hotKey)
                if hotKey && shortcut.unavailable {
                    Text("此快捷键不可用，请检查系统和其他应用的快捷键设置。").foregroundStyle(.orange)
                }
            }
            Section {
                Toggle("使用 Riai 的玻璃样式", isOn: $session.usesGlassStyle)
                Text("为 Grok 的侧栏、菜单和对话框应用 Liquid Glass 风格，跟随系统强调色。")
                    .font(.callout).foregroundStyle(.secondary)
                Link("查看 Grok 使用规则", destination: URL(string: "https://spacexsi.com/legal/acceptable-use-policy")!)
            } header: { Text("网页外观") }
            Section("本机数据") {
                LabeledContent("本次访问记录", value: "\(session.library.recent.count) 条")
                Button("清空最近访问") { session.library.clearRecent() }
                    .disabled(session.library.recent.isEmpty)
                Button("清除网站数据及本机收藏…", role: .destructive) { confirmReset = true }
                    .disabled(session.clearing || session.files.active > 0)
                Text("本机收藏含标题和网址，会保留到主动移除。退出应用时清空最近访问。")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 476, height: 520)
        .alert("清除 Riai 中的所有网站数据和本机收藏？", isPresented: $confirmReset) {
            Button("取消", role: .cancel) {}
            Button("清除", role: .destructive) { Task { await session.clearData() } }
        } message: {
            Text("将退出此客户端中的账号并重新打开首页，未发送的内容会丢失。云端对话不受影响。")
        }
    }
}
