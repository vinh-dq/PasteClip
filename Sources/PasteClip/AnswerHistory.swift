import Combine
import Foundation
import PasteClipCore

/// The conversations, the one used last first. Kept on this Mac beside the clips, unless the user
/// turned that off.
final class AnswerHistory: ObservableObject {
    /// Of those not pinned: far more than are looked for again, and little enough to load and search at once.
    static let limit = 300

    @Published private(set) var all: [AnswerModel] = []
    private let access: AIAccess
    private let folder: URL
    private var subscriptions = Set<AnyCancellable>()
    private let queue = DispatchQueue(label: "ai-chats", qos: .utility)

    init(access: AIAccess) {
        self.access = access
        folder = access.store.directory.appendingPathComponent("ai-chats", isDirectory: true)
        load()
        access.settings.$aiKeepsChats.dropFirst().removeDuplicates().receive(on: DispatchQueue.main).sink { [weak self] keeps in
            guard let self else { return }
            if keeps { self.all.forEach(self.save) } else { self.eraseAll() }
        }
        .store(in: &subscriptions)
        // Yesterday's are no longer today's.
        NotificationCenter.default.publisher(for: .NSCalendarDayChanged).receive(on: DispatchQueue.main).sink { [weak self] _ in
            if let self { self.all = self.all }
        }
        .store(in: &subscriptions)
        access.settings.$aiChatDays.dropFirst().receive(on: DispatchQueue.main).sink { [weak self] _ in self?.prune() }.store(in: &subscriptions)
    }

    /// Puts a conversation at the front, new or gone on with.
    func use(_ model: AnswerModel) {
        // Used again from another window: there's nothing to undo any more.
        removed.removeAll { $0 === model }
        var list = all.filter { $0 !== model }
        list.insert(model, at: 0)
        all = list
        dropBeyondLimit()
    }

    func togglePin(_ model: AnswerModel) {
        model.pin(!model.isPinned)
        // One still on screen that had been taken off the list.
        if !all.contains(where: { $0 === model }) { insert(model) }
        // Unpinned, it's among the others by when that was; the list is drawn anew either way.
        if model.isPinned { all = all } else { all = [model] + all.filter { $0 !== model } }
        dropBeyondLimit()
        save(model)
    }

    /// Those unused for longer than chats are kept.
    func prune() {
        all.filter { !$0.isPinned && !$0.working && !isShown($0) && access.settings.chatIsOld($0.used) }.forEach(remove)
    }

    private func dropBeyondLimit() {
        all.filter { !$0.isPinned }.dropFirst(Self.limit).filter { !isShown($0) }.forEach(remove)
    }

    /// On screen in a window: never taken away under the user's eyes.
    var isShown: (AnswerModel) -> Bool = { _ in false }

    /// Where its time puts it.
    private func insert(_ model: AnswerModel) {
        all.insert(model, at: all.firstIndex { $0.used < model.used } ?? all.count)
    }

    /// Taken off by the user, and for a few seconds easy to have back. Its file goes at once.
    @Published private(set) var removed: [AnswerModel] = []
    private var forgetting: DispatchWorkItem?

    func removeWithUndo(_ model: AnswerModel) {
        remove(model)
        guard !model.isNew else { return }
        removed.append(model)
        forgetSoon()
    }

    private func forgetSoon() {
        forgetting?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.removed = [] }
        forgetting = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 6, execute: work)
    }

    /// Puts back the one removed last, where it was.
    func undo() -> AnswerModel? {
        guard let model = removed.popLast() else { return nil }
        // Time for the one before it as well.
        forgetSoon()
        if !all.contains(where: { $0 === model }) { insert(model) }
        save(model)
        return model
    }

    func remove(_ model: AnswerModel) {
        model.stop()
        all.removeAll { $0 === model }
        erase(model.id)
    }

    /// All but the pinned ones, as clearing the history keeps the clips on pinboards.
    func clear() {
        removed = []
        all.filter { !$0.isPinned }.forEach(remove)
        // And those still being read from the disk.
        queue.async { [weak self] in DispatchQueue.main.async { self?.all.filter { !$0.isPinned && $0.isFromBefore }.forEach { self?.remove($0) } } }
    }

    // MARK: - On disk, a file for each

    private func url(_ id: UUID) -> URL { folder.appendingPathComponent(id.uuidString + ".plist") }

    func save(_ model: AnswerModel) {
        guard access.settings.aiKeepsChats, all.contains(where: { $0 === model }) else { return }
        // Nothing left in it to come back to.
        if model.isNew { return erase(model.id) }
        let chat = model.saved, url = url(model.id), folder = folder
        queue.async {
            let encoder = PropertyListEncoder()
            encoder.outputFormat = .binary
            guard let data = try? encoder.encode(chat) else { return }
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try? Vault.shared.write(data, to: url)
        }
    }

    private func eraseAll() {
        let folder = folder
        queue.async { try? FileManager.default.removeItem(at: folder) }
    }

    private func erase(_ id: UUID) {
        let url = url(id)
        queue.async { try? FileManager.default.removeItem(at: url) }
    }

    /// Keeps what there is of answers being written, and questions typed but not sent. Call before quitting.
    func flush() {
        for model in all {
            if model.working { model.stop() } else if !model.field.isEmpty { save(model) }
        }
        queue.sync {}
    }

    /// Those kept long enough go as soon as they're read.
    private func load() {
        guard access.settings.aiKeepsChats else { return }
        let folder = folder
        queue.async { [weak self] in
            // From before they were sealed. Here, where chats are saved too, none is put back as it was.
            Vault.shared.sealFiles(in: folder) { $0.pathExtension == "plist" }
            let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            var chats: [SavedChat] = []
            for file in files where file.pathExtension == "plist" {
                guard let chat = Vault.shared.read(file).flatMap({ try? PropertyListDecoder().decode(SavedChat.self, from: $0) }) else { continue }
                chats.append(chat)
            }
            chats.sort { $0.used > $1.used }
            DispatchQueue.main.async {
                guard let self else { return }
                let known = Set(self.all.map(\.id))
                self.all += chats.filter { !known.contains($0.id) }.map { AnswerModel($0, access: self.access, history: self) }
                self.prune()
                self.dropBeyondLimit()
            }
        }
    }
}

/// A conversation as it's kept.
struct SavedChat: Codable {
    var id: UUID
    var used: Date
    var title: String
    var source: String
    var request: AnswerRequest
    var turns: [AnswerModel.Turn]
    /// Not in chats from before they could be pinned.
    var pinned: Bool?
    /// Typed and not sent.
    var draft: String?
    /// Asked without what the user said about themselves; nil in most.
    var withoutAbout: Bool?
}
