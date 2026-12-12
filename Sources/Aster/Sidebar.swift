import SwiftUI

struct Sidebar: View {
    let session: BrowserSession
    @Binding var query: String
    var filtering: FocusState<Bool>.Binding
    private var library: Library { session.library }

    var body: some View {
        VStack(spacing: 0) {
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
            .padding(.horizontal, 12).padding(.vertical, 8)
            .help("筛选侧栏  ⇧⌘F")

            let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
            let rows = library.loaded.filter { term.isEmpty || $0.title.localizedStandardContains(term) }
            let favorites = filtered(library.favorites)
            List {
                if session.isPreparingSidebar {
                    ProgressView("正在加载项目和聊天…").controlSize(.small).foregroundStyle(.secondary)
                } else {
                    ForEach(rows) { row in
                        navigationEntry(row)
                    }
                    if term.isEmpty && !rows.contains(where: { $0.title.lowercased() == "imagine" }) {
                        entry("Imagine", "photo.on.rectangle.angled", isCurrent: session.url == Site.imagine) { session.navigate(Site.imagine) }
                    }
                    if rows.isEmpty && favorites.isEmpty && !term.isEmpty {
                        Text("按 ⌘K 在 Grok 中搜索全部对话").font(.callout).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                links("本机收藏", favorites, icon: "star")
            }
            .listStyle(.sidebar)
            .scrollContentBackground(.hidden)
            .background { SidebarScrollIndicator() }
            .disabled(session.clearing)
            Divider().padding(.horizontal, 14)
            HStack(spacing: 10) {
                SettingsLink { Label("设置", systemImage: "gearshape") }.buttonStyle(.plain)
                Spacer()
                Button("网页侧栏", systemImage: "globe") { session.showWebsite() }
                    .font(.callout).buttonStyle(.plain).foregroundStyle(.secondary)
                    .help("改用官网侧栏管理对话和项目")
            }.lineLimit(1).padding(.horizontal, 18).padding(.vertical, 15)
        }
    }

    @ViewBuilder private func navigationEntry(_ row: NavigationRow) -> some View {
        let selected = row.selected || (row.url != nil && row.url == session.current?.url)
        if row.kind == .group {
            Button {
                session.activate(row)
            } label: {
                HStack {
                    Text(row.title).font(.callout.weight(.semibold))
                    Spacer()
                    Image(systemName: row.expanded == true ? "chevron.down" : "chevron.right").font(.caption2)
                }
                .foregroundStyle(.secondary).padding(.top, 9).contentShape(Rectangle())
            }.buttonStyle(.plain)
        } else {
            SidebarNavigationRow(session: session, row: row, selected: selected) {
                entry(row.title, symbol(for: row), isCurrent: selected) { session.activate(row) }
                    .help(row.title)
            }
        }
    }

    private func symbol(for row: NavigationRow) -> String {
        switch row.kind {
        case .newChat: "square.and.pencil"
        case .project: row.expanded == true ? "folder.fill" : "folder"
        case .chat: "bubble.left"
        case .account: "person.crop.circle"
        case .tool: "square.grid.2x2"
        case .group: "chevron.down"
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
                Image(systemName: symbol).frame(width: 18).foregroundStyle(Color.accentColor.opacity(isCurrent ? 1 : 0.82))
                Text(name).lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 0)
            }.frame(minHeight: 28).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .listRowBackground(RoundedRectangle(cornerRadius: 9).fill(isCurrent ? Color.accentColor.opacity(0.14) : .clear))
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
    }
}

private struct SidebarNavigationRow<Content: View>: View {
    let session: BrowserSession
    let row: NavigationRow
    let selected: Bool
    @ViewBuilder let content: Content
    @ViewState private var anchor = SidebarMenuAnchor.Position()

    var body: some View {
        HStack(spacing: 4) {
            content
            if row.manageable {
                Button("管理条目", systemImage: "ellipsis") { session.manage(row, from: anchor.view) }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                    .background { SidebarMenuAnchor(position: anchor).allowsHitTesting(false) }
                    .help(row.kind == .project ? "管理项目" : "管理对话")
            }
        }
        .listRowBackground(RoundedRectangle(cornerRadius: 9).fill(selected ? Color.accentColor.opacity(0.14) : .clear))
        .contextMenu {
            Button("打开") { session.activate(row) }
            if row.manageable {
                Button("管理…") { session.manage(row, from: anchor.view) }
            } else if row.kind == .chat || row.kind == .project {
                Button("在网页侧栏中管理") { session.showWebsite() }
            }
        }
    }
}

private struct SidebarMenuAnchor: NSViewRepresentable {
    final class Position {
        weak var view: NSView?
    }

    let position: Position

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        position.view = view
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        position.view = view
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
                Toggle("在菜单栏显示 Riai", isOn: $menuBar)
                Toggle("使用 ⌥⌘G 唤起 Riai", isOn: $hotKey)
                if hotKey && shortcut.unavailable {
                    Text("此快捷键不可用，请检查系统和其他应用的快捷键设置。").foregroundStyle(.orange)
                }
            }
            Section {
                Toggle("使用原生侧栏替代 Grok 侧栏", isOn: $session.enhanced)
                Text("跟随 Grok 已载入的导航、项目和聊天顺序。数据只保留在内存中，无法识别时自动使用网页侧栏。")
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
        .alert("清除 Riai 中的所有网站数据和本机收藏？", isPresented: $confirmReset) {
            Button("取消", role: .cancel) {}
            Button("清除", role: .destructive) { Task { await session.clearData() } }
        } message: {
            Text("将退出此客户端中的账号并重新打开首页，未发送的内容会丢失。云端对话不受影响。")
        }
    }
}
