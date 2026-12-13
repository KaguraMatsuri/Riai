import SwiftUI
import WebKit

// Select the property wrapper explicitly when the CLT lacks the new SwiftUI macro plugin.
typealias ViewState<Value> = SwiftUI.State<Value>

@main
struct AsterApp: App {
    @ViewState private var model = WorkspaceModel()
    private var session: BrowserSession { model.active }
    @ViewState private var shortcut = HotKey()
    @AppStorage("menuBar") private var menuBar = false
    @AppStorage("hotKey") private var hotKey = false
    @Environment(\.openWindow) private var openWindow

    var body: some Scene {
        let language = session.language
        Window("Riai", id: "main") {
            Workspace(model: model)
                .onChange(of: model.languageSelection, initial: true) { _, selection in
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
            CommandMenu(language.text(.workspace)) {
                ForEach(Array(AIService.allCases.enumerated()), id: \.element) { index, service in
                    Button(service.rawValue) { present(); model.select(service) }
                        .keyboardShortcut(KeyEquivalent(Character(String(index + 1))))
                }
                Divider()
                LayoutCommands(model: model)
            }
            CommandMenu(language.text(.browse)) {
                Button(language.text(.searchGrok)) {
                    present()
                    session.searchSidebar()
                }.keyboardShortcut("f", modifiers: [.command, .shift]).disabled(!session.canSearchSidebar)
                Button(language.text(.signIn)) { present(); session.restartSignIn() }
                Divider()
                Button(language.text(.back)) { session.view?.goBack() }.keyboardShortcut("[").disabled(!session.canGoBack)
                Button(language.text(.forward)) { session.view?.goForward() }.keyboardShortcut("]").disabled(!session.canGoForward)
                Button(language.text(.reload)) { session.retry() }.keyboardShortcut("r")
                Divider()
                Button(language.text(.toggleSidebar), action: session.toggleSidebar)
                    .keyboardShortcut("s", modifiers: [.command, .control])
                    .disabled(!session.canToggleSidebar)
                Toggle(language.text(.useGlass), isOn: Binding(
                    get: { model.usesGlassStyle }, set: { model.usesGlassStyle = $0 }
                ))
                Button(language.text(.openInBrowser)) { NSWorkspace.shared.open(session.shareableURL ?? session.service.home) }
                    .keyboardShortcut("o", modifiers: [.command, .shift])
                Divider()
                Button(language.text(.zoomIn)) { zoom(by: 0.1) }.keyboardShortcut("=")
                Button(language.text(.zoomOut)) { zoom(by: -0.1) }.keyboardShortcut("-")
                Button(language.text(.actualSize)) { session.pageZoom = 1 }.keyboardShortcut("0")
            }
            CommandMenu(language.text(.localFavorites)) {
                if session.library.favorites.isEmpty {
                    Button(language.text(.noFavorites)) {}.disabled(true)
                }
                ForEach(session.library.favorites) { link in
                    Button((AIService.matching(link.url)?.rawValue ?? "") + " · " + link.displayTitle(in: language)) { present(); model.open(link) }
                }
            }
        }
        Settings {
            Preferences(model: model, shortcut: shortcut)
                .onChange(of: model.languageSelection, initial: true) { _, selection in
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
        session.pageZoom += delta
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
    let model: WorkspaceModel
    private var session: BrowserSession { model.active }
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let language = session.language
        PaneGrid(model: model)
        .toolbar {
            ToolbarItem(placement: .navigation) {
                ServiceSwitcher(model: model)
                    .fixedSize()
                    .contextMenu {
                        Button(language.text(.signIn)) { session.restartSignIn() }
                        Button(language.text(.openInBrowser)) {
                            NSWorkspace.shared.open(session.shareableURL ?? session.service.home)
                        }
                    }
            }
            if model.visible.count == 1 {
                ToolbarItem(placement: .navigation) {
                    Button(language.text(.toggleSidebar), systemImage: "sidebar.left", action: session.toggleSidebar)
                        .help(language.text(.toggleSidebar) + "  ⌃⌘S")
                        .disabled(!session.canToggleSidebar)
                }
            }
            ToolbarItemGroup(placement: .navigation) {
                Button(language.text(.back), systemImage: "chevron.left") { session.view?.goBack() }
                    .disabled(!session.canGoBack)
                Button(language.text(.forward), systemImage: "chevron.right") { session.view?.goForward() }
                    .disabled(!session.canGoForward)
            }
            if model.visible.count == 1 && session.title != session.service.rawValue {
                ToolbarItem(placement: .principal) {
                    PageTitle(session: session)
                }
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
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    LayoutCommands(model: model)
                } label: {
                    Label(language.text(.splitView), systemImage: "rectangle.split.2x2")
                }.help(language.text(.splitView))
            }
        }
        .navigationTitle("")
        .frame(minWidth: 810, minHeight: 525)
        .background { TitleBarDoubleClick() }
        .onChange(of: colorScheme, initial: true) { _, _ in
            setStandardDockIcon()
            model.refreshAccent()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSLocale.currentLocaleDidChangeNotification)) { _ in
            model.refreshLanguage()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.refreshLanguage()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSColor.systemColorsDidChangeNotification)) { _ in
            model.refreshAccent()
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

struct PageContent: View {
    let model: WorkspaceModel
    let session: BrowserSession

    var body: some View {
        let language = session.language
        ZStack {
            Color(nsColor: .textBackgroundColor)
            if let view = session.view {
                BrowserSurface(view: view, model: model, service: session.service).id(ObjectIdentifier(view))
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
                    Button(language.text(.returnHome)) { session.navigate(session.service.home) }.buttonStyle(.borderedProminent)
                    Button(language.text(.signInAgain)) { session.restartSignIn() }
                    Button(language.text(.openInBrowser)) { NSWorkspace.shared.open(session.service.home) }
                }
                .background(.regularMaterial)
            } else if let error = session.failure {
                ContentUnavailableView {
                    Label(language.text(.pageUnavailable), systemImage: "network.slash")
                } description: {
                    Text(error)
                } actions: {
                    Button(language.text(.reload)) { session.retry() }.buttonStyle(.borderedProminent)
                    Button(language.text(.openInBrowser)) { NSWorkspace.shared.open(session.shareableURL ?? session.service.home) }
                }
                .background(.regularMaterial)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            TransferStatus(files: session.files, language: language)
        }
        .task {
            if !model.clearing { session.start() }
        }
    }
}

// Each label is a complete click target. A selected service must also be
// clickable so the user can leave a split by choosing the current page.
struct ServiceSwitcher: View {
    let model: WorkspaceModel

    @Namespace private var selection
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        Group {
            if #available(macOS 26, *) {
                GlassEffectContainer(spacing: 0) { choices }
            } else {
                choices
            }
        }
        .animation(reduceMotion ? nil : .snappy(duration: 0.24, extraBounce: 0.08), value: model.selected)
        .disabled(model.clearing)
    }

    private var choices: some View {
        HStack(spacing: 0) {
            ForEach(AIService.allCases) { service in
                let active = service == model.selected
                Button {
                    model.select(service)
                } label: {
                    Text(service.rawValue)
                        .font(.system(size: 12, weight: .medium))
                        .padding(.horizontal, 10)
                        .frame(height: 28)
                        .background {
                            if active { selectionGlass }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(active ? .isSelected : [])
            }
        }
    }

    // Only the selection moves. The four labels and their hit targets stay put
    // even when another click interrupts the animation.
    @ViewBuilder private var selectionGlass: some View {
        if #available(macOS 26, *), !reduceTransparency {
            Color.clear
                .glassEffect(.regular.tint(Color.accentColor.opacity(0.24)).interactive(), in: .capsule)
                .glassEffectID("selectedService", in: selection)
                .glassEffectTransition(reduceMotion ? .identity : .matchedGeometry)
        } else {
            Capsule()
                .fill(Color(nsColor: .controlBackgroundColor))
                .overlay(Capsule().fill(Color.accentColor.opacity(reduceTransparency ? 0.25 : 0.12)))
                .overlay(Capsule().strokeBorder(.primary.opacity(0.12), lineWidth: 0.5))
                .shadow(color: .black.opacity(0.1), radius: 2, y: 1)
                .matchedGeometryEffect(id: "selectedService", in: selection)
        }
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
            .contentShape(Rectangle())
            .gesture(WindowDragGesture())
            .contentTransition(reduceMotion ? .identity : .opacity)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.13), value: session.title)
            .help(session.title)
    }
}

