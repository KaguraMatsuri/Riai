import CryptoKit
import Foundation
import Synchronization

struct RiaiRelease: Equatable, Sendable {
    static let releases = URL(string: "https://github.com/KaguraMatsuri/Riai/releases")!
    static let maximumSize: Int64 = 128 * 1024 * 1024
    let version: String
    private let numbers: [Int]

    init?(_ version: String) {
        let parts = version.split(separator: ".", omittingEmptySubsequences: false)
        guard (2...3).contains(parts.count),
              parts.allSatisfy({ (1...6).contains($0.count) && $0.allSatisfy { $0.isASCII && $0.isNumber } })
        else { return nil }
        self.version = version
        numbers = parts.compactMap { Int($0) } + (parts.count == 2 ? [0] : [])
    }

    init?(tagURL: URL) {
        let prefix = Self.releases.absoluteString + "/tag/v"
        guard tagURL.absoluteString.hasPrefix(prefix) else { return nil }
        self.init(String(tagURL.absoluteString.dropFirst(prefix.count)))
    }

    func isNewer(than installed: Self) -> Bool { installed.numbers.lexicographicallyPrecedes(numbers) }
    var filename: String { "Riai-\(version).dmg" }
    var asset: URL { Self.releases.appending(path: "download/v\(version)/\(filename)") }

    func verify(_ file: URL, signature: Data, publicKey: Data) throws {
        let key = try Curve25519.Signing.PublicKey(rawRepresentation: publicKey)
        let values = try file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true, let size = values.fileSize,
              size > 0, size <= Self.maximumSize else { throw URLError(.cannotDecodeContentData) }
        let digest = SHA256.hash(data: try Data(contentsOf: file, options: .mappedIfSafe))
        // Bind the version as well as the contents so renaming an old DMG cannot authorize a downgrade.
        guard key.isValidSignature(signature, for: Data(filename.utf8) + Data(digest)) else {
            throw URLError(.cannotDecodeContentData)
        }
    }
}

struct VerifiedUpdate: Equatable, Sendable {
    let release: RiaiRelease
    let file: URL
    let signature: Data
}

// Async URLSession downloads own the completion delegate. Observe the created
// task's Progress so the UI advances even when didWriteData is not dispatched.
private final class TransferProgress: NSObject, URLSessionTaskDelegate, Sendable {
    let report: @Sendable (Int) -> Void
    private let observation = Mutex<NSKeyValueObservation?>(nil)
    private let lastPercent = Mutex(-1)
    init(report: @escaping @Sendable (Int) -> Void) { self.report = report }

    func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
        observation.withLock {
            $0 = task.progress.observe(\.fractionCompleted, options: .new) { [weak self, weak task] value, _ in
                guard let self else { return }
                let total = task?.countOfBytesExpectedToReceive ?? 0, written = task?.countOfBytesReceived ?? 0
                guard written <= RiaiRelease.maximumSize, total <= RiaiRelease.maximumSize else {
                    task?.cancel()
                    return
                }
                guard total > 0, !value.isIndeterminate else { return }
                let percent = Int(min(100, max(0, value.fractionCompleted * 100)))
                let changed = lastPercent.withLock { last in
                    guard percent > last else { return false }
                    last = percent
                    return true
                }
                if changed { report(percent) }
            }
        }
    }
}

struct UpdateDownload: Sendable {
    // Keep update traffic separate from every WKWebsiteDataStore. The latest redirect
    // also works when GitHub's unauthenticated API quota has been exhausted.
    static let ephemeralSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 300
        return URLSession(configuration: config)
    }()

    let session: URLSession
    let directory: URL
    private let key: Data?

    init(session: URLSession = ephemeralSession,
         directory: URL = URL.cachesDirectory
            .appending(path: Bundle.main.bundleIdentifier ?? "local.matsuri.Riai", directoryHint: .isDirectory)
            .appending(path: "Updates", directoryHint: .isDirectory),
         publicKey: Data? = nil) {
        self.session = session
        self.directory = directory
        self.key = publicKey
    }

    static var publicKey: Data {
        get throws {
            guard let raw = Bundle.main.object(forInfoDictionaryKey: "RiaiUpdatePublicKey") as? String,
                  let key = Data(base64Encoded: raw), key.count == 32 else { throw URLError(.cannotParseResponse) }
            return key
        }
    }

    func latest() async throws -> RiaiRelease {
        var request = URLRequest(url: RiaiRelease.releases.appending(path: "latest"))
        request.httpMethod = "HEAD"
        let (_, response) = try await session.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200, let url = response.url,
              let release = RiaiRelease(tagURL: url) else { throw URLError(.badServerResponse) }
        return release
    }

    private static func validate(_ response: URLResponse) throws {
        guard (response as? HTTPURLResponse)?.statusCode == 200, let url = response.url, url.scheme == "https",
              let host = url.host(), ["github.com", "release-assets.githubusercontent.com", "objects.githubusercontent.com"].contains(host)
        else { throw URLError(.badServerResponse) }
    }

    func fetch(_ release: RiaiRelease, progress: @escaping @Sendable (Int) -> Void,
                      verifying: @Sendable () async -> Void) async throws -> VerifiedUpdate {
        let key = try key ?? Self.publicKey
        let (bytes, response) = try await session.bytes(from: release.asset.appendingPathExtension("sig"))
        try Self.validate(response)
        var signature = Data()
        for try await byte in bytes {
            guard signature.count < 64 else { throw URLError(.cannotParseResponse) }
            signature.append(byte)
        }
        guard signature.count == 64 else { throw URLError(.cannotParseResponse) }

        let destination = directory.appending(path: release.filename)
        let update = VerifiedUpdate(release: release, file: destination, signature: signature)
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        if fm.fileExists(atPath: destination.path),
           (try? release.verify(destination, signature: signature, publicKey: key)) != nil {
            return update
        }
        let (file, result) = try await session.download(from: release.asset, delegate: TransferProgress(report: progress))
        defer { try? fm.removeItem(at: file) }
        try Self.validate(result)
        try Task.checkCancellation()
        await verifying()
        try release.verify(file, signature: signature, publicKey: key)
        try Task.checkCancellation()
        if fm.fileExists(atPath: destination.path) { try fm.removeItem(at: destination) }
        try fm.moveItem(at: file, to: destination)
        return update
    }
}
