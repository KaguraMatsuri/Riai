import SwiftUI

struct Sidebar: View {
    let session: BrowserSession
    @Binding var query: String
    var filtering: FocusState<Bool>.Binding
    private var library: Library { session.library }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 9) {
                Image(systemName: "asterisk")
                    .font(.system(size: 16, weight: .black))
                    .foregroundStyle(.white)
                    .frame(width: 29, height: 29)
                    .background(.indigo.gradient, in: .rect(cornerRadius: 9))
                Text("Aster").font(.system(size: 21, weight: .semibold, design: .rounded))
                    .fixedSize()
                Spacer()
                Button("新对话", systemImage: "square.and.pencil") { session.navigate(Site.home) }
                    .labelStyle(.iconOnly).buttonStyle(.plain).font(.title3).help("新对话  ⌘N")
            }.padding(.horizontal, 18).padding(.vertical, 14)

            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("筛选侧栏", text: $query)
                    .textFieldStyle(.plain)
                    .focused(filtering)
                    .onExitCommand { query = ""; session.focus() }
                if !query.isEmpty {
                    Button("清除", systemImage: "xmark.circle.fill") { query = "" }
                        .buttonStyle(.plain).foregroundStyle(.secondary).labelStyle(.iconOnly)
                }
            }
            .padding(.horizontal, 10).frame(height: 32)
            .background(.quaternary.opacity(0.55), in: .capsule)
            .padding(.horizontal, 12).padding(.bottom, 8)
            .help("筛选侧栏  ⇧⌘F")

            let favorites = filtered(library.favorites)
            let loaded = filtered(library.loaded)
            let projects = loaded.filter { $0.kind == .project }
            let chats = loaded.filter { $0.kind == .chat }
            let displayed = Set((favorites + loaded).map(\.url))
            let recent = filtered(library.recent).filter { !displayed.contains($0.url) }

            List {
                if query.isEmpty {
                    entry("新对话", "square.and.pencil", isCurrent: session.url == Site.home) { session.navigate(Site.home) }
                    entry("Imagine", "photo.on.rectangle.angled", isCurrent: session.url == Site.imagine) { session.navigate(Site.imagine) }
                    entry("完整历史与项目", "clock.arrow.circlepath") { session.showWebsite() }
                        .help("展开官网侧栏，可按 ⌘K 搜索全部对话和媒体")
                }
                links("本机收藏", favorites, icon: "star")
                links("项目", projects, icon: "folder")
                links("已载入的对话", chats, icon: "bubble.left")
                links("最近访问", recent, icon: "clock")
                if displayed.isEmpty && recent.isEmpty {
                    Section(query.isEmpty ? "最近访问" : "没有匹配的条目") {
                        Text(query.isEmpty ? "本次打开的对话和项目会显示在这里。" : "在网页中按 ⌘K 搜索完整历史。")
                            .font(.callout).foregroundStyle(.secondary).lineSpacing(3)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .listStyle(.sidebar)
            .scrollContentBackground(.hidden)
            .disabled(session.clearing)
            Divider().padding(.horizontal, 14)
            HStack(spacing: 10) {
                SettingsLink { Label("设置", systemImage: "gearshape") }.buttonStyle(.plain)
                Spacer()
                Button("完整网页", systemImage: "globe") { session.showWebsite() }
                    .font(.callout).buttonStyle(.plain).foregroundStyle(.secondary)
                    .help("显示官网的完整界面  ⌃⌘S")
            }.lineLimit(1).padding(.horizontal, 18).padding(.vertical, 15)
        }
    }

    private func filtered(_ values: [SidebarLink]) -> [SidebarLink] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if term.isEmpty { return values }
        return values.filter { $0.title.localizedStandardContains(term) }
    }

    @ViewBuilder private func links(_ name: String, _ values: [SidebarLink], icon: String) -> some View {
        if !values.isEmpty {
            Section(name) {
                ForEach(values) { link in
                    entry(link.title, icon, isCurrent: link.id == session.current?.id) {
                        session.navigate(link.url)
                    }
                    .help(link.title)
                    .contextMenu {
                        Button("打开") { session.navigate(link.url) }
                        Button(library.favorites.contains(where: { $0.id == link.id }) ? "移除收藏" : "收藏到本机") {
                            library.toggle(link)
                        }
                        Button("复制网址") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.writeObjects([link.url as NSURL])
                        }
                        Button("在浏览器中打开") { NSWorkspace.shared.open(link.url) }
                    }
                }
            }
        }
    }

    private func entry(_ name: String, _ symbol: String, isCurrent: Bool = false,
                       action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: symbol).frame(width: 18).foregroundStyle(Color.indigo.opacity(isCurrent ? 1 : 0.82))
                Text(name).lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 0)
            }.frame(minHeight: 28).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .listRowBackground(RoundedRectangle(cornerRadius: 9).fill(isCurrent ? Color.indigo.opacity(0.14) : .clear))
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
    }
}

struct Preferences: View {
    @Bindable var session: BrowserSession
    let shortcut: HotKey
    @AppStorage("menuBar") private var menuBar = false
    @AppStorage("hotKey") private var hotKey = false
    @ViewState private var confirmReset = false

    var body: some View {
        Form {
            Section("快捷访问") {
                Toggle("在菜单栏显示 Aster", isOn: $menuBar)
                Toggle("使用 ⌥⌘G 唤起 Aster", isOn: $hotKey)
                if hotKey && shortcut.unavailable {
                    Text("此快捷键不可用，请检查系统和其他应用的快捷键设置。").foregroundStyle(.orange)
                }
            }
            Section {
                Toggle("同步当前网页侧栏（实验性）", isOn: $session.enhanced)
                Text("仅在你有权使用此功能时开启。读取已载入的项目与对话标题和链接，保留在内存中。网页结构不兼容时恢复原布局。")
                    .font(.callout).foregroundStyle(.secondary)
                Link("查看 Grok 使用规则", destination: URL(string: "https://spacexsi.com/legal/acceptable-use-policy")!)
            } header: { Text("原生侧栏") }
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
        .alert("清除 Aster 中的所有网站数据和本机收藏？", isPresented: $confirmReset) {
            Button("取消", role: .cancel) {}
            Button("清除", role: .destructive) { Task { await session.clearData() } }
        } message: {
            Text("将退出此客户端中的账号并重新打开首页，未发送的内容会丢失。云端对话不受影响。")
        }
    }
}
