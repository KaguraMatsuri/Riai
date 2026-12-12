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
        let language = session.language
        Window("Riai", id: "main") {
            Workspace(session: session)
                .onChange(of: session.languageSelection, initial: true) { _, selection in
                    StandardMenuLanguage.shared.select(selection)
                }
                .onChange(of: hotKey, initial: true) { _, enabled in
                    shortcut.setEnabled(enabled) { present() }
                }
        }
        .defaultSize(width: 1260, height: 830)
        .windowToolbarStyle(.unified)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button(language.text(.newChat)) { present(); session.newChat() }
                    .keyboardShortcut("n")
            }
            CommandMenu(language.text(.browse)) {
                Button(language.text(.searchGrok)) {
                    present()
                    session.searchSidebar()
                }.keyboardShortcut("f", modifiers: [.command, .shift]).disabled(!session.canToggleSidebar)
                Divider()
                Button(language.text(.back)) { session.view?.goBack() }.keyboardShortcut("[").disabled(!session.canGoBack)
                Button(language.text(.forward)) { session.view?.goForward() }.keyboardShortcut("]").disabled(!session.canGoForward)
                Button(language.text(.reload)) { session.retry() }.keyboardShortcut("r")
                Divider()
                Button(language.text(.toggleSidebar), action: session.toggleSidebar)
                    .keyboardShortcut("s", modifiers: [.command, .control])
                    .disabled(!session.canToggleSidebar)
                Toggle(language.text(.useGlass), isOn: Binding(
                    get: { session.usesGlassStyle }, set: { session.usesGlassStyle = $0 }
                ))
                Button(language.text(.openInBrowser)) { NSWorkspace.shared.open(session.shareableURL ?? Site.home) }
                    .keyboardShortcut("o", modifiers: [.command, .shift])
                Divider()
                Button(language.text(.zoomIn)) { zoom(by: 0.1) }.keyboardShortcut("=")
                Button(language.text(.zoomOut)) { zoom(by: -0.1) }.keyboardShortcut("-")
                Button(language.text(.actualSize)) { session.view?.pageZoom = 1 }.keyboardShortcut("0")
            }
            CommandMenu(language.text(.localFavorites)) {
                if session.library.favorites.isEmpty {
                    Button(language.text(.noFavorites)) {}.disabled(true)
                }
                ForEach(session.library.favorites) { link in
                    Button(link.displayTitle(in: language)) { present(); session.navigate(link.url) }
                }
            }
        }
        Settings {
            Preferences(session: session, shortcut: shortcut)
                .onChange(of: session.languageSelection, initial: true) { _, selection in
                    StandardMenuLanguage.shared.select(selection)
                }
        }
        MenuBarExtra("Riai", systemImage: "asterisk", isInserted: $menuBar) {
            Button(language.text(.showApp)) { present() }
            Button(language.text(.newChat)) { present(); session.newChat() }
            Divider()
            SettingsLink { Text(language.text(.settings)) }
            Button(language.text(.quit)) { NSApp.terminate(nil) }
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
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let language = session.language
        ZStack {
            Color(nsColor: .textBackgroundColor)
            if let view = session.view {
                BrowserSurface(view: view).id(ObjectIdentifier(view))
            }
            if session.view == nil {
                ProgressView(language.text(session.clearing ? .clearingSiteData : .opening))
            }
            if let host = session.blockedLoginHost {
                ContentUnavailableView {
                    Label(language.text(.signInBlocked), systemImage: "lock.trianglebadge.exclamationmark")
                } description: {
                    Text(language.text(.signInBlockedDetail, inserting: host))
                } actions: {
                    Button(language.text(.returnToGrok)) { session.navigate(Site.home) }.buttonStyle(.borderedProminent)
                    Button(language.text(.signInAgain)) { session.restartSignIn() }
                }
                .background(.regularMaterial)
            } else if let error = session.failure {
                ContentUnavailableView {
                    Label(language.text(.pageUnavailable), systemImage: "network.slash")
                } description: {
                    Text(error)
                } actions: {
                    Button(language.text(.reload)) { session.retry() }.buttonStyle(.borderedProminent)
                    Button(language.text(.openInBrowser)) { NSWorkspace.shared.open(session.shareableURL ?? Site.home) }
                }
                .background(.regularMaterial)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            TransferStatus(files: session.files, language: language)
        }
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Button(language.text(.toggleSidebar), systemImage: "sidebar.left", action: session.toggleSidebar)
                    .help(language.text(.toggleSidebar) + "  ⌃⌘S")
                    .disabled(!session.canToggleSidebar)
            }
            ToolbarItemGroup(placement: .navigation) {
                Button(language.text(.back), systemImage: "chevron.left") { session.view?.goBack() }
                    .disabled(!session.canGoBack)
                Button(language.text(.forward), systemImage: "chevron.right") { session.view?.goForward() }
                    .disabled(!session.canGoForward)
            }
            ToolbarItem(placement: .principal) {
                PageTitle(session: session)
            }
            ToolbarItemGroup(placement: .primaryAction) {
                Button(language.text(.newChat), systemImage: "square.and.pencil", action: session.newChat)
                    .help(language.text(.newChat) + "  ⌘N")
                let saved = session.library.favorites.contains { $0.id == session.current?.id }
                Button(language.text(saved ? .removeFavorite : .addFavorite), systemImage: saved ? "star.fill" : "star") {
                    if let link = session.current { session.library.toggle(link) }
                }.disabled(session.current == nil).keyboardShortcut("d")
                if let url = session.shareableURL {
                    ShareLink(item: url) { Label(language.text(.shareAddress), systemImage: "square.and.arrow.up") }
                        .help(language.text(.shareHelp))
                }
                Button(language.text(.reload), systemImage: "arrow.clockwise") { session.retry() }
            }
        }
        .navigationTitle("")
        .frame(minWidth: 810, minHeight: 525)
        .background { TitleBarDoubleClick() }
        .task { session.start() }
        .onChange(of: colorScheme, initial: true) { _, _ in
            setStandardDockIcon()
            session.refreshWebsiteAccent()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSLocale.currentLocaleDidChangeNotification)) { _ in
            session.refreshAutomaticLanguage()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            session.refreshAutomaticLanguage()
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

private struct PageTitle: View {
    let session: BrowserSession
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Text(session.title)
            .font(.system(size: 13, weight: .semibold))
            .lineLimit(1)
            .truncationMode(.tail)
            .frame(maxWidth: 360)
            .padding(.horizontal, 22)
            .padding(.vertical, 4)
            .overlay(alignment: .leading) {
                if session.loading {
                    ProgressView().controlSize(.mini).padding(.leading, 4)
                }
            }
            .contentTransition(reduceMotion ? .identity : .opacity)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.13), value: session.title)
            .help(session.title)
    }
}

private struct BrowserSurface: NSViewRepresentable {
    let view: WKWebView
    func makeNSView(context: Context) -> WKWebView { view }
    func updateNSView(_ nsView: WKWebView, context: Context) {}
}

private struct TransferStatus: View {
    @Bindable var files: FileTransfers
    let language: AppLanguage
    var body: some View {
        if files.active > 0 || files.message != nil {
            HStack {
                if files.active > 0 {
                    ProgressView().controlSize(.small)
                    Text(language.text(.activeDownloads, inserting: files.active.formatted(.number.locale(language.locale))))
                }
                if let message = files.message {
                    Text(message.text(in: language)).lineLimit(1).truncationMode(.middle)
                    if let url = files.lastSaved {
                        Button(language.text(.showInFinder)) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                    }
                    Spacer()
                    Button(language.text(.close), systemImage: "xmark") { files.message = nil }.labelStyle(.iconOnly).buttonStyle(.plain)
                }
            }.padding(12).frame(maxWidth: .infinity, alignment: .leading).background(.bar)
        }
    }
}
