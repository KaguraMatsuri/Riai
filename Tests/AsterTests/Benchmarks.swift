import AppKit
import SwiftUI
import Testing
import WebKit
@testable import Aster

/// Run one variant per process so WebKit and SwiftUI caches don't contaminate the other variant.
@MainActor
struct Benchmarks {
    private var mode: String { ProcessInfo.processInfo.environment["ASTER_BENCH"] ?? "" }

    private func footprintMiB() throws -> Double {
        var info = task_vm_info_data_t()
        let capacity = MemoryLayout.size(ofValue: info) / MemoryLayout<integer_t>.stride
        var count = mach_msg_type_number_t(capacity)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: capacity) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        try #require(result == KERN_SUCCESS)
        return Double(info.phys_footprint) / 1_048_576
    }

    private func wait(until predicate: () -> Bool) async throws {
        let limit = ContinuousClock.now + .seconds(10)
        while !predicate() {
            guard ContinuousClock.now < limit else { throw CocoaError(.coderValueNotFound) }
            try await Task.sleep(for: .milliseconds(25))
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["ASTER_BENCH"] != nil))
    func pageChanges() async throws {
        _ = NSApplication.shared
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let frame = NSRect(x: 0, y: 0, width: 1260, height: 820)
        let start = ContinuousClock.now
        let window = NSWindow(contentRect: frame, styleMask: [.titled, .resizable, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let browser: WKWebView
        let session = BrowserSession(dataStore: .nonPersistent(), defaults: defaults)
        defer { session.shutDown() }
        if mode == "bare" {
            let config = WKWebViewConfiguration()
            config.websiteDataStore = .nonPersistent()
            browser = WKWebView(frame: frame, configuration: config)
            window.contentView = browser
        } else {
            session.start(at: nil)
            browser = try #require(session.view)
            session.enhanced = mode == "enhanced"
            window.contentView = NSHostingView(rootView: Workspace(session: session))
        }
        let host = try #require(window.contentView)
        host.layoutSubtreeIfNeeded()
        let initial = start.duration(to: .now)
        let rows = (1...100).map { "<a style='display:block' href='/c/fixture-\($0)'>Conversation \($0)</a>" }.joined()
        let blocks = String(repeating: "<article><h3>Swift</h3><pre>let answer = 42</pre></article>", count: 500)
        browser.loadHTMLString("""
          <title>Baseline</title><style>body{margin:0;display:flex}aside{width:230px;height:100vh;overflow:auto}main{flex:1}</style>
          <aside>\(rows)</aside><main><textarea>draft</textarea>\(blocks)</main>
          """, baseURL: Site.home)
        try await wait { !browser.isLoading && browser.title == "Baseline" }
        if mode != "bare" {
            try await wait { session.title == "Baseline" }
            host.layoutSubtreeIfNeeded()
            try #require(browser.window === window)
            if mode == "enhanced" { try await wait { session.library.loaded.count == 100 } }
        }
        if let output = ProcessInfo.processInfo.environment["ASTER_RENDER"], mode != "bare" {
            let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            try bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: output))
        }
        let baseline = try footprintMiB()
        var milliseconds: [Double] = []
        for index in 1...100 {
            let begin = ProcessInfo.processInfo.systemUptime
            let path = try await browser.evaluateJavaScript("""
                history.replaceState({}, "", "/c/fixture-\(index)");
                document.title = "Conversation \(index)";
                document.querySelector("h3").innerText = document.title;
                location.pathname
                """) as? String
            try #require(path == "/c/fixture-\(index)")
            milliseconds.append((ProcessInfo.processInfo.systemUptime - begin) * 1000)
            try await Task.sleep(for: .milliseconds(240))
        }
        try await Task.sleep(for: .milliseconds(600))
        if mode != "bare" {
            #expect(session.current?.title == "Conversation 100")
            #expect(session.view === browser)
            #expect(session.library.recent.count >= 90)
            if mode == "enhanced" { #expect(session.library.loaded.count == 100) }
        }
        let footprint = try footprintMiB()
        let idleAt = ProcessInfo.processInfo.systemUptime
        let cpuStart = clock()
        try await Task.sleep(for: .seconds(5))
        let cpuPercent = 100 * Double(clock() - cpuStart) / Double(CLOCKS_PER_SEC) / (ProcessInfo.processInfo.systemUptime - idleAt)
        print("BENCH \(mode) layout=\(initial) hostMiB=\(baseline)->\(footprint) idleCPU%=\(cpuPercent) JSroundtripP95ms=\(milliseconds.sorted()[94])")
    }
}
