import SwiftUI

@MainActor @Observable
final class SoftwareUpdate {
    enum Phase: Equatable {
        case checking, current, downloading(String, Int?), verifying, ready(VerifiedUpdate), installing, failed
    }
    private(set) var phase: Phase = .checking
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var manual = false
    @ObservationIgnored private var generation = 0
    let version: String
    private let source: UpdateDownload

    init(version: String = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "",
         source: UpdateDownload = UpdateDownload()) {
        self.version = version
        self.source = source
    }

    func check(automatic: Bool = false, present: @escaping @MainActor () -> Void) {
        if !automatic {
            manual = true
            present()
        }
        if task != nil { return }
        if case .ready = phase { return }
        manual = !automatic
        phase = .checking
        generation += 1
        let id = generation
        task = Task { [self] in
            defer { if generation == id { task = nil } }
            do {
                guard let current = RiaiRelease(version) else { throw URLError(.unknown) }
                let release = try await source.latest()
                try Task.checkCancellation()
                guard release.isNewer(than: current) else {
                    phase = .current
                    return
                }
                phase = .downloading(release.version, nil)
                if !manual { present() }
                let candidate = try await source.fetch(release) { [weak self] percent in
                    Task { @MainActor in
                        guard let self, self.generation == id, case .downloading(_, let last) = self.phase,
                              percent > (last ?? -1) else { return }
                        self.phase = .downloading(release.version, percent)
                    }
                } verifying: {
                    await MainActor.run { if self.generation == id { self.phase = .verifying } }
                }
                try Task.checkCancellation()
                phase = .ready(candidate)
                present()
            } catch {
                if generation == id { phase = .failed }
            }
        }
    }

    func cancel() {
        guard phase != .installing else { return }
        generation += 1
        task?.cancel()
        task = nil
        phase = .checking
    }

    func install(_ update: VerifiedUpdate, manually: Bool) {
        guard phase == .ready(update), task == nil else { return }
        phase = .installing
        task = Task {
            defer { task = nil }
            do {
                if manually {
                    try await Task.detached {
                        try update.release.verify(update.file, signature: update.signature, publicKey: UpdateDownload.publicKey)
                    }.value
                    guard NSWorkspace.shared.open(update.file) else { throw CocoaError(.fileReadUnknown) }
                    phase = .ready(update)
                } else {
                    try await UpdateInstaller.install(update)
                }
            } catch {
                phase = .failed
            }
        }
    }
}

struct UpdateWindow: View {
    let updater: SoftwareUpdate
    let model: WorkspaceModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var language: AppLanguage { model.language }
    private var phase: SoftwareUpdate.Phase { updater.phase }

    private var title: String {
        switch phase {
        case .checking: language.text(.checkingUpdates)
        case .current: language.text(.currentVersion, inserting: updater.version)
        case .downloading(let version, _): language.text(.downloadingUpdate, inserting: version)
        case .verifying: language.text(.verifyingUpdate)
        case .ready(let update): language.text(.updateReady, inserting: update.release.version)
        case .installing: language.text(.updatingApp)
        case .failed: language.text(.updateFailed)
        }
    }

    var body: some View {
        VStack(spacing: 18) {
            HStack(spacing: 16) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable().scaledToFit().frame(width: 76, height: 76)
                VStack(alignment: .leading, spacing: 5) {
                    Text(language.text(.softwareUpdate)).font(.subheadline).foregroundStyle(.secondary)
                    Text(title).font(.title3.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            switch phase {
            case .checking, .downloading(_, nil), .verifying, .installing:
                ProgressView().progressViewStyle(.linear).accessibilityLabel(title)
            case .downloading(_, let percent?):
                HStack {
                    ProgressView(value: Double(percent), total: 100).accessibilityLabel(title)
                    Text(Double(percent) / 100, format: .percent).font(.callout.monospacedDigit())
                        .frame(width: 46, alignment: .trailing)
                }
            case .ready, .current, .failed:
                Divider()
            }
            HStack(spacing: 10) {
                Spacer()
                switch phase {
                case .ready(let update):
                    Button(language.text(.later)) { dismiss() }.keyboardShortcut(.cancelAction)
                    let manual = !UpdateInstaller.canReplaceCurrentApp
                    Button(language.text(manual ? .openInstaller : .installRestart)) {
                        updater.install(update, manually: manual)
                    }
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.clearing || model.downloading)
                case .failed:
                    Button(language.text(.close)) { dismiss() }.keyboardShortcut(.cancelAction)
                    Button(language.text(.tryAgain)) { updater.check(present: {}) }.keyboardShortcut(.defaultAction)
                case .current:
                    Button(language.text(.ok)) { dismiss() }.keyboardShortcut(.defaultAction)
                case .installing:
                    EmptyView()
                default:
                    Button(language.text(.cancel)) { updater.cancel(); dismiss() }.keyboardShortcut(.cancelAction)
                }
            }
            .controlSize(.large)
        }
        .padding(.horizontal, 26)
        .padding(.vertical, 22)
        .frame(width: 438, alignment: .top)
        .background(.regularMaterial)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: title)
    }
}
