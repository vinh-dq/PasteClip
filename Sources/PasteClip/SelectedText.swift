import AppKit
import PasteClipCore
import PasteClipSystem

/// The text selected in the front app, as the app tells it, or else by copying it: the clipboard is put back afterwards
/// and nothing is added to the history.
enum SelectedText {
    /// A read is going on, for either feature that uses it. The clipboard is borrowed meanwhile.
    private(set) static var isReading = false

    /// Calls back with the text, or nil if nothing is selected, PasteClip itself is in front or
    /// it may not send keys. Check `isReading` first: a second read can't start and wouldn't call back.
    /// An app may be slow to copy: after nil, `late` gets the text if it still comes. Without that it
    /// was taken for no selection, and the text ended up on the clipboard and in the history.
    static func read(suspending store: ClipStore, late: ((String) -> Void)? = nil, _ completion: @escaping (String?) -> Void) {
        guard !isReading else { return }
        guard Paster.isTrusted, !NSApp.isActive else { return completion(nil) }
        if let text = said(Paster.selectedText()) { return completion(text) }
        let pasteboard = NSPasteboard.general
        let saved = contents(of: pasteboard)
        let before = pasteboard.changeCount
        isReading = true
        store.captureSuspended = true
        Paster.copyInFrontApp {
            func finish(_ copied: Bool) -> String? {
                let text = copied ? pasteboard.string(forType: .string) : nil
                if copied { restore(saved, to: pasteboard) }
                store.captureSuspended = false
                isReading = false
                return said(text)
            }
            waitForCopy(since: before, until: Date().addingTimeInterval(0.3)) { copied in
                guard !copied, let late else { return completion(finish(copied)) }
                completion(nil)
                waitForCopy(since: before, until: Date().addingTimeInterval(1.2)) { copied in
                    if let text = finish(copied) { late(text) }
                }
            }
        }
    }

    private static func said(_ text: String?) -> String? {
        text.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
    }

    private static func waitForCopy(since changeCount: Int, until deadline: Date, _ completion: @escaping (Bool) -> Void) {
        if NSPasteboard.general.changeCount != changeCount { return completion(true) }
        if Date() > deadline { return completion(false) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) {
            waitForCopy(since: changeCount, until: deadline, completion)
        }
    }

    private static func contents(of pasteboard: NSPasteboard) -> [[(NSPasteboard.PasteboardType, Data)]] {
        (pasteboard.pasteboardItems ?? []).map { item in item.types.compactMap { type in item.data(forType: type).map { (type, $0) } } }
    }

    private static func restore(_ contents: [[(NSPasteboard.PasteboardType, Data)]], to pasteboard: NSPasteboard) {
        pasteboard.clearContents()
        let items = contents.map { entry in
            let item = NSPasteboardItem()
            for (type, data) in entry { item.setData(data, forType: type) }
            return item
        }
        if !items.isEmpty { pasteboard.writeObjects(items) }
    }
}
