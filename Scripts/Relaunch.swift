// A command-line helper has no Dock tile. Launch Services should only see
// the replacement after the previous GUI process has exited.
import AppKit

let args = CommandLine.arguments
guard args.count == 4, let parent = pid_t(args[1]), parent > 1 else { exit(1) }
let app = URL(fileURLWithPath: args[2])
let staging = URL(fileURLWithPath: args[3])
guard app.lastPathComponent == "Riai.app",
      staging.lastPathComponent.hasPrefix(".riai-update-"),
      staging.deletingLastPathComponent().path == app.deletingLastPathComponent().path else { exit(1) }

while getppid() == parent { usleep(50_000) }

func openInstalledApp() async throws {
    let configuration = NSWorkspace.OpenConfiguration()
    configuration.createsNewApplicationInstance = false
    _ = try await NSWorkspace.shared.openApplication(at: app, configuration: configuration)
}

do {
    try await openInstalledApp()
} catch {
    // Retain the backup if the swap fails. Never launch a staging copy.
    let backup = staging.appending(path: "Riai.app/Contents")
    guard renamex_np(app.appending(path: "Contents").path, backup.path, UInt32(RENAME_SWAP)) == 0 else { exit(1) }
    try await openInstalledApp()
}
try? FileManager.default.removeItem(at: staging)
