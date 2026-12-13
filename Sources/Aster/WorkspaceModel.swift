import Observation
import WebKit

@MainActor @Observable
final class WorkspaceModel {
    private let sessions: [AIService: BrowserSession]
    private(set) var order: [AIService] = [.grok]
    private(set) var selected = AIService.grok
    private(set) var expanded = false
    private(set) var clearing = false
    var stacked = false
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

    // Sessions are lightweight. Only a displayed service allocates a WebKit
    // profile and web view. Every pane uses the same native favorites library.
    init(defaults: UserDefaults = .standard, temporary: Bool = false) {
        let library = Library(defaults: defaults)
        sessions = Dictionary(uniqueKeysWithValues: AIService.allCases.map { service in
            let pane = BrowserSession(service: service, dataStore: temporary ? .nonPersistent() : nil,
                                      defaults: defaults, library: library)
            return (service, pane)
        })
    }

    func session(_ service: AIService) -> BrowserSession { sessions[service]! }

    func activate(_ service: AIService) {
        guard !clearing, visible.contains(service), selected != service else { return }
        selected = service
    }

    func select(_ service: AIService) {
        guard !clearing else { return }
        if !order.contains(service), let index = order.firstIndex(of: selected) {
            order[index] = service
        }
        selected = service
        active.focus()
    }

    func add(_ service: AIService) {
        guard !clearing else { return }
        if !order.contains(service) { order.append(service) }
        expanded = false
        selected = service
        active.focus()
    }

    func showAll() {
        guard !clearing else { return }
        order += AIService.allCases.filter { !order.contains($0) }
        expanded = false
    }

    func toggleExpand(_ service: AIService) {
        guard !clearing, order.count > 1, order.contains(service) else { return }
        selected = service
        expanded.toggle()
    }

    func moveFirst(_ service: AIService) {
        guard !clearing, let index = order.firstIndex(of: service) else { return }
        order.remove(at: index)
        order.insert(service, at: 0)
        selected = service
        active.focus()
    }

    func remove(_ service: AIService) {
        guard !clearing, order.count > 1, let index = order.firstIndex(of: service) else { return }
        order.remove(at: index)
        if selected == service { selected = order[min(index, order.count - 1)] }
        expanded = false
    }

    func open(_ link: SidebarLink) {
        guard !clearing, let service = AIService.matching(link.url) else { return }
        select(service)
        if active.view == nil { active.start(at: link.url) }
        else { active.navigate(link.url) }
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
