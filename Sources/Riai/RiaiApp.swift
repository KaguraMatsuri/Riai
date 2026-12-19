import SwiftUI
import WebKit

// Select the property wrapper explicitly when the CLT lacks the new SwiftUI macro plugin.
typealias ViewState<Value> = SwiftUI.State<Value>

@main
struct RiaiApp: App {
    @ViewState private var model = WorkspaceModel()
    private var session: BrowserSession { model.active }
    @ViewState private var shortcut = HotKey()
    @ViewState private var updater = SoftwareUpdate()
    @AppStorage("automaticUpdates") private var automaticUpdates = true
    @AppStorage("menuBar") private var menuBar = false
    @AppStorage("hotKey") private var hotKey = false
    @Environment(\.openWindow) private var openWindow

    var body: some Scene {
        let language = session.language
        Window("Riai", id: "main") {
            Workspace(model: model)
                .task { await model.startPages() }
                .task(id: automaticUpdates) {
                    guard automaticUpdates else { return }
                    do {
                        try await Task.sleep(for: .seconds(8))
                        while !Task.isCancelled {
                            updater.check(automatic: true) { openWindow(id: "software-update") }
                            try await Task.sleep(for: .seconds(12 * 3600))
                        }
                    } catch { return }
                }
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
            CommandGroup(after: .appInfo) {
                Button(language.text(.checkUpdates)) {
                    updater.check { openWindow(id: "software-update") }
                }
            }
            CommandGroup(replacing: .newItem) {
                Button(language.text(.newChat)) { present(); session.newChat() }
                    .keyboardShortcut("n")
            }
            CommandMenu(language.text(.workspace)) {
                ForEach(Array(model.availableServices.enumerated()), id: \.element) { index, service in
                    Button(service.rawValue) { present(); BrowserSurface.select(service, in: model) }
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
        Window(Text(language.text(.softwareUpdate)), id: "software-update") {
            UpdateWindow(updater: updater, model: model)
        }
        .defaultLaunchBehavior(.suppressed)
        .restorationBehavior(.disabled)
        .windowResizability(.contentSize)
        .windowStyle(.hiddenTitleBar)
        .defaultPosition(.center)
        Settings {
            Preferences(model: model, shortcut: shortcut, updater: updater)
                .onChange(of: model.languageSelection, initial: true) { _, selection in
                    StandardMenuLanguage.shared.select(selection)
                }
        }
        MenuBarExtra(isInserted: $menuBar) {
            Button(language.text(.showApp)) { present() }
            Button(language.text(.newChat)) { present(); session.newChat() }
            Divider()
            SettingsLink { Text(language.text(.settings)) }
            Button(language.text(.quit)) { NSApp.terminate(nil) }
        } label: {
            Image(nsImage: MenuBarMark.image).accessibilityLabel("Riai")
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

    @ViewState private var fit = ToolbarFit()

    private var servicePicker: some View {
        ServiceSwitcher(model: model, compact: fit.compact)
            .fixedSize()
            .contextMenu {
                Button(session.language.text(.signIn)) { session.restartSignIn() }
                Button(session.language.text(.openInBrowser)) {
                    NSWorkspace.shared.open(session.shareableURL ?? session.service.home)
                }
            }
    }

    var body: some View {
        let language = session.language
        PaneGrid(model: model)
        .onGeometryChange(for: CGFloat.self) { $0.size.width.rounded(.down) } action: { width in
            fit.update(width: width, services: model.availableServices)
        }
        .onInteractiveResizeChange { fit.setResizing($0) }
        .toolbar(removing: .title)
        .toolbar {
            ToolbarItemGroup(placement: .navigation) {
                if model.visible.count == 1 {
                    Button(language.text(.toggleSidebar), systemImage: "sidebar.left", action: session.toggleSidebar)
                        .help(language.text(.toggleSidebar) + "  ⌃⌘S")
                        .disabled(!session.canToggleSidebar)
                }
                Button(language.text(.back), systemImage: "chevron.left") { session.view?.goBack() }
                    .disabled(!session.canGoBack)
                Button(language.text(.forward), systemImage: "chevron.right") { session.view?.goForward() }
                    .disabled(!session.canGoForward)
            }
            ToolbarItem(placement: .navigation) {
                servicePicker.frame(height: 36)
                    .glassEffect(.regular, in: Capsule())
            }
            .sharedBackgroundVisibility(.hidden)
            // Balance the space between the two groups, not the window edges.
            ToolbarSpacer(.flexible, placement: .primaryAction)
            if model.visible.count == 1 && session.title != session.service.rawValue {
                ToolbarItem(id: TitleBarDoubleClick.titleItemID, placement: .primaryAction) {
                    PageTitle(session: session, fit: fit)
                        // Toolbar items are retained while the window crosses
                        // the compact breakpoint. Recreate only the title
                        // capsule when its measured width changes so AppKit
                        // recalculates the glass bounds without rebuilding the
                        // WebKit surface.
                        .id(fit.titleWidth)
                        .glassEffect(.regular, in: Capsule())
                }
                .sharedBackgroundVisibility(.hidden)
                ToolbarSpacer(.flexible, placement: .primaryAction)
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
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification)) { _ in
            model.refreshAccent()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSColor.systemColorsDidChangeNotification)) { _ in
            model.refreshAccent()
        }
    }

    private func setStandardDockIcon() {
        let bundle = Bundle.main
        if bundle.object(forInfoDictionaryKey: "CFBundleIconName") != nil { return }
        guard let file = bundle.object(forInfoDictionaryKey: "CFBundleIconFile") as? String,
              let light = bundle.url(forResource: file, withExtension: nil) else { return }
        let basename = light.deletingPathExtension().lastPathComponent
        let dark = bundle.url(forResource: basename + "-dark", withExtension: "icns")
        let iconURL = colorScheme == .dark ? (dark ?? light) : light
        if let icon = NSImage(contentsOf: iconURL) { NSApp.applicationIconImage = icon }
    }
}

struct PageContent: View, Equatable {
    // Geometry changes belong to the grid. The page observes its session directly.
    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.model === rhs.model && lhs.pinned === rhs.pinned && lhs.draggingDivider == rhs.draggingDivider
    }

    let model: WorkspaceModel
    // Grid cells are pinned. In single view the content follows the active
    // session without changing the identity of its surrounding cell.
    let pinned: BrowserSession?
    var draggingDivider = false

    var body: some View {
        let session = pinned ?? model.active
        let language = session.language
        ZStack {
            Color(nsColor: .textBackgroundColor)
            if !model.clearing {
                BrowserSurface(view: session.view, model: model, service: session.service, single: pinned == nil,
                               draggingDivider: draggingDivider)
            }
            if session.view == nil {
                ProgressView(language.text(session.clearing ? .clearingSiteData : .opening))
                    .task(id: session.service) {
                        guard !Task.isCancelled, !model.clearing, model.visible.contains(session.service) else { return }
                        session.start()
                    }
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
    }
}

// Only PageTitle observes the continuous width. The toolbar groups depend
// on the compact breakpoint and keep their identity during a resize.
@MainActor @Observable
private final class ToolbarFit {
    private(set) var compact = true
    private(set) var titleWidth: CGFloat = 0

    @ObservationIgnored private var resizing = false
    @ObservationIgnored private var lastWidth: CGFloat = 810
    @ObservationIgnored private var services = AIService.defaultCases

    init() { update(width: lastWidth, services: services) }

    func setResizing(_ active: Bool) {
        resizing = active
        if !active { update(width: lastWidth, services: services) }
    }

    func update(width: CGFloat, services: [AIService]) {
        self.services = services
        let narrow = width < 1000
        // AppKit lays out the previous title before SwiftUI reports the new
        // size. During a drag, allow for one more step of contraction.
        let contraction = resizing ? max(0, lastWidth - width) : 0
        lastWidth = width
        let budget = max(narrow ? 810 : 1000, width - contraction)
        if compact != narrow { compact = narrow }
        let picker = ServiceSwitcher.Strip.size(compact: narrow, services: services).width
        // Reserve all native actions (including Share) and the title insets.
        let available = min(360, max(0, floor(budget) - picker - 440 - 44))
        if titleWidth != available { titleWidth = available }
    }
}

private struct PageTitle: View {
    let session: BrowserSession
    let fit: ToolbarFit
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Text(session.title)
            .font(.system(size: 13, weight: .semibold))
            .lineLimit(1)
            .truncationMode(.tail)
            .frame(maxWidth: fit.titleWidth)
            .padding(.horizontal, 22)
            .padding(.vertical, 4)
            .contentShape(Rectangle())
            .gesture(WindowDragGesture())
            .contentTransition(reduceMotion ? .identity : .opacity)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.13), value: session.title)
            .help(session.title)
    }
}

struct BrowserSurface: NSViewRepresentable {
    let view: WKWebView?
    let model: WorkspaceModel
    let service: AIService
    let single: Bool
    let draggingDivider: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    // Warm single-page switches can take place in the current event. SwiftUI
    // still owns the toolbar, cold starts and moves between grid cells.
    static func select(_ next: AIService, in model: WorkspaceModel) {
        let previous = model.active.view
        let host = previous?.superview as? Host
        let single = model.order.count == 1
        model.select(next)
        guard single, !model.clearing, model.selected == next, let host, host.single,
              host.window != nil, host.active === previous, !host.isHiddenOrHasHiddenAncestor,
              let page = model.active.view, page !== previous,
              page.superview == nil || page.superview === host else { return }
        host.show(page, service: next, order: model.serviceOrder, animate: !host.reduceMotion)
        model.active.focus()
    }

    @MainActor final class Host: NSView {
        var active: WKWebView?
        var service: AIService?
        var single = false
        var reduceMotion = false
        private var pageAnimationTimer: Timer?
        private var pageAnimationTarget: CGRect?
        private var pageAnimationStart = CGRect.zero
        private var pageAnimationStarted = 0.0
        private var hasFittedPage = false
        private let pageAnimationDuration = 0.25

        override var isFlipped: Bool { true }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if newWindow == nil {
                pageAnimationTimer?.invalidate()
                pageAnimationTimer = nil
                pageAnimationTarget = nil
            }
            super.viewWillMove(toWindow: newWindow)
        }

        var draggingDivider = false {
            didSet { if oldValue && !draggingDivider { fitPage(animated: false) } }
        }

        // AppKit coalesces changes within a layout pass. Use its display cadence
        // so the web view never has to wait for an independent resize timer.
        override func resizeSubviews(withOldSize oldSize: NSSize) {
            if inLiveResize || draggingDivider || (window != nil && !single) {
                if !needsLayout { needsLayout = true }
            } else {
                fitPage()
            }
        }

        override func layout() {
            super.layout()
            fitPage()
        }

        override func viewDidEndLiveResize() {
            super.viewDidEndLiveResize()
            fitPage(animated: false)
        }

        private func fitPage(animated: Bool = true) {
            guard let active, active.superview === self, !bounds.isEmpty, active.frame != bounds else { return }
            let target = bounds
            if pageAnimationTarget == target { return }
            pageAnimationTimer?.invalidate()
            pageAnimationTimer = nil
            pageAnimationTarget = nil
            guard animated, !reduceMotion, !inLiveResize, !draggingDivider,
                  hasFittedPage, let window, window.isVisible, !window.isMiniaturized,
                  window.alphaValue > 0.01, !active.frame.isEmpty else {
                active.frame = target
                hasFittedPage = true
                return
            }
            pageAnimationStart = active.frame
            pageAnimationStarted = ProcessInfo.processInfo.systemUptime
            pageAnimationTarget = target
            // Keep the motion in the AppKit/WebKit surface. A SwiftUI
            // animation on PaneGrid would re-layout every WebKit subtree on
            // each tick while a reply is streaming.
            let timer = Timer(timeInterval: 1.0 / 60.0, target: self,
                              selector: #selector(advancePageAnimation(_:)), userInfo: nil, repeats: true)
            pageAnimationTimer = timer
            RunLoop.main.add(timer, forMode: .common)
        }

        @objc private func advancePageAnimation(_ timer: Timer) {
            guard let active, let target = pageAnimationTarget, active.superview === self else {
                timer.invalidate()
                pageAnimationTimer = nil
                pageAnimationTarget = nil
                return
            }
            let progress = min(1, (ProcessInfo.processInfo.systemUptime - pageAnimationStarted) / pageAnimationDuration)
            let eased = 1 - pow(1 - progress, 3)
            active.frame = CGRect(
                x: pageAnimationStart.origin.x + (target.origin.x - pageAnimationStart.origin.x) * eased,
                y: pageAnimationStart.origin.y + (target.origin.y - pageAnimationStart.origin.y) * eased,
                width: pageAnimationStart.size.width + (target.size.width - pageAnimationStart.size.width) * eased,
                height: pageAnimationStart.size.height + (target.size.height - pageAnimationStart.size.height) * eased
            )
            if progress >= 1 {
                active.frame = target
                timer.invalidate()
                pageAnimationTimer = nil
                pageAnimationTarget = nil
                hasFittedPage = true
            }
        }

        override func willRemoveSubview(_ subview: NSView) {
            if subview === active { active = nil }
            super.willRemoveSubview(subview)
        }

        func show(_ page: WKWebView?, service next: AIService,
                  order: [AIService] = AIService.defaultCases, animate: Bool) {
            pageAnimationTimer?.invalidate()
            pageAnimationTimer = nil
            pageAnimationTarget = nil
            let previous = service
            let reattaching = page?.url != nil || page?.superview != nil
            let outgoing = active
            if let page, page.superview !== self { addSubview(page) }
            active = page
            fitPage(animated: false)
            page?.isHidden = false
            if outgoing !== page, outgoing?.superview === self { outgoing?.isHidden = true }
            if !animate || page == nil { layer?.removeAnimation(forKey: "pageChange") }
            // A cold selection passes through nil before the new web view exists.
            guard page != nil else { return }
            service = next
            guard animate, previous != next, previous != nil || reattaching else { return }
            let start = previous.flatMap { order.firstIndex(of: $0) } ?? 0
            let end = order.firstIndex(of: next) ?? 0
            // Each page enters from its own direction. Reusing the outgoing
            // page's remaining offset would lose motion on rapid reversals.
            let slide = CABasicAnimation(keyPath: "transform.translation.x")
            slide.fromValue = start <= end ? 9 : -9
            slide.toValue = 0
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0.86
            fade.toValue = 1
            let transition = CAAnimationGroup()
            transition.animations = [slide, fade]
            let inheritedDuration = NSAnimationContext.current.duration
            transition.duration = inheritedDuration > 0 ? min(inheritedDuration, 0.28) : 0.22
            transition.timingFunction = CAMediaTimingFunction(name: .easeOut)
            layer?.add(transition, forKey: "pageChange")
        }
    }

    func makeNSView(context: Context) -> Host {
        let host = Host(frame: .zero)
        host.wantsLayer = true
        return host
    }

    func updateNSView(_ host: Host, context: Context) {
        // SwiftUI can keep an outgoing grid alive while the same page moves to a new host.
        guard single == (model.order.count == 1), model.visible.contains(service) else { return }
        host.reduceMotion = reduceMotion
        host.draggingDivider = draggingDivider
        let coordinator = context.coordinator
        guard host.active !== view || host.single != single else {
            if reduceMotion { host.layer?.removeAnimation(forKey: "pageChange") }
            return
        }
        // A zoomed cell can become the single-page host and later return to
        // the grid. Drop parked pages and restore click tracking on re-entry.
        coordinator.stop()
        if host.single && !single {
            for page in host.subviews where page !== view { page.removeFromSuperview() }
        }
        host.single = single
        host.show(view, service: service, order: model.serviceOrder, animate: single && !reduceMotion)
        guard let view else { return }
        if !single { coordinator.observe(view, model: model, service: service) }
        DispatchQueue.main.async { [weak model, weak view] in
            guard let model, model.selected == service, let view, model.active.view === view else { return }
            model.active.focus()
        }
    }
    func makeCoordinator() -> Coordinator { Coordinator() }
    static func dismantleNSView(_ host: Host, coordinator: Coordinator) { coordinator.stop() }

    // Observe the native click without adding a transparent view over WebKit.
    @MainActor final class Coordinator {
        private var monitor: Any?
        func observe(_ view: WKWebView, model: WorkspaceModel, service: AIService) {
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown]) {
                [weak view, weak model] event in
                // Check the event target first. activate() already validates the
                // selected and visible services, including during reparenting.
                guard let view, let window = view.window, event.window === window,
                      let model, model.selected != service else { return event }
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