private struct BrowserSurface: NSViewRepresentable {
    let view: WKWebView
    let model: WorkspaceModel
    let service: AIService

    func makeNSView(context: Context) -> WKWebView {
        context.coordinator.observe(view, model: model, service: service)
        // A previously detached view cannot take focus until AppKit mounts it.
        DispatchQueue.main.async { [weak model, weak view] in
            guard let model, model.selected == service, let view, model.active.view === view,
                  let window = view.window, window.attachedSheet == nil else { return }
            window.makeFirstResponder(view)
        }
        return view
    }
    func updateNSView(_ nsView: WKWebView, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator() }
    static func dismantleNSView(_ nsView: WKWebView, coordinator: Coordinator) { coordinator.stop() }

    // Observe the native click without adding a transparent view over WebKit.
    @MainActor final class Coordinator {
        private var monitor: Any?
        func observe(_ view: WKWebView, model: WorkspaceModel, service: AIService) {
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown]) {
                [weak view, weak model] event in
                guard let model, model.selected != service, model.visible.contains(service),
                      let view, let window = view.window, event.window === window else { return event }
                if event.type == .keyDown {
                    if let responder = window.firstResponder as? NSView, responder.isDescendant(of: view) {
                        model.activate(service)
                    }
                } else if !view.isHiddenOrHasHiddenAncestor,
                          view.visibleRect.contains(view.convert(event.locationInWindow, from: nil)) {
                    model.activate(service)
                }
                return event
            }
        }
        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }
    }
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
