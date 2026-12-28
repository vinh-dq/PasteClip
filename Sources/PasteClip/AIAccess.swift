import AppKit
import PasteClipCore
import SwiftUI

/// Who can answer, and what is kept ready for asking: shared by the card panel, where a question is
/// picked, and the answer windows.
final class AIAccess: ObservableObject {
    enum Setup: Equatable { case ready, turnedOff, downloading, needsKey }

    let settings: AppSettings
    let keys: APIKeys
    let store: ClipStore
    @Published private(set) var onDevice = OnDeviceAI.State.unsupported
    /// Pictures made ready to send while the user is choosing.
    private var pictures: [UUID: Task<Data?, Never>] = [:]

    init(store: ClipStore, settings: AppSettings, keys: APIKeys) {
        self.store = store
        self.settings = settings
        self.keys = keys
    }

    func refresh() {
        let state = OnDeviceAI.state
        if state != onDevice { onDevice = state }
    }

    /// The service whose key AI would use.
    var keyService: TranslationService? {
        if let chosen = settings.aiService, keys.hasKey(chosen) { return chosen }
        return TranslationService.allCases.first { $0.isAI && keys.hasKey($0) }
    }

    var setup: Setup {
        let mac = onDevice == .ready, key = keyService != nil
        switch settings.aiProvider {
        case .automatic where mac || key, .onDevice where mac, .key where key: return .ready
        case .key: return .needsKey
        case .automatic, .onDevice:
            switch onDevice {
            case .turnedOff: return .turnedOff
            case .downloading: return .downloading
            default: return .needsKey
            }
        }
    }

    var canAsk: Bool { settings.aiEnabled && setup == .ready }

    /// Whether the user's key answers now, rather than this Mac.
    var usesKey: Bool { settings.aiProvider.usesKey(hasKey: keyService != nil, macIsReady: onDevice == .ready) }

    /// "On this Mac", or the service clips would go to.
    var provider: String { usesKey ? keyService?.title ?? "" : "On this Mac" }

    /// Whether the user has to be asked first. Choosing "My key" in Settings already says where clips go.
    var needsConsent: Bool {
        guard usesKey, settings.aiProvider != .key, let service = keyService, !service.isLocal else { return false }
        return !settings.aiAllowed.contains(service.rawValue)
    }

    func allow() {
        if let service = keyService, !settings.aiAllowed.contains(service.rawValue) { settings.aiAllowed.append(service.rawValue) }
    }

    /// Nothing is to leave this Mac, said when asked about the key.
    func keepOnMac() { choose(.onDevice) }

    /// Who steps in when `service` can't answer (Settings → AI).
    func backup(for service: TranslationService) -> TranslationService? {
        settings.backup(for: service, among: TranslationService.allCases.filter(keys.hasKey))
    }

    /// The user wants the one they chose tried again, though it couldn't answer a moment ago.
    func wake() { keyService.map(StandIns.shared.wake) }

    private func client(_ service: TranslationService) -> AIClient? {
        let key = keys.key(for: service)
        guard !key.isEmpty || !service.needsKey else { return nil }
        return AIClient(service: service, key: key, model: model(of: service, at: settings.aiSpeed), thorough: settings.aiSpeed == .thorough && service.defaultModel != nil)
    }

    /// The engine for a new conversation, or why there's none. `tookOver` is told, before each answer, who
    /// steps in for the service chosen; nil when it's that one's turn.
    func engine(tookOver: @escaping @MainActor (TranslationService?) -> Void = { _ in }) -> Result<AIConversation.Engine, TranslationFailure> {
        guard usesKey else { return .success(.onDevice) }
        guard let service = keyService else { return .failure(.server("Set up AI in Settings → AI.")) }
        guard let client = client(service) else { return .failure(.server("The key for \(service.title) couldn't be read. Add it again in Settings → AI.")) }
        let backup = backup(for: service)
        return .success(.web(client.backed(by: backup.flatMap(self.client)) { tookOver($0 ? backup : nil) }))
    }

    /// What an engine made now would go by. A conversation made under anything else is told anew, so that a backup
    /// turned off, or a key or address changed, counts from the next question on.
    var terms: String {
        guard usesKey, let service = keyService else { return "mac" }
        func said(_ service: TranslationService) -> String {
            "\(service.rawValue) \(model(of: service, at: settings.aiSpeed)) \(keys.key(for: service).hashValue) \(service.other.map { "\($0.address) \($0.seesPictures)" } ?? "")"
        }
        return "\(said(service)) \(settings.aiSpeed == .thorough) | \(backup(for: service).map(said) ?? "none")"
    }

