import SwiftUI
import WebKit

// Select the property wrapper explicitly when the CLT lacks the new SwiftUI macro plugin.
typealias ViewState<Value> = SwiftUI.State<Value>

@main
struct AsterApp: App {
    @ViewState private var session = BrowserSession()
    @ViewState private var shortcut = HotKey()
    @AppStorage("menuBar") private var menuBar = false
    @AppStorage("hotKey") private var hotKey = false
    @Environment(\.openWindow) private var openWindow

    var body: some Scene {
        Window("Riai", id: "main") {
            Workspace(session: session)
                .onChange(of: hotKey, initial: true) { _, enabled in
                    shortcut.setEnabled(enabled) { present() }
                }
        }
        .defaultSize(width: 1260, height: 830)
        .windowToolbarStyle(.unified)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("新对话") { present(); session.navigate(Site.home) }
                    .keyboardShortcut("n")
            }
            CommandMenu("浏览") {
                Button("筛选侧栏") {
                    present()
                    session.sidebarCollapsed = false
                    session.filterRequest += 1
                }.keyboardShortcut("f", modifiers: [.command, .shift]).disabled(!session.canPresentSidebar)
                Divider()
                Button("后退") { session.view?.goBack() }.keyboardShortcut("[").disabled(!session.canGoBack)
                Button("前进") { session.view?.goForward() }.keyboardShortcut("]").disabled(!session.canGoForward)
                Button("重新载入") { session.retry() }.keyboardShortcut("r")
                Divider()
                Button("显示或隐藏侧栏", action: session.toggleSidebar)
                    .keyboardShortcut("s", modifiers: [.command, .control])
                    .disabled(!session.canToggleSidebar)
                Button(session.websiteOnly ? "恢复原生侧栏" : "使用网页侧栏") {
                    session.websiteOnly.toggle()
                    session.sidebarCollapsed = false
                }.disabled(!session.enhanced)
                Button("在浏览器中打开") { NSWorkspace.shared.open(session.shareableURL ?? Site.home) }
                    .keyboardShortcut("o", modifiers: [.command, .shift])
                Divider()
                Button("放大") { zoom(by: 0.1) }.keyboardShortcut("=")
                Button("缩小") { zoom(by: -0.1) }.keyboardShortcut("-")
                Button("实际大小") { session.view?.pageZoom = 1 }.keyboardShortcut("0")
            }
        }
        Settings { Preferences(session: session, shortcut: shortcut) }
        MenuBarExtra("Riai", systemImage: "asterisk", isInserted: $menuBar) {
            Button("显示 Riai") { present() }
            Button("新对话") { present(); session.navigate(Site.home) }
            Divider()
            SettingsLink { Text("设置…") }
            Button("退出 Riai") { NSApp.terminate(nil) }
        }
    }

    private func zoom(by delta: CGFloat) {
        guard let view = session.view else { return }
        view.pageZoom = min(2, max(0.6, view.pageZoom + delta))
    }

    private func present() {
        NSApp.activate(ignoringOtherApps: true)
        if let window = session.view?.window {
            window.deminiaturize(nil)
            window.makeKeyAndOrderFront(nil)
        } else {
            openWindow(id: "main")
        }
    }
}

struct Workspace: View {
    let session: BrowserSession
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @ViewState private var query = ""
    @FocusState private var filtering: Bool

