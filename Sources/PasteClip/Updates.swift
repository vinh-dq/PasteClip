import AppKit
import PasteClipCore
import SwiftUI
import UniformTypeIdentifiers

/// Looking for a new version and installing it, only when the user asks: PasteClip sends nothing by itself.
final class UpdateModel: ObservableObject {
    enum State: Equatable {
        case idle, checking, latest
        case available(AppRelease)
        case working(String)
        case failed(String)
        /// The way on is a file from GitHub: the releases are private, or the file chosen wasn't good.
        case refused(String)
        /// In place already; it takes over once PasteClip opens again.
        case installed(String)
    }

    static let shared = UpdateModel()
    @Published var state = State.idle

    static var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0" }

    var isBusy: Bool {
        switch state {
        case .checking, .working, .installed: true
        default: false
        }
    }

    func check() {
        guard !isBusy else { return }
        state = .checking
        Task { @MainActor in
            do {
                let release = try await AppRelease.fetchLatest()
                state = AppRelease.isNewer(release.version, than: Self.version) ? .available(release) : .latest
            } catch { fail(error) }
        }
    }

    func update(to release: AppRelease) {
        state = .working("Downloading \(release.version)…")
        Task { @MainActor in
            do {
                let zip = try await release.fetch()
                await install(zip)
                try? FileManager.default.removeItem(at: zip.deletingLastPathComponent())
            } catch { fail(error) }
        }
    }

    func chooseFile() {
        guard !isBusy else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.zip, .diskImage]
        panel.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        panel.message = "Choose the PasteClip .dmg or .zip you downloaded"
        panel.prompt = "Update"
        guard panel.runModal() == .OK, let file = panel.url else { return }
        Task { @MainActor in await install(file) }
    }

    @MainActor private func install(_ file: URL) async {
        state = .working("Installing…")
        let installer = AppInstaller(app: Bundle.main.bundleURL, version: Self.version)
        do {
            let version = try await Task.detached(priority: .userInitiated) { try installer.install(file) }.value
            state = .installed(version)
            // Long enough to read why it closes.
            try? await Task.sleep(for: .seconds(1.2))
            Permission.reopen()
        } catch { state = .refused((error as? AppUpdateError ?? .notAllowed).localizedDescription) }
    }

    func openPage(_ page: URL = AppRelease.latest) { NSWorkspace.shared.open(page) }

    private func fail(_ error: Error) {
        let error = error as? AppUpdateError ?? .offline
        // Asking again wouldn't change that.
        state = error == .membersOnly ? .refused(error.localizedDescription) : .failed(error.localizedDescription)
    }
}

/// Settings → General → Updates.
struct UpdatesGroup: View {
    @ObservedObject var model = UpdateModel.shared

    private var detail: String {
        switch model.state {
        case .idle: "PasteClip looks only when you ask."
        case .checking: "Checking…"
        case .latest: "This is the latest version."
        case .available(let release): "Version \(release.version) is available."
        case .working(let what): what
        case .failed(let why), .refused(let why): why
        case .installed(let version): "Version \(version) is installed. PasteClip opens again…"
        }
    }

    var body: some View {
        SettingsGroup("Updates") {
            SettingRow("PasteClip \(UpdateModel.version)", detail) {
                switch model.state {
                case .checking, .working, .installed: ProgressView().controlSize(.small)
                case .available(let release):
                    HStack(spacing: 7) {
                        Button("What's New") { model.openPage(release.page) }
                        CapsuleButton(title: "Update", prominent: true) { model.update(to: release) }
                    }
                case .failed:
                    HStack(spacing: 7) {
                        Button("Open GitHub") { model.openPage() }
                        Button("Try Again") { model.check() }
                    }
                case .refused: Button("Open GitHub") { model.openPage() }
                case .idle, .latest: Button("Check for Updates") { model.check() }
                }
            }
            SettingRow("Update from a file", "The .dmg or .zip from GitHub. Your clips and settings stay.") {
                Button("Choose File…") { model.chooseFile() }.disabled(model.isBusy)
            }
        }
    }
}
