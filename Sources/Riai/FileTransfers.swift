import AppKit
import WebKit

@MainActor @Observable
final class FileTransfers: NSObject, WKDownloadDelegate {
    enum Message {
        case saved(String)
        case saveFailed(String)
        case downloadFailed(String)

        func text(in language: AppLanguage) -> String {
            switch self {
            case .saved(let filename): return language.text(.savedFile, inserting: filename)
            case .saveFailed(let detail): return language.text(.saveFailed, inserting: detail)
            case .downloadFailed(let detail): return language.text(.downloadFailed, inserting: detail)
            }
        }
    }

    var message: Message?
    private(set) var active = 0
    private(set) var lastSaved: URL?
    @ObservationIgnored private var pending: [ObjectIdentifier: (staged: URL, output: URL)] = [:]

    @ObservationIgnored var chooseOutput: @MainActor (NSWindow, String) async -> URL? = { window, filename in
        let panel = NSSavePanel()
        panel.nameFieldStringValue = filename
        panel.canCreateDirectories = true
        return await panel.beginSheetModal(for: window) == .OK ? panel.url : nil
    }

    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse,
                  suggestedFilename: String) async -> URL? {
        guard let window = download.webView?.window,
              let output = await chooseOutput(window, (suggestedFilename as NSString).lastPathComponent)
        else { return nil }
        // A save panel grants access to the chosen file, not arbitrary siblings.
        // WebKit needs a writable directory and a destination that doesn't exist.
        let staged = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).download")
        pending[ObjectIdentifier(download)] = (staged, output)
        active += 1
        message = nil
        return staged
    }

    func downloadDidFinish(_ download: WKDownload) {
        guard let pair = pending.removeValue(forKey: ObjectIdentifier(download)) else { return }
        Task {
            defer { active -= 1 }
            do {
                try await Task.detached(priority: .utility) {
                    try Self.save(pair.staged, to: pair.output)
                }.value
                lastSaved = pair.output
                message = .saved(pair.output.lastPathComponent)
            } catch {
                lastSaved = nil
                message = .saveFailed(error.localizedDescription)
            }
        }
    }

    private nonisolated static func save(_ staged: URL, to output: URL) throws {
        let manager = FileManager.default
        defer { try? manager.removeItem(at: staged) }
        // replaceItemAt requires both files on the same volume. Finish any
        // cross-volume copy before touching the user's existing file.
        let parent = output.deletingLastPathComponent()
        let sourceVolume = try staged.resourceValues(forKeys: [.volumeURLKey]).volume
        let targetVolume = try parent.resourceValues(forKeys: [.volumeURLKey]).volume
        var source = staged
        var scratch: URL?
        defer { if let scratch { try? manager.removeItem(at: scratch) } }
        if sourceVolume == nil || sourceVolume != targetVolume {
            let folder = try manager.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                         appropriateFor: output, create: true)
            scratch = folder
            source = folder.appendingPathComponent(staged.lastPathComponent)
            try manager.copyItem(at: staged, to: source)
        }
        if manager.fileExists(atPath: output.path) {
            _ = try manager.replaceItemAt(output, withItemAt: source)
        } else {
            try manager.moveItem(at: source, to: output)
        }
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        guard let pair = pending.removeValue(forKey: ObjectIdentifier(download)) else { return }
        active -= 1
        try? FileManager.default.removeItem(at: pair.staged)
        lastSaved = nil
        message = .downloadFailed(error.localizedDescription)
    }
}