    var body: some View {
        NavigationSplitView(columnVisibility: Binding(
            get: { session.showsSidebar ? .all : .detailOnly },
            set: {
                if session.canPresentSidebar || session.isPreparingSidebar {
                    session.sidebarCollapsed = $0 == .detailOnly
                }
            }
        )) {
            Sidebar(session: session, query: $query, filtering: $filtering)
                .frame(minWidth: 224, idealWidth: 255, maxWidth: 380)
                .navigationSplitViewColumnWidth(min: 224, ideal: 255, max: 380)
                .toolbar(removing: .sidebarToggle)
        } detail: {
            ZStack {
                Color(nsColor: .textBackgroundColor)
                if let view = session.view {
                    BrowserSurface(view: view).id(ObjectIdentifier(view))
                        .opacity(session.isPreparingSidebar ? 0 : 1)
                        .allowsHitTesting(!session.isPreparingSidebar)
                        .accessibilityHidden(session.isPreparingSidebar)
                }
                if session.view == nil || session.isPreparingSidebar {
                    ProgressView(session.clearing ? "正在清除网站数据…" : "正在打开…")
                }
                if let host = session.blockedLoginHost {
                    ContentUnavailableView {
                        Label("登录跳转被拦截", systemImage: "lock.trianglebadge.exclamationmark")
                    } description: {
                        Text("Riai 未允许登录页自动跳转到 \(host)。可先回到 Grok 检查登录状态，或重新登录。")
                    } actions: {
                        Button("返回 Grok") { session.navigate(Site.home) }.buttonStyle(.borderedProminent)
                        Button("重新登录") { session.restartSignIn() }
                    }
                    .background(.regularMaterial)
                } else if let error = session.failure {
                    ContentUnavailableView {
                        Label("无法打开网页", systemImage: "network.slash")
                    } description: {
                        Text(error)
                    } actions: {
                        Button("重新载入") { session.retry() }.buttonStyle(.borderedProminent)
                        Button("在浏览器中打开") { NSWorkspace.shared.open(session.shareableURL ?? Site.home) }
                    }
                    .background(.regularMaterial)
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                TransferStatus(files: session.files)
            }
            .toolbar {
                ToolbarItem(placement: .navigation) {
                    Button("显示或隐藏侧栏", systemImage: "sidebar.left", action: session.toggleSidebar)
                        .help("显示或隐藏侧栏  ⌃⌘S")
                        .disabled(!session.canToggleSidebar)
                }
                ToolbarItemGroup(placement: .navigation) {
                    Button("后退", systemImage: "chevron.left") { session.view?.goBack() }
                        .disabled(!session.canGoBack)
                    Button("前进", systemImage: "chevron.right") { session.view?.goForward() }
                        .disabled(!session.canGoForward)
                }
                if !session.isPreparingSidebar {
                    ToolbarItem(placement: .principal) {
                        HStack(spacing: 7) {
                            if session.loading { ProgressView().controlSize(.small) }
                            Text(session.title)
                                .font(.system(size: 13, weight: .semibold))
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                        .frame(maxWidth: 360)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 4)
                        .help(session.title)
                    }
                }
                ToolbarItemGroup(placement: .primaryAction) {
                    Button("新对话", systemImage: "square.and.pencil") { session.navigate(Site.home) }
                        .help("新对话  ⌘N")
                    let saved = session.library.favorites.contains { $0.id == session.current?.id }
                    Button(saved ? "移除收藏" : "收藏到本机", systemImage: saved ? "star.fill" : "star") {
                        if let link = session.current { session.library.toggle(link) }
                    }.disabled(session.current == nil).keyboardShortcut("d")
                    if let url = session.shareableURL {
                        ShareLink(item: url) { Label("分享网址", systemImage: "square.and.arrow.up") }
                            .help("分享当前网址，不会创建公开分享链接")
                    }
                    Button("重新载入", systemImage: "arrow.clockwise") { session.retry() }
                }
            }
        }
        .navigationSplitViewStyle(.balanced)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: session.sidebarCollapsed)
        .navigationTitle("")
        .frame(minWidth: 810, minHeight: 525)
        .background { TitleBarDoubleClick() }
        .onChange(of: session.filterRequest) { _, _ in
            Task { @MainActor in
                await Task.yield()
                filtering = true
            }
        }
        .task {
            await Task.yield()
            session.start()
            session.refreshWebsiteAccent()
        }
        .onChange(of: colorScheme, initial: true) { _, _ in
            setStandardDockIcon()
            session.refreshWebsiteAccent()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSColor.systemColorsDidChangeNotification)) { _ in
            session.refreshWebsiteAccent()
        }
    }

    private func setStandardDockIcon() {
        let bundle = Bundle.main
        if #available(macOS 26.0, *), bundle.object(forInfoDictionaryKey: "CFBundleIconName") != nil { return }
        guard let file = bundle.object(forInfoDictionaryKey: "CFBundleIconFile") as? String,
              let light = bundle.url(forResource: file, withExtension: nil) else { return }
        let basename = light.deletingPathExtension().lastPathComponent
        let dark = bundle.url(forResource: basename + "-dark", withExtension: "icns")
        let iconURL = colorScheme == .dark ? (dark ?? light) : light
        if let icon = NSImage(contentsOf: iconURL) { NSApp.applicationIconImage = icon }
    }
}

private struct BrowserSurface: NSViewRepresentable {
    let view: WKWebView
    func makeNSView(context: Context) -> WKWebView { view }
    func updateNSView(_ nsView: WKWebView, context: Context) {}
}

private struct TransferStatus: View {
    @Bindable var files: FileTransfers
    var body: some View {
        if files.active > 0 || files.message != nil {
            HStack {
                if files.active > 0 {
                    ProgressView().controlSize(.small)
                    Text("正在下载 \(files.active) 个文件")
                }
                if let message = files.message {
                    Text(message).lineLimit(1).truncationMode(.middle)
                    if let url = files.lastSaved {
                        Button("在访达中显示") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                    }
                    Spacer()
                    Button("关闭", systemImage: "xmark") { files.message = nil }.labelStyle(.iconOnly).buttonStyle(.plain)
                }
            }.padding(12).frame(maxWidth: .infinity, alignment: .leading).background(.bar)
        }
    }
}
