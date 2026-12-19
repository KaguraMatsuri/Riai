import AppKit
import SwiftUI
import Testing
import WebKit
@testable import Riai

/// Run one variant per process so WebKit and SwiftUI caches don't contaminate the other variant.
@MainActor
struct Benchmarks {
    private var mode: String { ProcessInfo.processInfo.environment["RIAI_BENCH"] ?? "" }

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

    @Test(.enabled(if: ProcessInfo.processInfo.environment["RIAI_BENCH"] != nil))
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
        let model = WorkspaceModel(defaults: defaults, temporary: true)
        let session = model.active
        defer { session.shutDown() }
        if mode == "bare" {
            let config = WKWebViewConfiguration()
            config.websiteDataStore = .nonPersistent()
            browser = WKWebView(frame: frame, configuration: config)
            window.contentView = browser
        } else {
            session.start(at: nil)
            browser = try #require(session.view)
            session.usesGlassStyle = mode == "styled"
            window.contentView = NSHostingView(rootView: Workspace(model: model))
        }
        let host = try #require(window.contentView)
        host.layoutSubtreeIfNeeded()
        let initial = start.duration(to: .now)
        let rows = (1...100).map { "<a style='display:block' href='/c/fixture-\($0)'>Conversation \($0)</a>" }.joined()
        let blocks = String(repeating: "<article><h3>Swift</h3><pre>let answer = 42</pre></article>", count: 500)
        browser.loadHTMLString("""
          <title>Baseline</title><style>body{margin:0;display:flex}aside{width:230px;height:100vh;overflow:auto}main{flex:1}</style>
          <aside id="app-sidebar">\(rows)</aside><main><textarea>draft</textarea>\(blocks)</main>
          """, baseURL: Site.home)
        try await wait { !browser.isLoading && browser.title == "Baseline" }
        if mode != "bare" {
            try await wait { session.title == "Baseline" }
            host.layoutSubtreeIfNeeded()
            try #require(browser.window === window)
        }
        if let output = ProcessInfo.processInfo.environment["RIAI_RENDER"], mode != "bare" {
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
        }
        let footprint = try footprintMiB()
        let idleAt = ProcessInfo.processInfo.systemUptime
        let cpuStart = clock()
        try await Task.sleep(for: .seconds(5))
        let cpuPercent = 100 * Double(clock() - cpuStart) / Double(CLOCKS_PER_SEC) / (ProcessInfo.processInfo.systemUptime - idleAt)
        print("BENCH \(mode) layout=\(initial) hostMiB=\(baseline)->\(footprint) idleCPU%=\(cpuPercent) JSroundtripP95ms=\(milliseconds.sorted()[94])")
    }
}

extension Benchmarks {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["RIAI_BENCH"] == "split"))
    func splitWorkspace() async throws {
        _ = NSApplication.shared
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = WorkspaceModel(defaults: defaults, temporary: true)
        defer { for site in AIService.defaultCases { model.session(site).shutDown() } }
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1440, height: 900),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let host = NSHostingView(rootView: Workspace(model: model))
        let blocks = String(repeating: "<article><h3>Test</h3><pre>let answer = 42</pre></article>", count: 500)
        var original: [WKWebView] = []
        for service in AIService.defaultCases {
            let pane = model.session(service)
            pane.start(at: nil)
            let view = try #require(pane.view)
            original.append(view)
            if service == .grok { window.contentView = host } else { model.add(service) }
            view.loadHTMLString("<title>Ready</title><textarea>draft</textarea>" + blocks, baseURL: service.home)
            try await wait { pane.title == "Ready" && view.window === window && !view.isLoading }
            try await Task.sleep(for: .milliseconds(350))
            let windows = AIService.defaultCases.compactMap { model.session($0).view }
            #expect(windows.count == model.order.count)
            print("SPLIT visible=\(windows.count) hostMiB=\(try footprintMiB())")
        }
        let start = ProcessInfo.processInfo.systemUptime
        let initial = clock()
        try await Task.sleep(for: .seconds(3))
        let cpu = 100 * Double(clock() - initial) / Double(CLOCKS_PER_SEC) / (ProcessInfo.processInfo.systemUptime - start)
        model.toggleExpand(.grok)
        try await wait { original.dropFirst().allSatisfy { $0.window == nil } }
        model.toggleExpand(.grok)
        try await wait { original.allSatisfy { $0.window === window } }
        let restored = AIService.defaultCases.compactMap { model.session($0).view }
        #expect(restored == original)
        print("SPLIT idleHostCPU%=\(cpu) restored=\(restored.count) hostMiB=\(try footprintMiB())")
    }
}

extension Benchmarks {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["RIAI_BENCH"] == "render"))
    func mixedReplyRendering() async throws {
        _ = NSApplication.shared
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        for site in AIService.allCases {
            let session = BrowserSession(service: site, dataStore: .nonPersistent(), defaults: defaults)
            defer { session.shutDown() }
            session.start(at: nil)
            let web = try #require(session.view)
            web.frame = CGRect(x: 0, y: 0, width: 1180, height: 760)
            web.loadHTMLString("<title>Ready</title><main></main><textarea>draft</textarea>", baseURL: site.home)
            try await wait { session.canToggleSidebar && !web.isLoading }
            let result = try await web.evaluateJavaScript("""
                (() => {
                    const root = document.querySelector('main');
                    const block = '<article><div class="markdown"><pre><code>' +
                        '<span>let a = 1; </span>'.repeat(32) + '</code></pre><table>' +
                        '<tr><td>1</td><td>2</td></tr>'.repeat(4) + '</table><math><mi>x</mi></math>' +
                        '<svg>' + '<rect width="10" height="10"/>'.repeat(18) + '</svg></div></article>';
                    const samples = [];
                    root.innerHTML = block.repeat(100);
                    const height = root.offsetHeight;
                    for (let i = 0; i < 7; i++) {
                        const start = performance.now();
                        for (let j = 0; j < 16; j++) {
                            root.lastElementChild.outerHTML = block;
                            if (root.offsetHeight !== height) return null;
                        }
                        samples.push(performance.now() - start);
                    }
                    if (document.querySelector('textarea').value !== 'draft' ||
                        root.querySelectorAll('svg').length !== 100) return null;
                    return samples.sort((a,b) => a-b)[3];
                })()
                """)
            let duration = try #require(result as? Double)
            print("BENCH \(site.rawValue) render16ms=\(duration)")
        }
    }
}