    /// The model named with the key, when it isn't the service's small one.
    private func named(_ service: TranslationService) -> String? {
        settings.translationModels[service.rawValue].flatMap { $0.isEmpty || $0 == service.defaultModel ? nil : $0 }
    }

    /// Which model answers; nil for the one named in Settings.
    func model(of service: TranslationService, at speed: AISpeed?) -> String {
        // One of the user's own has the one model they named.
        guard service.defaultModel != nil else { return named(service) ?? "" }
        return switch speed {
        case .fast: service.defaultModel ?? ""
        case .thorough: named(service) ?? service.thoroughModel ?? ""
        case nil: named(service) ?? service.defaultModel ?? ""
        }
    }

    /// What is picked, or what the model named in Settings comes down to.
    var speed: AISpeed { keyService?.defaultModel == nil ? .fast : settings.aiSpeed ?? (keyService.flatMap(named) == nil ? .fast : .thorough) }

    /// Who answers, as the menu's label says it.
    func label(_ source: String) -> String { keyService?.title == source && speed == .thorough ? "\(source) · Thorough" : source }

    /// Whether AI has anything to go on: a file is only a name. Of a link, the page is read once it's asked about.
    static func canAsk(about items: [ClipItem]) -> Bool { items.contains { $0.kind == .text || $0.isImage || $0.page != nil } }

    // MARK: - Getting ready

    /// Gets ready for a question while the user is still choosing one: the picture made small, the
    /// connection open (nothing of the clip goes with it, and only to a service already agreed to)
    /// or Apple's model loaded.
    func prepare(for items: [ClipItem]) {
        pictures = pictures.filter { id, _ in items.contains { $0.id == id } }
        guard canAsk else { return }
        items.filter(\.isImage).prefix(3).forEach { _ = picture(of: $0) }
        if !usesKey { return OnDeviceAI.prewarm() }
        guard let service = keyService, !needsConsent else { return }
        Task { await AIClient.warmUp(service) }
    }

    func picture(of item: ClipItem) -> Task<Data?, Never> {
        if let known = pictures[item.id] { return known }
        let url = store.pictureURL(for: item)
        let task = Task.detached(priority: .userInitiated) { url.flatMap(AIPicture.jpeg(at:)) }
        pictures[item.id] = task
        return task
    }

    // MARK: - Choosing who answers

    struct Choice: Identifiable {
        let id: String
        let title: String
        /// Whose logo goes with it.
        var service: TranslationService?
        let on: Bool
        /// Nil for one that can't answer now.
        let choose: (() -> Void)?
    }

    /// Everyone who could answer: this Mac, and the services with a key.
    var choices: [Choice] {
        let mac: String = switch onDevice {
        case .ready: "On this Mac"
        case .downloading: "On this Mac (not ready yet)"
        case .turnedOff: "On this Mac (Apple Intelligence is off)"
        case .unsupported: "On this Mac (not available)"
        }
        let provider = settings.aiProvider
        return [Choice(id: "automatic", title: "Automatic", on: provider == .automatic) { [weak self] in self?.choose(.automatic) },
                Choice(id: "mac", title: mac, service: .apple, on: provider == .onDevice, choose: onDevice == .ready ? { [weak self] in self?.choose(.onDevice) } : nil)]
            + TranslationService.allCases.filter { $0.isAI && keys.hasKey($0) }.map { service in
                Choice(id: service.rawValue, title: service.title, service: service, on: provider == .key && keyService == service) { [weak self] in
                    self?.choose(.key, service)
                }
            }
    }

    private func choose(_ provider: AIProvider, _ service: TranslationService? = nil) {
        if let service { settings.aiService = service }
        settings.aiProvider = provider
        wake()
        objectWillChange.send()
    }
}

/// Who answered: "Gemini", or "Gemini for GLM" when it stood in, with a dot to notice it by.
struct ServiceName: View {
    let name: String
    let insteadOf: String?
    /// A green dot while the one chosen answers, not only an amber one when another stands in.
    var tellsWell = false

    private var dot: Color? { insteadOf != nil ? BusyDot.color : tellsWell ? Color(nsColor: .hex(0x34B35A)) : nil }

