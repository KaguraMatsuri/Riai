import Observation
import WebKit

@MainActor @Observable
final class WorkspaceModel {
    // Keep layout preferences separate from the website profiles and chat history.
    private struct Layout: Codable, Equatable, Sendable {
        var order: [AIService] = [.grok]
        var selected = AIService.grok
        var expanded = false
        var stacked = false
        var split = CGPoint(x: 0.5, y: 0.5)

        var valid: Bool {
            order.contains(selected) && Set(order).count == order.count &&
                (!expanded || order.count > 1) && (0...1).contains(split.x) && (0...1).contains(split.y)
        }
    }

    private static let layoutKey = "workspaceLayout.v1"
    // One FIFO for all workspace instances. No work here waits on the UI.
    private static let layoutWrites: DispatchQueue = {
        let queue = DispatchQueue(label: "Riai.layout", qos: .utility)
        _ = NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification,
                                                   object: nil, queue: nil) { _ in queue.sync {} }
        return queue
    }()
    private let defaults: UserDefaults
    private let sessions: [AIService: BrowserSession]
    private let suspensionDelay: Duration
    private var layout: Layout
    var order: [AIService] { layout.order }
    var selected: AIService { layout.selected }
    var expanded: Bool { layout.expanded }
    private(set) var clearing = false
    var stacked: Bool {
        get { layout.stacked }
        set { edit { $0.stacked = newValue } }
    }
    var split: CGPoint {
        get { layout.split }
        set { edit { $0.split = newValue } }
    }
    var visible: [AIService] { expanded ? [selected] : order }
    var active: BrowserSession { session(selected) }
    var library: Library { active.library }
    var language: AppLanguage { active.language }
    var languageSelection: AppLanguage {
        get { active.languageSelection }
        set { for pane in sessions.values { pane.languageSelection = newValue } }
    }
    var usesGlassStyle: Bool {
        get { active.usesGlassStyle }
        set { for pane in sessions.values { pane.usesGlassStyle = newValue } }
    }
    var downloading: Bool { sessions.values.contains { $0.files.active > 0 } }

    // Sessions stay lightweight until the main window starts loading pages.
    init(defaults: UserDefaults = .standard, temporary: Bool = false, suspensionDelay: Duration = .seconds(600)) {
        self.defaults = defaults
        self.suspensionDelay = suspensionDelay
        Self.layoutWrites.sync {}
        if let data = defaults.data(forKey: Self.layoutKey),
           let saved = try? PropertyListDecoder().decode(Layout.self, from: data), saved.valid {
            layout = saved
        } else {
            layout = Layout()
        }
        let library = Library(defaults: defaults)
        sessions = Dictionary(uniqueKeysWithValues: AIService.allCases.map { service in
            let pane = BrowserSession(service: service, dataStore: temporary ? .nonPersistent() : nil,
                                      defaults: defaults, library: library)
            return (service, pane)
        })
    }

    func session(_ service: AIService) -> BrowserSession { sessions[service]! }

    // Keep the foreground path synchronous so a manual selection never waits
    // for the window's background startup queue.
    func startVisiblePages(load: (BrowserSession) -> Void) {
        guard !Task.isCancelled, !clearing else { return }
        let first = active
        if first.view == nil { load(first) }
        for service in visible where service != first.service && session(service).view == nil {
            load(session(service))
        }
    }

    func startPages(load: (BrowserSession) -> Void = { $0.start() }) async {
        startVisiblePages(load: load)
        let first = active
        guard let initialView = first.view else { return }

        for service in AIService.allCases where session(service).view == nil {
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
            // Clearing data can finish before the sleep ends. Never resume
            // a previous profile's queue after the original view is replaced.
            guard !Task.isCancelled, !clearing, first.view === initialView else { return }
            let pane = session(service)
            guard pane.view == nil, !visible.contains(service) else { continue }
            load(pane)
            // Use a real viewport for responsive sites. The existing host
            // fits and unhides this same view when the user selects it.
            pane.scheduleSuspension(after: suspensionDelay)
            pane.view?.isHidden = true
            if let size = active.view?.bounds.size, size.width > 0, size.height > 0 {
                pane.view?.setFrameSize(size)
            }
        }
    }

    // Focus and geometry changes inside a split must never restart a hidden
    // page's deadline or put a visible, unselected pane to sleep.
    private func applyLayout(_ next: Layout) {
        let previous = visible
        layout = next
        let current = visible
        for service in current where !previous.contains(service) {
            session(service).cancelSuspension()
            session(service).resumeDiscardedPage()
        }
        for service in previous where !current.contains(service) {
            session(service).scheduleSuspension(after: suspensionDelay)
        }
    }

    // Only resize existing, detached pages once expansion has settled. WebKit
    // requires main-actor access, so leave a turn between viewport changes.
    func prepareExpandedPages(for service: AIService) async {
        guard let front = session(service).view else { return }
        let size = front.bounds.size
        guard size.width > 0, size.height > 0 else { return }
        for other in AIService.allCases where other != service {
            guard expanded, !clearing, selected == service, active.view === front,
                  front.window != nil, !front.inLiveResize, front.bounds.size == size else { return }
            guard let page = session(other).view, page.window == nil, !page.isHidden, !page.isLoading,
                  page.url != nil, page.frame.size != size else { continue }
            page.setFrameSize(size)
            await Task.yield()
        }
    }

    // Persist a complete, valid layout once per command, never per mouse move.
    private func edit(_ update: (inout Layout) -> Void) {
        guard !clearing else { return }
        var next = layout
        update(&next)
        guard next != layout, next.valid else { return }
        applyLayout(next)
        // UserDefaults supports concurrent access. Only send the immutable
        // snapshot and the store, never the observable workspace or web views.
        nonisolated(unsafe) let store = defaults
        Self.layoutWrites.async { [next, key = Self.layoutKey] in
            guard let data = try? PropertyListEncoder().encode(next) else { return }
            store.set(data, forKey: key)
        }
    }

    func activate(_ service: AIService) {
        guard selected != service, visible.contains(service) else { return }
        edit { $0.selected = service }
    }

    // Direct switches always leave split view, even for the already active pane.
    func select(_ service: AIService) {
        edit {
            $0.order = [service]
            $0.selected = service
            $0.expanded = false
        }
        active.focus()
    }

    func add(_ service: AIService) {
        edit {
            if !$0.order.contains(service) { $0.order.append(service) }
            $0.expanded = false
            $0.selected = service
        }
        active.focus()
    }

    func showAll() {
        edit { next in
            next.order += AIService.allCases.filter { !next.order.contains($0) }
            next.expanded = false
        }
    }

    func toggleExpand(_ service: AIService) {
        guard order.count > 1, order.contains(service) else { return }
        edit {
            $0.selected = service
            $0.expanded.toggle()
        }
    }

    func swap(_ service: AIService, with target: AIService) {
        guard !expanded, let from = order.firstIndex(of: service), let to = order.firstIndex(of: target),
              from != to else { return }
        edit {
            $0.order.swapAt(from, to)
            $0.selected = service
        }
    }

    func moveFirst(_ service: AIService) {
        guard let index = order.firstIndex(of: service) else { return }
        edit {
            $0.order.remove(at: index)
            $0.order.insert(service, at: 0)
            $0.selected = service
        }
        active.focus()
    }

    func remove(_ service: AIService) {
        guard order.count > 1, let index = order.firstIndex(of: service) else { return }
        edit {
            $0.order.remove(at: index)
            if $0.selected == service { $0.selected = $0.order[min(index, $0.order.count - 1)] }
            $0.expanded = false
        }
    }

    func resetWorkspace() {
        guard !clearing else { return }
        applyLayout(Layout())
        Self.layoutWrites.sync {}
        defaults.removeObject(forKey: Self.layoutKey)
        for pane in sessions.values { pane.pageZoom = 1 }
    }

    func resetSettings() {
        guard !clearing else { return }
        resetWorkspace()
        languageSelection = .automatic
        usesGlassStyle = true
        defaults.removeObject(forKey: "hotKey")
        defaults.removeObject(forKey: "menuBar")
        defaults.removeObject(forKey: "automaticUpdates")
    }

    func open(_ link: SidebarLink) {
        guard !clearing, let service = AIService.matching(link.url) else { return }
        // Resolve the explicit destination before selection can restore a discarded tab.
        let pane = session(service)
        if pane.view == nil { pane.start(at: link.url) }
        else { pane.navigate(link.url) }
        if visible.contains(service) { activate(service) } else { select(service) }
    }

    func refreshLanguage() {
        for pane in sessions.values { pane.refreshAutomaticLanguage() }
    }

    func refreshAccent() {
        for pane in sessions.values { pane.refreshWebsiteAccent() }
    }

    func clearData() async {
        guard !clearing, !downloading else { return }
        clearing = true
        for pane in sessions.values { pane.beginClearing() }
        library.clearAll()
        for pane in sessions.values { await pane.removeWebsiteData() }
        clearing = false
        for service in visible { session(service).start() }
    }
}
