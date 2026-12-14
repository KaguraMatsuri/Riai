import AppKit
import CryptoKit
import SwiftUI
import Testing
@testable import Riai

private final class ReleaseFixture: URLProtocol, @unchecked Sendable {
    static let signer = Curve25519.Signing.PrivateKey()
    static let payload = Data(repeating: 42, count: 65536)

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        guard var url = request.url else { return }
        let body: Data
        switch url.lastPathComponent {
        case "latest":
            url = RiaiRelease.releases.appending(path: "tag/v1.10")
            body = Data()
        case "Riai-1.10.dmg.sig":
            let message = Data("Riai-1.10.dmg".utf8) + Data(SHA256.hash(data: Self.payload))
            body = try! Self.signer.signature(for: message)
        case "Riai-1.10.dmg":
            body = Self.payload
        default:
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                                       headerFields: ["Content-Length": "\(body.count)"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if !body.isEmpty { client?.urlProtocol(self, didLoad: body) }
        client?.urlProtocolDidFinishLoading(self)
    }
}

@Suite(.serialized) @MainActor
struct SoftwareUpdateTests {
    @Test func versionsAndReleaseOrigins() throws {
        let current = try #require(RiaiRelease("1.9"))
        #expect(RiaiRelease("1.10")?.isNewer(than: current) == true)
        #expect(RiaiRelease("1.9.1")?.isNewer(than: current) == true)
        #expect(RiaiRelease("1.9.0")?.isNewer(than: current) == false)
        #expect(RiaiRelease("1.8.9")?.isNewer(than: current) == false)
        for invalid in ["", "1", "1.2.3.4", "1.1-beta", "1.3?test", "1..2", "1.2/../3", "-1.1"] {
            #expect(RiaiRelease(invalid) == nil)
        }
        for url in ["https://github.com/other/Riai/releases/tag/v2.0",
                    "https://github.com.example/KaguraMatsuri/Riai/releases/tag/v2.0",
                    "http://github.com/KaguraMatsuri/Riai/releases/tag/v2.0"] {
            #expect(RiaiRelease(tagURL: try #require(URL(string: url))) == nil)
        }
    }

    private func source(at directory: URL, key: Data = ReleaseFixture.signer.publicKey.rawRepresentation) -> UpdateDownload {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ReleaseFixture.self]
        return UpdateDownload(session: URLSession(configuration: config), directory: directory, publicKey: key)
    }

    private func waitFor(_ predicate: () -> Bool) async throws {
        let end = ContinuousClock.now + .seconds(8)
        while !predicate() {
            guard ContinuousClock.now < end else { throw URLError(.timedOut) }
            try await Task.sleep(for: .milliseconds(15))
        }
    }

