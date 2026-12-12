import AppKit

@MainActor
final class StandardMenuLanguage: NSObject {
    static let shared = StandardMenuLanguage()

    private static let rootKeys: Set<String> = ["File", "Edit", "View", "Window", "Help"]
    private static let appName = "Riai"

    private struct Catalog {
        let bundle: Bundle
        let table: String
        let languages: [String: [String: String]]

        init?(bundle: Bundle?, table: String) {
            guard let bundle, let directory = bundle.resourceURL else { return nil }
            self.bundle = bundle
            self.table = table
            // Read the available string keys from the system's existing localization resources.
            let file = directory.appending(path: table + ".loctable")
            if let data = try? Data(contentsOf: file),
               let raw = try? PropertyListSerialization.propertyList(from: data, format: nil)
                   as? [String: [String: Any]] {
                languages = raw.mapValues { $0.compactMapValues { $0 as? String } }
            } else {
                languages = Dictionary(uniqueKeysWithValues: bundle.localizations.compactMap { locale in
                    guard let path = bundle.path(forResource: table, ofType: "strings",
                                                 inDirectory: nil, forLocalization: locale),
                          let values = NSDictionary(contentsOfFile: path) as? [String: String] else { return nil }
                    return (locale, values)
                })
            }
        }

        func labels(for tag: String) -> [String: String] {
            for id in Bundle.preferredLocalizations(from: languages.keys.sorted(), forPreferences: [tag]) {
                if let labels = languages[id] { return labels }
            }
            return languages["en"] ?? [:]
        }
    }

    private static let catalogs = [
        Catalog(bundle: Bundle(identifier: "com.apple.SwiftUI"), table: "MainMenu"),
        Catalog(bundle: Bundle(for: NSMenu.self), table: "MenuCommands"),
    ].compactMap { $0 }

    private final class TitleChange: NSObject {
        let original: String
        let translated: String

        init(original: String, translated: String) {
            self.original = original
            self.translated = translated
        }
    }

    private let changes = NSMapTable<NSMenuItem, TitleChange>.weakToStrongObjects()
    private var selection = AppLanguage.automatic
    private var replacements: [String: String] = [:]
    private var standardRoots: Set<String> = []
    private var observing = false
    private var queued = false
    private var applying = false

    func select(_ language: AppLanguage) {
        if selection != language {
            selection = language
            loadLabels()
        }
        if observing && language == .automatic {
            NotificationCenter.default.removeObserver(self)
            observing = false
        } else if !observing && language != .automatic {
            observing = true
            let center = NotificationCenter.default
            for name in [NSMenu.didAddItemNotification, NSMenu.didChangeItemNotification,
                         NSMenu.didBeginTrackingNotification] {
                center.addObserver(self, selector: #selector(menuChanged(_:)), name: name, object: nil)
            }
        }
        queueUpdate()
    }

    private func loadLabels() {
        replacements = [:]
        standardRoots = Self.rootKeys
        guard selection != .automatic else { return }
        for catalog in Self.catalogs {
            let english = catalog.languages["en"] ?? [:]
            let selected = catalog.labels(for: selection.rawValue)
            let system = Locale.preferredLanguages.map { catalog.labels(for: $0) }
            for (key, fallback) in english.sorted(by: { $0.key < $1.key }) {
                let defaults = catalog.bundle.localizedString(forKey: key, value: fallback, table: catalog.table)
                let target = format(selected[key] ?? fallback)
                for original in [defaults] + system.compactMap({ $0[key] }) + [fallback] {
                    let source = format(original)
                    if replacements[source] == nil { replacements[source] = target }
                    if Self.rootKeys.contains(key) { standardRoots.insert(source) }
                }
            }
        }
    }

    private func format(_ label: String) -> String {
        label.replacingOccurrences(of: "%1$@", with: Self.appName)
            .replacingOccurrences(of: "%@", with: Self.appName)
    }

    @objc private func menuChanged(_ note: Notification) {
        guard !applying, !queued, selection != .automatic,
              let menu = note.object as? NSMenu, let main = NSApp.mainMenu else { return }
        var root = menu
        while let parent = root.supermenu { root = parent }
        if root === main { queueUpdate() }
    }

    private func queueUpdate() {
        guard !queued else { return }
        queued = true
        // SwiftUI may rebuild the commands when the language binding is updated.
        Task { @MainActor in
            queued = false
            apply()
        }
    }

    private func sourceTitle(_ item: NSMenuItem) -> String {
        if let change = changes.object(forKey: item), item.title == change.translated { return change.original }
        return item.title
    }

    private func applyTitle(_ item: NSMenuItem) {
        let existing = changes.object(forKey: item)
        let source = existing.flatMap { item.title == $0.translated ? $0.original : nil } ?? item.title
        let title = replacements[source] ?? source
        if title == source {
            if existing != nil { changes.removeObject(forKey: item) }
        } else if existing?.translated != title || existing?.original != source {
            changes.setObject(TitleChange(original: source, translated: title), forKey: item)
        }
        // The menu bar draws the submenu's title. The containing item also has its own label.
        if let submenu = item.submenu, submenu.title == source || submenu.title == item.title,
           submenu.title != title {
            submenu.title = title
        }
        if item.title != title { item.title = title }
    }

    private func apply() {
        applying = true
        defer { applying = false }
        if selection == .automatic {
            for item in changes.keyEnumerator().allObjects.compactMap({ $0 as? NSMenuItem }) {
                applyTitle(item)
            }
            return
        }
        for item in NSApp.mainMenu?.items ?? [] {
            let original = sourceTitle(item)
            guard original == Self.appName || standardRoots.contains(original) else { continue }
            if original != Self.appName { applyTitle(item) }
            if let submenu = item.submenu { applyItems(in: submenu) }
        }
    }

    private func applyItems(in menu: NSMenu) {
        guard menu !== NSApp.servicesMenu else { return }
        for item in menu.items where !item.isSeparatorItem && !(item.target is NSWindow) {
            applyTitle(item)
            if let submenu = item.submenu { applyItems(in: submenu) }
        }
    }
}
