import AppKit
import PasteClipCore
import SwiftUI

/// What was just done with a clip, for some seconds, with Undo after deleting.
struct ShelfNews: View {
    @ObservedObject var news: ViewState<News?>
    let undo: () -> Void

    struct News: Equatable {
        let words: String
        var undoes = false
    }

    var body: some View {
        ZStack {
            if let shown = news.value {
                HStack(spacing: 10) {
                    Text(shown.words).font(.system(size: 12.5, weight: .medium)).lineLimit(1)
                    if shown.undoes { CapsuleButton(title: "Undo", key: "⌘Z", help: "Bring back what was deleted (⌘Z)", action: undo) }
                }
                .padding(.leading, 16).padding(.trailing, shown.undoes ? 6 : 16).frame(height: 38)
                .glassCapsule()
                .allowsHitTesting(shown.undoes)
                .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.18), value: news.value)
    }
}

/// The shelf's keys, shown in its top bar while the quick-paste modifier is held a moment, as
/// the cards show their numbers: there to find without cluttering the shelf the rest of the time.
struct ShelfKeysHint: View {
    @ObservedObject var keys: HeldKeys
    let translateKey: String?

    var body: some View {
        if keys.showsKeys {
            HStack(spacing: 12) {
                hint("Space", "Larger")
                hint("⌘E", "Edit")
                hint("⌘R", "Rename")
                if let translateKey { hint(translateKey, "Translate") }
                hint("⌘C", "Copy")
                hint("⌘⌫", "Delete")
                hint("Tab", "Pinboards")
                hint("⌘F", "Search")
            }
            .font(.system(size: 11.5))
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .glassCapsule()
            .allowsHitTesting(false)
            .transition(.opacity)
        }
    }

    private func hint(_ key: String, _ title: String) -> some View {
        HStack(spacing: 5) {
            KeyHint(keys: key, color: .primary)
            Text(title).foregroundStyle(.quiet)
        }
    }
}