    @Test func automaticDownloadReopensReadyWindowAndValidatesCachedImage() async throws {
        let dir = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let transfer = source(at: dir)
        let updater = SoftwareUpdate(version: "1.9", source: transfer)
        var presentations: [SoftwareUpdate.Phase] = []
        updater.check(automatic: true) { presentations.append(updater.phase) }
        try await waitFor { presentations.count == 2 || updater.phase == .failed }
        guard case .ready(let update) = updater.phase else {
            Issue.record("Expected a verified update, got \(updater.phase)")
            return
        }
        #expect(presentations == [.downloading("1.10", nil), .ready(update)])
        #expect(try Data(contentsOf: update.file) == ReleaseFixture.payload)
        let key = ReleaseFixture.signer.publicKey.rawRepresentation
        let changedVersion = try #require(RiaiRelease("1.11"))
        #expect(throws: URLError.self) {
            try changedVersion.verify(update.file, signature: update.signature, publicKey: key)
        }
        try Data([1, 2, 3]).write(to: update.file)
        #expect(throws: URLError.self) {
            try update.release.verify(update.file, signature: update.signature, publicKey: key)
        }
        _ = try await transfer.fetch(update.release, progress: { _ in }, verifying: {})
        #expect(try Data(contentsOf: update.file) == ReleaseFixture.payload)
        updater.check { presentations.append(updater.phase) }
        #expect(presentations.last == .ready(update))
    }

    @Test func invalidSignatureDoesNotInstallOrCache() async throws {
        let dir = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let updater = SoftwareUpdate(version: "1.0", source: source(at: dir, key: Data(repeating: 3, count: 32)))
        updater.check {}
        try await waitFor { updater.phase == .failed }
        #expect(!FileManager.default.fileExists(atPath: dir.appending(path: "Riai-1.10.dmg").path))
    }

    @Test func readyWindowFitsLocalizedControls() async throws {
        _ = NSApplication.shared
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        let dir = URL.temporaryDirectory.appending(path: suite)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: dir)
        }
        let model = WorkspaceModel(defaults: defaults, temporary: true)
        let updater = SoftwareUpdate(version: "1.0", source: source(at: dir))
        updater.check {}
        try await waitFor { if case .ready = updater.phase { return true }; return false }
        for language in AppLanguage.allCases where language != .automatic {
            model.languageSelection = language
            let view = NSHostingView(rootView: UpdateWindow(updater: updater, model: model))
            let size = view.fittingSize
            #expect(size.width == 438)
            #expect(size.height > 140 && size.height < 310)
            #expect(language.text(.updateReady, inserting: "1.10").contains("1.10"))
        }
    }

    @Test func cancellationAndSilentCheck() async throws {
        let dir = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let updater = SoftwareUpdate(version: "1.10", source: source(at: dir))
        var windows = 0
        updater.check(automatic: true) { windows += 1 }
        updater.cancel()
        updater.check(automatic: true) { windows += 1 }
        try await waitFor { updater.phase == .current }
        #expect(windows == 0)
        #expect(!FileManager.default.fileExists(atPath: dir.path))
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["RIAI_TEST_SIGNED_DMG"] != nil))
    func verifySignedPackageAndRollBack() async throws {
        let image = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["RIAI_TEST_SIGNED_DMG"]))
        let plist = try Data(contentsOf: URL(fileURLWithPath: "Packaging/Info.plist"))
        let info = try #require(PropertyListSerialization.propertyList(from: plist, format: nil) as? [String: Any])
        let version = try #require(info["CFBundleShortVersionString"] as? String)
        let release = try #require(RiaiRelease(version))
        let signature = try Data(contentsOf: image.appendingPathExtension("sig"))
        let encoded = try #require(info["RiaiUpdatePublicKey"] as? String)
        let key = try #require(Data(base64Encoded: encoded))
        let signed = VerifiedUpdate(release: release, file: image, signature: signature)
        let dir = URL.temporaryDirectory.appending(path: UUID().uuidString)
        let app = dir.appending(path: "Riai.app")
        try FileManager.default.createDirectory(at: app.appending(path: "Contents"), withIntermediateDirectories: true)
        let identity = try FileManager.default.attributesOfItem(atPath: app.path)[.systemFileNumber] as? NSNumber
        defer { try? FileManager.default.removeItem(at: dir) }
        let old = app.appending(path: "Contents/original")
        try plist.write(to: app.appending(path: "Contents/Info.plist"))
        try Data([1]).write(to: old)
        let installer = try await Task.detached {
            try UpdateInstaller.prepare(signed, installed: app, publicKey: key)
        }.value
        defer { installer.discard() }
        try installer.exchange()
        #expect(try FileManager.default.attributesOfItem(atPath: app.path)[.systemFileNumber] as? NSNumber == identity)
        #expect(!FileManager.default.fileExists(atPath: old.path))
        #expect(FileManager.default.isExecutableFile(atPath: app.appending(path: "Contents/MacOS/Riai").path))
        try installer.exchange()
        #expect(try Data(contentsOf: old) == Data([1]))
    }
}
