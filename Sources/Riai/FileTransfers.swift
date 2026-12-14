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

    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse,
                  suggestedFilename: String) async -> URL? {
        guard let window = download.webView?.window else { return nil }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = (suggestedFilename as NSString).lastPathComponent
        panel.canCreateDirectories = true
        guard await panel.beginSheetModal(for: window) == .OK, let output = panel.url else { return nil }
        // WebKit requires a nonexistent destination. Only replace an approved file after completion.
        let staged = output.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).download")
        pending[ObjectIdentifier(download)] = (staged, output)
        active = pending.count
        message = nil
        return staged
    }

    func downloadDidFinish(_ download: WKDownload) {
        guard let pair = pending.removeValue(forKey: ObjectIdentifier(download)) else { return }
        active = pending.count
        let manager = FileManager.default
        do {
            if manager.fileExists(atPath: pair.output.path) {
                _ = try manager.replaceItemAt(pair.output, withItemAt: pair.staged)
            } else {
                try manager.moveItem(at: pair.staged, to: pair.output)
            }
            lastSaved = pair.output
            message = .saved(pair.output.lastPathComponent)
        } catch {
            try? manager.removeItem(at: pair.staged)
            lastSaved = nil
            message = .saveFailed(error.localizedDescription)
        }
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        guard let pair = pending.removeValue(forKey: ObjectIdentifier(download)) else { return }
        active = pending.count
        try? FileManager.default.removeItem(at: pair.staged)
        lastSaved = nil
        message = .downloadFailed(error.localizedDescription)
    }
}