    var body: some View {
        HStack(spacing: 5) {
            if let logo = ServiceLogo(named: name) {
                // The dot sits on its corner, cut out of it, as on a picture of someone who is there.
                Image(nsImage: logo.image(size: 14)).foregroundStyle(.primary)
                    .mask { if dot == nil { Rectangle() } else { Rectangle().overlay(alignment: .bottomTrailing) { Circle().frame(width: 9, height: 9).offset(x: 3, y: 3).blendMode(.destinationOut) }.compositingGroup() } }
                    .overlay(alignment: .bottomTrailing) { if let dot { Circle().fill(dot).frame(width: 6, height: 6).offset(x: 1.5, y: 1.5) } }
            } else if let dot { Circle().fill(dot).frame(width: 7, height: 7) }
            Text(name).foregroundStyle(insteadOf == nil ? Color.quiet : .primary) + Text(insteadOf.map { " for \($0)" } ?? "")
        }
        .lineLimit(1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(insteadOf.map { "\(name), as \($0) isn't answering" } ?? name)
    }
}

/// A service in a menu: its logo and its name. Without a service, the sign of AI choosing by itself.
struct ServiceLabel: View {
    let service: TranslationService?
    var title: String?

    var body: some View {
        Label {
            Text(title ?? service?.title ?? "")
        } icon: {
            if let service, let logo = ServiceLogo(service) { Image(nsImage: logo.image(size: 15)) } else { Image(systemName: service == nil ? "sparkles" : "server.rack") }
        }
        .labelStyle(.titleAndIcon)
    }
}

extension ServiceLogo {
    /// By the name it's shown under: "Gemini · Thorough".
    init?(named name: String) {
        let name = name.components(separatedBy: " · ")[0]
        if ["On this Mac", "Apple Intelligence"].contains(name) { self = .apple; return }
        let found = TranslationService.allCases.filter { $0.title == name || $0.shortTitle == name }
        // The user's own may be called OpenAI and be someone else.
        guard let service = found.first(where: { $0.other != nil }) ?? found.first else { return nil }
        self.init(service)
    }
}

struct BusyDot: View {
    static let color = Color(nsColor: .hex(0xE5A21A))
    var body: some View { Circle().fill(Self.color).frame(width: 7, height: 7) }
}

/// The name of who answers, and a menu to have someone else do it.
struct AIChooser: View {
    @ObservedObject var access: AIAccess
    @ObservedObject var settings: AppSettings
    let title: String
    /// The service chosen, which this one stands in for.
    var insteadOf: String?
    /// In a field: without a fill of its own.
    var quiet = false
    var changed: () -> Void = {}
    /// In a chat: whether it goes by About you, and what changes that or opens it.
    var about: (on: Bool, set: (Bool) -> Void, open: () -> Void)?
    let openSettings: () -> Void

    var body: some View {
        Menu {
            Section("Answered by") {
                ForEach(access.choices) { choice in
                    Toggle(isOn: Binding(get: { choice.on }, set: { _ in
                        // Already the one: nothing to ask anew, unless someone else answered this, such as this Mac
                        // for a picture's words, or for a service that was slow.
                        guard !choice.on || title != access.provider else { return }
                        if choice.on { access.wake() } else { choice.choose?() }
                        changed()
                    })) { ServiceLabel(service: choice.service, title: choice.title) }
                    .disabled(choice.choose == nil)
                }
            }
            if access.usesKey, let service = access.keyService, service.defaultModel != nil {
                Section("Speed") {
                    ForEach(AISpeed.allCases) { speed in
                        Toggle(isOn: Binding(get: { access.speed == speed }, set: { _ in
                            guard access.speed != speed else { return }
                            settings.aiSpeed = speed
                            changed()
                        })) {
                            Text(speed.title)
                            Text(access.model(of: service, at: speed))
                        }
                    }
                }
            }
            if let about, access.usesKey {
                Section("About you") {
                    if settings.usesAboutYou, !settings.aboutYou.isEmpty {
                        Toggle("Use in This Chat", isOn: Binding(get: { about.on }, set: about.set))
                        Button("Change…", action: about.open)
                    } else {
                        Button(settings.aboutYou.isEmpty ? "Tell AI About You…" : "Off in Settings…", action: about.open)
                    }
                }
            }
            Divider()
            Button("Models and Keys…", action: openSettings)
        } label: {
            HStack(spacing: 4) {
                ServiceName(name: access.label(title), insteadOf: insteadOf).font(.system(size: 12, weight: .medium))
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold))
            }
            .foregroundStyle(.quiet)
            .padding(.horizontal, quiet ? 6 : 11).frame(height: 28)
            .background { if !quiet { RaisedFill(shape: Capsule()) } }
            .contentShape(Capsule())
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().focusable(false)
        .help(insteadOf.map { "\($0) is busy, out of requests, or can't be reached, so \(title) answered" } ?? "Choose who answers, and how fast")
    }
}
