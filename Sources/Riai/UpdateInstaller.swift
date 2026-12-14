import AppKit
import Darwin

struct UpdateInstaller {
    let installed: URL
    let staging: URL
    private var candidate: URL { staging.appending(path: "Riai.app") }

    static var canReplaceCurrentApp: Bool {
        let app = Bundle.main.bundleURL
        let directory = app.deletingLastPathComponent()
        return app.lastPathComponent == "Riai.app" && FileManager.default.isWritableFile(atPath: directory.path)
            && FileManager.default.isWritableFile(atPath: app.path)
            && !app.path.hasPrefix("/Volumes/") && !app.path.contains("/AppTranslocation/")
    }

    // Keep the staging directory beside the app for an atomic, reversible swap.
    // Only inspect or mount a disk image after checking it against the pinned key.
    static func prepare(_ update: VerifiedUpdate, installed: URL, publicKey: Data) throws -> Self {
        try update.release.verify(update.file, signature: update.signature, publicKey: publicKey)
        let fm = FileManager.default
        let staging = installed.deletingLastPathComponent().appending(path: ".riai-update-\(UUID())")
        try fm.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let installer = Self(installed: installed, staging: staging)
        let mount = staging.appending(path: "image")
        var mounted = false
        var complete = false
        defer {
            if mounted { try? run("/usr/bin/hdiutil", ["detach", mount.path]) }
            if !complete { installer.discard() }
        }
        try run("/usr/bin/hdiutil", ["attach", "-readonly", "-nobrowse", "-noautoopen", "-mountpoint", mount.path, update.file.path])
        mounted = true
        let app = mount.appending(path: "Riai.app")
        try run("/usr/bin/ditto", [app.path, installer.candidate.path])
        try run("/usr/bin/hdiutil", ["detach", mount.path])
        mounted = false
        let info = try Data(contentsOf: installer.candidate.appending(path: "Contents/Info.plist"))
        // The installed app keeps its original identity across product renames.
        guard let identifier = Bundle(url: installed)?.bundleIdentifier, !identifier.isEmpty,
              let values = try PropertyListSerialization.propertyList(from: info, format: nil) as? [String: Any],
              values["CFBundleIdentifier"] as? String == identifier,
              values["CFBundleShortVersionString"] as? String == update.release.version,
              values["CFBundleExecutable"] as? String == "Riai",
              let minimum = values["LSMinimumSystemVersion"] as? String,
              let required = RiaiRelease(minimum) else { throw CocoaError(.fileReadCorruptFile) }
        let os = ProcessInfo.processInfo.operatingSystemVersion
        guard let current = RiaiRelease("\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)"),
              !required.isNewer(than: current) else { throw CocoaError(.executableLoad) }
        try run("/usr/bin/codesign", ["--verify", "--deep", "--strict", installer.candidate.path])
        complete = true
        return installer
    }

    func exchange() throws {
        // Preserve the file identity of the .app directory bookmarked by the Dock.
        let current = installed.appending(path: "Contents")
        let replacement = candidate.appending(path: "Contents")
        guard renamex_np(current.path, replacement.path, UInt32(RENAME_SWAP)) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    func discard() { try? FileManager.default.removeItem(at: staging) }

    private static func run(_ executable: String, _ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw CocoaError(.fileReadCorruptFile) }
    }

    @MainActor static func install(_ update: VerifiedUpdate) async throws {
        let target = Bundle.main.bundleURL
        let key = try UpdateDownload.publicKey
        let installer = try await Task.detached(priority: .userInitiated) {
            try prepare(update, installed: target, publicKey: key)
        }.value
        do {
            try installer.exchange()
        } catch {
            installer.discard()
            throw error
        }
        let helper = Process()
        helper.executableURL = target.appending(path: "Contents/Helpers/RiaiRelaunch")
        helper.arguments = [String(getpid()), target.path, installer.staging.path]
        do {
            try helper.run()
        } catch {
            // Keep the old app in staging if the filesystem cannot roll back.
            try installer.exchange()
            installer.discard()
            throw error
        }
        // The helper owns the rollback copy until Launch Services succeeds.
        try? FileManager.default.removeItem(at: update.file)
        NSApp.terminate(nil)
    }
}
