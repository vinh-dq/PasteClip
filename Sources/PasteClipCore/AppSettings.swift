import Foundation

/// A global shortcut. `modifiers` uses Carbon's flags so it can go straight to RegisterEventHotKey.
public struct KeyCombo: Codable, Equatable {
    public static let command = 0x100, shift = 0x200, option = 0x800, control = 0x1000

    public var keyCode: Int
    public var modifiers: Int
    /// What to show for the key itself, e.g. "V" or "Space".
    public var keyName: String

    public init(keyCode: Int, modifiers: Int, keyName: String) {
        self.keyCode = keyCode
        self.modifiers = modifiers
        self.keyName = keyName
    }

    public var display: String {
        var s = ""
        if modifiers & Self.control != 0 { s += "⌃" }
        if modifiers & Self.option != 0 { s += "⌥" }
        if modifiers & Self.shift != 0 { s += "⇧" }
        if modifiers & Self.command != 0 { s += "⌘" }
        return s + keyName
    }

    // V = 9, C = 8
    public static let openShelf = KeyCombo(keyCode: 9, modifiers: control, keyName: "V")
    public static let toggleStack = KeyCombo(keyCode: 8, modifiers: control | shift, keyName: "C")
    public static let pasteNext = KeyCombo(keyCode: 9, modifiers: control | shift, keyName: "V")
    // P = 35, with ⌃⇧ as the other keys of the clipboard.
    public static let pauseSaving = KeyCombo(keyCode: 35, modifiers: control | shift, keyName: "P")
    // → = 124, ← = 123. Only active while the shelf is open.
    public static let nextPinboard = KeyCombo(keyCode: 124, modifiers: command, keyName: "→")
    public static let previousPinboard = KeyCombo(keyCode: 123, modifiers: command, keyName: "←")
    // 2 = 19. ⇧⌘3, 4 and 5 are the system's screenshot shortcuts. ⇧⌘2 translates an area of the
    // screen; copying its text is ⌥` (` = 50), beside ⌥Space, which it was until 2.1.
    public static let captureText = KeyCombo(keyCode: 50, modifiers: option, keyName: "`")
    public static let translateScreen = KeyCombo(keyCode: 19, modifiers: command | shift, keyName: "2")
    // Space = 49. Translating was ⌃Space and AI ⌥Space until 2.3.
    static let optionSpace = KeyCombo(keyCode: 49, modifiers: option, keyName: "Space")
    static let controlSpace = KeyCombo(keyCode: 49, modifiers: control, keyName: "Space")
    public static let translate = optionSpace
    // 1 = 18, next to ⇧⌘2 for text.
    public static let captureArea = KeyCombo(keyCode: 18, modifiers: command | shift, keyName: "1")
    // F = 3. Floats the latest image, or the ones selected in the shelf. It was ⌥⌘P before.
    public static let floatImage = KeyCombo(keyCode: 3, modifiers: control, keyName: "F")
    // Two keys, like ⌃V and ⌥Space, as it's used often. It was ⌃⇧A at first.
    public static let askAI = controlSpace
    static let firstAskAI = KeyCombo(keyCode: 0, modifiers: control | shift, keyName: "A")
    // T = 17
    public static let newTimer = KeyCombo(keyCode: 17, modifiers: option | command, keyName: "T")
    // Notes: N = 45, A = 0, L = 37.
    public static let newNote = KeyCombo(keyCode: 45, modifiers: option | command, keyName: "N")
    public static let allNotes = KeyCombo(keyCode: 0, modifiers: option | command, keyName: "A")
    public static let archivedNotes = KeyCombo(keyCode: 37, modifiers: option | command, keyName: "L")

    /// Whether macOS has this shortcut turned on for itself (System Settings → Keyboard → Keyboard
    /// Shortcuts), such as ⌃Space for switching input sources. macOS gets the key first then.
    public func isUsedBySystem(_ symbolicHotKeys: [String: Any]? = Self.systemHotKeys()) -> Bool {
        var cocoa = 0
        if modifiers & Self.shift != 0 { cocoa |= 0x20000 }
        if modifiers & Self.control != 0 { cocoa |= 0x40000 }
        if modifiers & Self.option != 0 { cocoa |= 0x80000 }
        if modifiers & Self.command != 0 { cocoa |= 0x100000 }
        return (symbolicHotKeys ?? [:]).values.contains { value in
            guard let entry = value as? [String: Any], (entry["enabled"] as? Bool) == true,
                  let parameters = (entry["value"] as? [String: Any])?["parameters"] as? [Int], parameters.count >= 3
            else { return false }
            // Parameters are the character, the key code and the modifiers; the function-key flag
            // (0x800000) that arrows and F-keys carry doesn't matter here.
            return parameters[1] == keyCode && parameters[2] & ~0x800000 == cocoa
        }
    }

    public static func systemHotKeys() -> [String: Any]? {
        UserDefaults(suiteName: "com.apple.symbolichotkeys")?.dictionary(forKey: "AppleSymbolicHotKeys")
    }
}

/// What happens to a screenshot of an area once it's saved and copied.
public enum ScreenshotAction: String, CaseIterable, Identifiable {
    case offer, copy, edit, float
    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .offer: return "Copy it and offer Edit, Float and Translate"
        case .copy: return "Copy it"
        case .edit: return "Copy it and open it for marking up"
        case .float: return "Copy it and float it on the screen"
        }
    }
}

/// What choosing a clip does.
public enum PasteMode: String, CaseIterable, Identifiable {
    /// Put it on the clipboard and send ⌘V to the app you were using.
    case frontApp
    /// Only put it on the clipboard.
    case clipboard
    public var id: String { rawValue }
}

/// A single modifier key, used for quick paste and plain-text paste.
public enum ModifierKey: String, CaseIterable, Identifiable {
    case command, option, control, shift
    public var id: String { rawValue }

    public var symbol: String {
        switch self {
        case .command: return "⌘"
        case .option: return "⌥"
        case .control: return "⌃"
        case .shift: return "⇧"
        }
    }

    public var title: String {
        switch self {
        case .command: return "⌘ Command"
        case .option: return "⌥ Option"
        case .control: return "⌃ Control"
        case .shift: return "⇧ Shift"
        }
    }
}

/// Steps of the "Keep clips for" and "Keep chats for" sliders, in days. Nothing is kept forever by itself:
/// that is what pinboards and pinned chats are for.
/// How long clips are kept, in minutes. There is no longer: what is worth keeping goes on a pinboard.
public enum ClipAge {
    public static let steps = [10, 60, 480, 1440, 10_080, 20_160, month]
    public static let month = 43_200

    public static func title(_ minutes: Int) -> String {
        switch minutes {
        case ..<60: "\(minutes) min"
        case ..<1440: minutes == 60 ? "1 hour" : "\(minutes / 60) hours"
        case ..<10_080: minutes == 1440 ? "Day" : "\(minutes / 1440) days"
        case ..<month: minutes == 10_080 ? "Week" : "\(minutes / 10_080) weeks"
        default: "Month"
        }
    }
}

/// How long chats are kept.
public enum RetentionStep: Int, CaseIterable, Identifiable {
    case day = 1, week = 7, month = 30, quarter = 90, year = 365
    public var id: Int { rawValue }

    public var title: String {
        switch self {
        case .day: return "Day"
        case .week: return "Week"
        case .month: return "Month"
        case .quarter: return "3 months"
        case .year: return "Year"
        }
    }

    /// The closest step for a number of days.
    public init(days: Int) {
        // 0 was forever: the longest there is.
        if days <= 0 { self = .year; return }
        self = Self.allCases.min { abs($0.rawValue - days) < abs($1.rawValue - days) }!
    }
}

public enum ShelfEdge: String, CaseIterable, Identifiable {
    case bottom, top
    public var id: String { rawValue }
    public var title: String { self == .bottom ? "Bottom of screen" : "Top of screen" }
}

/// Which screen edge the notes bar sits on, and where along it.
public enum NotesEdge: String, CaseIterable, Identifiable {
    case right, left
    public var id: String { rawValue }
    public var title: String { self == .right ? "Right edge" : "Left edge" }
}

public enum NotesPlacement: String, CaseIterable, Identifiable {
    case top, center, bottom
    public var id: String { rawValue }
    public var title: String { rawValue.capitalized }
}

/// The typeface notes are written in.
public enum NotesFont: String, CaseIterable, Identifiable {
    case system, rounded, serif, monospaced
    public var id: String { rawValue }
    public var title: String { self == .system ? "System" : rawValue.capitalized }
}

/// Light or dark for PasteClip's own windows, or as the system is.
public enum AppAppearance: String, CaseIterable, Identifiable {
    case system, light, dark
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .system: return "As the system"
        case .light: return "Light"
        case .dark: return "Dark"
        }
    }
}

/// User preferences, saved in UserDefaults as they change.
public final class AppSettings: ObservableObject {
    private let defaults: UserDefaults

    @Published public var historyLimit: Int { didSet { defaults.set(historyLimit, forKey: "historyLimit") } }
    @Published public var retentionMinutes: Int {
        didSet {
            defaults.set(retentionMinutes, forKey: "retentionMinutes")
            // Shorter, as chosen by the user: counts at once. On the way back to the same it changes nothing.
            if retentionMinutes < oldValue { clipsSpared = nil }
        }
    }
    /// Until when no clip goes for its age, for someone whose history was kept longer than it can be now: time to put the
    /// old ones worth keeping on a pinboard.
    public private(set) var clipsSpared: Date? { didSet { defaults.set(clipsSpared, forKey: "clipsSpared") } }
    /// The retention was never set, which up to 2.0 meant forever; or PasteClip is new here.
    public let retentionWasUnset: Bool
    /// What the store goes by now; 0 for no limit.
    public func clipMinutes(_ minutes: Int, now: Date = Date()) -> Int {
        minutes == retentionMinutes && clipsSpared.map { now < $0 } == true ? 0 : minutes
    }
    @Published public var excludedBundleIDs: [String] { didSet { defaults.set(excludedBundleIDs, forKey: "excludedBundleIDs") } }
    @Published public var playSounds: Bool { didSet { defaults.set(playSounds, forKey: "playSounds") } }
    @Published public var shelfEdge: ShelfEdge { didSet { defaults.set(shelfEdge.rawValue, forKey: "shelfEdge") } }
    /// How tall the shelf was dragged; what fits the screen it's on is up to the shelf.
    @Published public var shelfHeight: Double { didSet { defaults.set(shelfHeight, forKey: "shelfHeight") } }
    @Published public var appearance: AppAppearance { didSet { defaults.set(appearance.rawValue, forKey: "appearance") } }
    @Published public var shelfHotKey: KeyCombo? { didSet { store(shelfHotKey, "shelfHotKey") } }
    @Published public var stackHotKey: KeyCombo? { didSet { store(stackHotKey, "stackHotKey") } }
    @Published public var pasteNextHotKey: KeyCombo? { didSet { store(pasteNextHotKey, "pasteNextHotKey") } }
    @Published public var pauseHotKey: KeyCombo? { didSet { store(pauseHotKey, "pauseHotKey") } }
    /// `ClipStore.pausedUntil`, kept: saving mustn't go on because the app or the Mac was started again.
    public var pausedUntil: Date? {
        get { defaults.object(forKey: "pausedUntil") as? Date }
        set { defaults.set(newValue, forKey: "pausedUntil") }
    }
    @Published public var nextPinboardKey: KeyCombo? { didSet { store(nextPinboardKey, "nextPinboardKey") } }
    @Published public var previousPinboardKey: KeyCombo? { didSet { store(previousPinboardKey, "previousPinboardKey") } }
    @Published public var captureTextHotKey: KeyCombo? { didSet { store(captureTextHotKey, "captureTextHotKey") } }
    /// In the shelf: floats the selected images, translated where their text is.
    /// Translates an area of the screen, shown over it.
    @Published public var translateScreenHotKey: KeyCombo? { didSet { store(translateScreenHotKey, "translateScreenHotKey") } }
    /// Takes a screenshot of an area, saved as an image clip.
    @Published public var screenshotHotKey: KeyCombo? { didSet { store(screenshotHotKey, "screenshotHotKey") } }
    @Published public var screenshotAction: ScreenshotAction {
        didSet { defaults.set(screenshotAction.rawValue, forKey: "screenshotAction") }
    }
    /// Floats the latest image clip, or the ones selected in the shelf, or the image being edited.
    @Published public var floatImageKey: KeyCombo? { didSet { store(floatImageKey, "floatImageKey") } }
    @Published public var quickPasteModifier: ModifierKey { didSet { defaults.set(quickPasteModifier.rawValue, forKey: "quickPasteModifier") } }
    @Published public var plainTextModifier: ModifierKey { didSet { defaults.set(plainTextModifier.rawValue, forKey: "plainTextModifier") } }

    @Published public var pasteMode: PasteMode { didSet { defaults.set(pasteMode.rawValue, forKey: "pasteMode") } }
    @Published public var alwaysPlainText: Bool { didSet { defaults.set(alwaysPlainText, forKey: "alwaysPlainText") } }

    @Published public var hideDuringScreenSharing: Bool { didSet { defaults.set(hideDuringScreenSharing, forKey: "hideDuringScreenSharing") } }
    @Published public var linkPreviews: Bool { didSet { defaults.set(linkPreviews, forKey: "linkPreviews") } }
    /// Cover keys and passwords found in copied text (`Secrets`), and ask before AI gets them.
    @Published public var hidesSecrets: Bool { didSet { defaults.set(hidesSecrets, forKey: "hidesSecrets") } }
    /// How long clips with one are kept; 0 for as long as the others.
    @Published public var secretMinutes: Int { didSet { defaults.set(secretMinutes, forKey: "secretMinutes") } }
    /// Skip clips marked `org.nspasteboard.ConcealedType` (passwords).
    @Published public var skipConcealed: Bool { didSet { defaults.set(skipConcealed, forKey: "skipConcealed") } }
    /// Skip clips marked `org.nspasteboard.TransientType` or `AutoGeneratedType`.
    @Published public var skipTransient: Bool { didSet { defaults.set(skipTransient, forKey: "skipTransient") } }

    /// Languages to read on screen and in copied images, most likely first.
    @Published public var textLanguages: [String] { didSet { defaults.set(textLanguages, forKey: "textLanguages") } }
    /// Keep the lines of text read from the screen as they are, rather than joining them into paragraphs.
    @Published public var keepLineBreaks: Bool { didSet { defaults.set(keepLineBreaks, forKey: "keepLineBreaks") } }
    /// Look for text in copied images so they can be searched and pasted as text.
    @Published public var findTextInImages: Bool { didSet { defaults.set(findTextInImages, forKey: "findTextInImages") } }

    @Published public var translateHotKey: KeyCombo? { didSet { store(translateHotKey, "translateHotKey") } }
    /// Languages to translate into, in order: text goes into the first one it isn't already in.
    @Published public var translationTargets: [String] { didSet { defaults.set(translationTargets, forKey: "translationTargets") } }
    /// Another free service translates while the chosen one is limiting requests.
    @Published public var translationStandIn: Bool { didSet { defaults.set(translationStandIn, forKey: "translationStandIn") } }
    @Published public var translationService: TranslationService {
        didSet { defaults.set(translationService.rawValue, forKey: "translationService") }
    }
    /// The translate shortcut takes the text selected in the front app, if there is any, before the clipboard.
    @Published public var translateSelection: Bool { didSet { defaults.set(translateSelection, forKey: "translateSelection") } }
    /// Show a translation of text copied from the screen.
    @Published public var translateScreenText: Bool { didSet { defaults.set(translateScreenText, forKey: "translateScreenText") } }
    /// Add copied and pasted translations to history.
    /// Add images translated where their text is to history.
    @Published public var saveImageTranslations: Bool {
        didSet { defaults.set(saveImageTranslations, forKey: "saveImageTranslations") }
    }
    /// AI services the user set up by their address.
    @Published public var otherServices: [OtherService] {
        didSet {
            OtherServices.shared.keep(otherServices)
            defaults.set(try? JSONEncoder().encode(otherServices), forKey: "otherServices")
        }
    }

    /// Adds a service of the user's own, or changes it. One that's somewhere else now has to be agreed to anew.
    public func keep(_ service: OtherService) {
        guard let i = otherServices.firstIndex(where: { $0.id == service.id }) else { return otherServices.append(service) }
        if otherServices[i].address != service.address { aiAllowed.removeAll { $0 == service.id } }
        otherServices[i] = service
    }

    /// Takes it out, with all that was picked for it.
    public func removeOther(_ id: String) {
        if translationService == .other(id) { translationService = .google }
        if aiService == .other(id) { aiService = nil }
        if aiBackup == id { aiBackup = nil }
        if pictureService == .other(id) { pictureService = nil }
        translationModels[id] = nil
        translationModelLists[id] = nil
        aiAllowed.removeAll { $0 == id }
        otherServices.removeAll { $0.id == id }
    }

    /// The model chosen for each AI service, by its raw value; a missing one uses the service's default.
    @Published public var translationModels: [String: String] {
        didSet { defaults.set(translationModels, forKey: "translationModels") }
    }
    /// Models each AI provider listed for the user's key, by the service's raw value, newest first.
    @Published public var translationModelLists: [String: [String]] {
        didSet { defaults.set(translationModelLists, forKey: "translationModelLists") }
    }
    /// Show the original text under its translation. Remembers the last choice made in the panel.
    @Published public var translationShowsOriginal: Bool {
        didSet { defaults.set(translationShowsOriginal, forKey: "translationShowsOriginal") }
    }
    /// Azure region of the Microsoft Translator key; empty for a global resource.
    @Published public var microsoftRegion: String { didSet { defaults.set(microsoftRegion, forKey: "microsoftRegion") } }

    // AI
    /// Off hides AI everywhere: the shelf's field, the panel for selected text, the shortcut.
    @Published public var aiEnabled: Bool { didSet { defaults.set(aiEnabled, forKey: "aiEnabled") } }
    /// Asks AI about the text selected in the front app.
    @Published public var aiHotKey: KeyCombo? { didSet { store(aiHotKey, "aiHotKey") } }
    /// Straight to changing the selected text. None by default: the AI shortcut pressed twice does it.
    @Published public var editHotKey: KeyCombo? { didSet { store(editHotKey, "editHotKey") } }
    /// How the user writes, in their own words. Empty for none.
    @Published public var writingStyle: String { didSet { defaults.set(writingStyle, forKey: "aiWritingStyle") } }
    /// The change made to a text last, offered first the next time.
    @Published public var lastEdit: TextEdit { didSet { lastEdit.id.map { defaults.set($0, forKey: "aiLastEdit") } } }
    @Published public var aiProvider: AIProvider { didSet { defaults.set(aiProvider.rawValue, forKey: "aiProvider") } }
    /// The service whose key AI uses; nil for the first one with a key.
    @Published public var aiService: TranslationService? {
        didSet {
            defaults.set(aiService?.rawValue, forKey: "aiService")
            // With "My key" picking a service was the yes to it; it may step in for the next one.
            if aiProvider == .key, let oldValue, oldValue != aiService, !aiAllowed.contains(oldValue.rawValue) { aiAllowed.append(oldValue.rawValue) }
        }
    }
    /// Who answers when an AI service can't: a service's raw value, "off", or nil for one of those agreed to.
    @Published public var aiBackup: String? { didSet { defaults.set(aiBackup, forKey: "aiBackup") } }

    /// The service to step in for `service`, among those set up. Only one the user agreed to send clips to, and
    /// none for a model on this Mac, unless it's on this Mac too: what's asked there isn't to leave it.
    public func backup(for service: TranslationService, among services: [TranslationService]) -> TranslationService? {
        guard aiEnabled, aiProvider != .onDevice, service.isAI, aiBackup != "off" else { return nil }
        let able = services.filter { $0.isAI && $0 != service && ($0.isLocal || !service.isLocal && aiAllowed.contains($0.rawValue)) }
        if let picked = able.first(where: { $0.rawValue == aiBackup }) { return picked }
        // Not one on this Mac by itself: the app that runs it is often closed.
        return able.first { $0 == .gemini } ?? able.first { !$0.isLocal }
    }
    /// Conversations are kept on this Mac after quitting.
    @Published public var aiKeepsChats: Bool { didSet { defaults.set(aiKeepsChats, forKey: "aiKeepsChats") } }
    /// How long after they were last used.
    @Published public var aiChatDays: Int {
        didSet {
            defaults.set(aiChatDays, forKey: "aiChatDays")
            if aiChatDays < oldValue { chatsCountedFrom = nil }
        }
    }
    /// Chats from before they had a limit of their own count from here, so none goes with the update.
    public private(set) var chatsCountedFrom: Date? { didSet { defaults.set(chatsCountedFrom, forKey: "chatsCountedFrom") } }
    /// Whether a chat last used then has been kept long enough.
    public func chatIsOld(_ used: Date, now: Date = Date()) -> Bool {
        max(used, chatsCountedFrom ?? .distantPast) < now.addingTimeInterval(-Double(aiChatDays) * 86_400)
    }
    /// The language of summaries and descriptions; nil for the clip's own.
    @Published public var aiLanguage: String? { didSet { defaults.set(aiLanguage, forKey: "aiLanguage") } }
    /// Whether who the user is and how they like their answers goes along with their questions.
    @Published public var usesAboutYou: Bool { didSet { defaults.set(usesAboutYou, forKey: "aiUsesAboutYou") } }
    @Published public var aboutYou: AboutYou {
        didSet {
            defaults.set(aboutYou.who, forKey: "aiAboutWho")
            defaults.set(aboutYou.wishes.map(\.rawValue), forKey: "aiAboutWishes")
            defaults.set(aboutYou.own, forKey: "aiAboutOwn")
        }
    }
    /// The line in a new chat that tells of it was closed, or read past.
    @Published public var aboutYouSeen: Bool { didSet { defaults.set(aboutYouSeen, forKey: "aiAboutSeen") } }
    /// Picked in the AI window; nil for the model named with the key.
    @Published public var aiSpeed: AISpeed? { didSet { defaults.set(aiSpeed?.rawValue, forKey: "aiSpeed") } }
    @Published public var aiPrompts: [AIPrompt] {
        didSet { defaults.set(try? JSONEncoder().encode(aiPrompts), forKey: "aiPrompts") }
    }
    /// How large the words of a chat are; ⌘+, ⌘− and ⌘0 in the AI window.
    @Published public var aiTextSize: AITextSize { didSet { defaults.set(aiTextSize.rawValue, forKey: "aiTextSize") } }
    /// Services the user agreed to send clips to, by raw value. Asked once for each.
    @Published public var aiAllowed: [String] { didSet { defaults.set(aiAllowed, forKey: "aiAllowed") } }
    /// Where the answer window was left: x, y, width, height on screen; empty until it's moved or resized.
    @Published public var answerWindowFrame: [Double] { didSet { defaults.set(answerWindowFrame, forKey: "aiWindowFrame") } }
    /// The list of chats beside the answer, as it was left.
    @Published public var aiShowsChats: Bool { didSet { defaults.set(aiShowsChats, forKey: "aiShowsChats") } }

    // Timer
    @Published public var timerEnabled: Bool { didSet { defaults.set(timerEnabled, forKey: "timerEnabled") } }
    @Published public var timerSound: Bool { didSet { defaults.set(timerSound, forKey: "timerSound") } }
    @Published public var newTimerHotKey: KeyCombo? { didSet { store(newTimerHotKey, "newTimerHotKey") } }
    /// Where the widget was left: the window's bottom left corner on screen; empty until it is moved.
    /// Where the user dragged the switch of the screenshot picker: x and y from 0 to 1. Empty where it starts.
    @Published public var pickerPlace: [Double] { didSet { defaults.set(pickerPlace, forKey: "pickerPlace") } }
    @Published public var timerPosition: [Double] { didSet { defaults.set(timerPosition, forKey: "timerPosition") } }
    /// How big the widget is, 0.6 to 1.2 of its full size.
    @Published public var timerScale: Double { didSet { defaults.set(timerScale, forKey: "timerScale") } }
    /// How many rings the widget shows at most (4 to 10); the rest are counted in a "+N" chip, so the widget never outgrows its window.
    @Published public var timerMaxVisible: Int { didSet { defaults.set(timerMaxVisible, forKey: "timerMaxVisible") } }
    /// Rings ordered by the time left (soonest first) instead of the order the tasks were added.
    @Published public var timerSortByRemaining: Bool { didSet { defaults.set(timerSortByRemaining, forKey: "timerSortByRemaining") } }
    /// Rings stacked in a column instead of a row; the column grows up from a "+" on the lower half of the screen and down from the upper half.
    /// The look of the timer widget, apart from the rest of the app: dark by default (white on grey glass).
    @Published public var timerAppearance: AppAppearance { didSet { defaults.set(timerAppearance.rawValue, forKey: "timerAppearance") } }
    @Published public var timerVertical: Bool { didSet { defaults.set(timerVertical, forKey: "timerVertical") } }
    /// The colour of the Timer tab on the notes bar; nil follows the system accent.
    @Published public var timerTabColor: NoteColor? { didSet { defaults.set(timerTabColor?.rawValue, forKey: "timerTabColor") } }

    // Notes
    @Published public var notesEnabled: Bool { didSet { defaults.set(notesEnabled, forKey: "notesEnabled") } }
    @Published public var notesEdge: NotesEdge { didSet { defaults.set(notesEdge.rawValue, forKey: "notesEdge") } }
    @Published public var notesPlacement: NotesPlacement { didSet { defaults.set(notesPlacement.rawValue, forKey: "notesPlacement") } }
    /// Show the bar on every screen, or only the main one.
    @Published public var notesOnAllScreens: Bool { didSet { defaults.set(notesOnAllScreens, forKey: "notesOnAllScreens") } }
    /// How long the pointer rests on the bar before it opens, in milliseconds.
    @Published public var notesHoverDelay: Int { didSet { defaults.set(notesHoverDelay, forKey: "notesHoverDelay") } }
    @Published public var notesShowInFullScreen: Bool { didSet { defaults.set(notesShowInFullScreen, forKey: "notesShowInFullScreen") } }
    @Published public var notesFont: NotesFont { didSet { defaults.set(notesFont.rawValue, forKey: "notesFont") } }
    @Published public var notesFontSize: Double { didSet { defaults.set(notesFontSize, forKey: "notesFontSize") } }
    /// Style Markdown (bold, headings, lists, tasks) as it's typed; the text stays plain.
    /// The first window, with everything macOS has to allow, was gone through.
    public var welcomeDone: Bool {
        get { defaults.bool(forKey: "welcomeDone") }
        set { defaults.set(newValue, forKey: "welcomeDone") }
    }
    /// The welcome notes were added once, so deleting them doesn't bring them back.
    public var notesWelcomeAdded: Bool {
        get { defaults.bool(forKey: "notesWelcomeAdded") }
        set { defaults.set(newValue, forKey: "notesWelcomeAdded") }
    }
    @Published public var notesMarkdown: Bool { didSet { defaults.set(notesMarkdown, forKey: "notesMarkdown") } }
    @Published public var newNoteHotKey: KeyCombo? { didSet { store(newNoteHotKey, "newNoteHotKey") } }
    @Published public var allNotesHotKey: KeyCombo? { didSet { store(allNotesHotKey, "allNotesHotKey") } }
    /// Who translates the text in pictures; nil for whoever does it best (see `PicturePlan`).
    @Published public var pictureService: TranslationService? { didSet { defaults.set(pictureService?.rawValue, forKey: "pictureService") } }
    @Published public var archivedNotesHotKey: KeyCombo? { didSet { store(archivedNotesHotKey, "archivedNotesHotKey") } }

    // MARK: What is on

    /// Each part of the app can be turned off on the Features page: its buttons, menu items and shortcuts go away then,
    /// what was made with it stays. All are on to start with, so that they're found.
    @Published public var stackEnabled: Bool { didSet { defaults.set(stackEnabled, forKey: "stackEnabled") } }
    @Published public var captureEnabled: Bool { didSet { defaults.set(captureEnabled, forKey: "captureEnabled") } }
    @Published public var floatEnabled: Bool { didSet { defaults.set(floatEnabled, forKey: "floatEnabled") } }
    @Published public var translationEnabled: Bool { didSet { defaults.set(translationEnabled, forKey: "translationEnabled") } }

    /// The shortcuts as they work now: none for what is turned off.
    public var activeFloatKey: KeyCombo? { floatEnabled ? floatImageKey : nil }
    public var activeTranslateKey: KeyCombo? { translationEnabled ? translateHotKey : nil }
    public var activeTranslateScreenKey: KeyCombo? { captureEnabled && translationEnabled ? translateScreenHotKey : nil }
    public var activeCaptureKey: KeyCombo? { captureEnabled ? screenshotHotKey : nil }
    public var activeCaptureTextKey: KeyCombo? { captureEnabled ? captureTextHotKey : nil }

    /// What happens after a screenshot; floating it only while that is on.
    public var activeScreenshotAction: ScreenshotAction { screenshotAction == .float && !floatEnabled ? .offer : screenshotAction }

    /// For who opens PasteClip for the first time. One shortcut takes anything from the screen, and the card after it copies
    /// its text or translates it; those two have shortcuts of their own only for who knew them, or sets them.
    public func startFresh() {
        retentionMinutes = ClipAge.month
        clipsSpared = nil
        captureTextHotKey = nil
        translateScreenHotKey = nil
    }

    public static let notesFontSizes = 11.0...22.0

    /// True while a shortcut field is listening, so global hotkeys can step aside. Not saved.
    @Published public var isRecordingShortcut = false

    public static let historyLimits = [10, 25, 50, 100, 250, 500, 1000, 2500, 5000]
    /// 0 keeps clips with a secret as long as the others.
    public static let secretTimes = [10, 60, 1440, 0]
    public static let defaultExcluded = ["com.apple.keychainaccess", "com.apple.Passwords"]

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        historyLimit = defaults.object(forKey: "historyLimit") as? Int ?? 500
        // Up to 2.8.0 in days, up to a year; before that 0 or nothing was forever.
        let days = defaults.object(forKey: "retentionDays") as? Int, minutes = defaults.object(forKey: "retentionMinutes") as? Int
        retentionWasUnset = days == nil && minutes == nil
        let kept = defaults.object(forKey: "clipsSpared") as? Date
        if let minutes, minutes > 0 {
            (retentionMinutes, clipsSpared) = (min(minutes, ClipAge.month), kept)
        } else {
            let old = days.map { $0 > 0 ? $0 * 1440 : .max } ?? .max
            let now = min(old, ClipAge.month)
            retentionMinutes = now
            // A limit shorter than what was chosen gives time to pin what is worth keeping.
            let spared = old > ClipAge.month ? max(kept ?? .distantPast, Date().addingTimeInterval(30 * 86_400)) : kept
            clipsSpared = spared
            defaults.set(now, forKey: "retentionMinutes")
            defaults.set(spared, forKey: "clipsSpared")
        }
        hidesSecrets = defaults.object(forKey: "hidesSecrets") as? Bool ?? true
        secretMinutes = defaults.object(forKey: "secretMinutes") as? Int ?? 10
        let keysSwapped = defaults.bool(forKey: "aiAndTranslateKeysSwapped")
        excludedBundleIDs = defaults.stringArray(forKey: "excludedBundleIDs") ?? Self.defaultExcluded
        playSounds = defaults.object(forKey: "playSounds") as? Bool ?? false
        shelfEdge = ShelfEdge(rawValue: defaults.string(forKey: "shelfEdge") ?? "") ?? .bottom
        shelfHeight = defaults.object(forKey: "shelfHeight") as? Double ?? 400
        appearance = AppAppearance(rawValue: defaults.string(forKey: "appearance") ?? "") ?? .system
        shelfHotKey = Self.load(defaults, "shelfHotKey", default: .openShelf)
        stackHotKey = Self.load(defaults, "stackHotKey", default: .toggleStack)
        pasteNextHotKey = Self.load(defaults, "pasteNextHotKey", default: .pasteNext)
        pauseHotKey = Self.load(defaults, "pauseHotKey", default: .pauseSaving)
        nextPinboardKey = Self.load(defaults, "nextPinboardKey", default: .nextPinboard)
        previousPinboardKey = Self.load(defaults, "previousPinboardKey", default: .previousPinboard)
        captureTextHotKey = Self.load(defaults, "captureTextHotKey", default: .captureText)
        floatImageKey = Self.load(defaults, "floatImageKey", default: .floatImage)
        timerEnabled = defaults.object(forKey: "timerEnabled") as? Bool ?? true
        timerSound = defaults.object(forKey: "timerSound") as? Bool ?? true
        pickerPlace = defaults.array(forKey: "pickerPlace") as? [Double] ?? []
        timerPosition = defaults.array(forKey: "timerPosition") as? [Double] ?? []
        timerScale = min(1.2, max(0.6, defaults.object(forKey: "timerScale") as? Double ?? 0.8))
        timerMaxVisible = min(TimerLayout.maxLimit, max(TimerLayout.minLimit, defaults.object(forKey: "timerMaxVisible") as? Int ?? TimerLayout.defaultLimit))
        timerSortByRemaining = defaults.object(forKey: "timerSortByRemaining") as? Bool ?? false
        timerVertical = defaults.object(forKey: "timerVertical") as? Bool ?? false
        timerAppearance = AppAppearance(rawValue: defaults.string(forKey: "timerAppearance") ?? "") ?? .system
        timerTabColor = (defaults.string(forKey: "timerTabColor")).flatMap(NoteColor.init(rawValue:))
        newTimerHotKey = Self.load(defaults, "newTimerHotKey", default: .newTimer)
        notesEnabled = defaults.object(forKey: "notesEnabled") as? Bool ?? true
        notesEdge = NotesEdge(rawValue: defaults.string(forKey: "notesEdge") ?? "") ?? .right
        notesPlacement = NotesPlacement(rawValue: defaults.string(forKey: "notesPlacement") ?? "") ?? .center
        notesOnAllScreens = defaults.object(forKey: "notesOnAllScreens") as? Bool ?? true
        notesHoverDelay = defaults.object(forKey: "notesHoverDelay") as? Int ?? 100
        notesShowInFullScreen = defaults.bool(forKey: "notesShowInFullScreen")
        notesFont = NotesFont(rawValue: defaults.string(forKey: "notesFont") ?? "") ?? .system
        notesFontSize = defaults.object(forKey: "notesFontSize") as? Double ?? 13.5
        notesMarkdown = defaults.object(forKey: "notesMarkdown") as? Bool ?? true
        newNoteHotKey = Self.load(defaults, "newNoteHotKey", default: .newNote)
        allNotesHotKey = Self.load(defaults, "allNotesHotKey", default: .allNotes)
        archivedNotesHotKey = Self.load(defaults, "archivedNotesHotKey", default: .archivedNotes)
        screenshotHotKey = Self.load(defaults, "screenshotHotKey", default: .captureArea)
        translateScreenHotKey = Self.load(defaults, "translateScreenHotKey", default: .translateScreen)
        screenshotAction = ScreenshotAction(rawValue: defaults.string(forKey: "screenshotAction") ?? "") ?? .offer
        quickPasteModifier = ModifierKey(rawValue: defaults.string(forKey: "quickPasteModifier") ?? "") ?? .command
        plainTextModifier = ModifierKey(rawValue: defaults.string(forKey: "plainTextModifier") ?? "") ?? .shift
        pasteMode = PasteMode(rawValue: defaults.string(forKey: "pasteMode") ?? "") ?? .frontApp
        alwaysPlainText = defaults.bool(forKey: "alwaysPlainText")
        hideDuringScreenSharing = defaults.bool(forKey: "hideDuringScreenSharing")
        // Off until asked for: fetching a copied link visits it, and a one-time link may be used up by that.
        linkPreviews = defaults.object(forKey: "linkPreviews") as? Bool ?? false
        skipConcealed = defaults.object(forKey: "skipConcealed") as? Bool ?? true
        skipTransient = defaults.object(forKey: "skipTransient") as? Bool ?? true
        textLanguages = defaults.stringArray(forKey: "textLanguages") ?? TextRecognizer.defaultLanguages
        keepLineBreaks = defaults.object(forKey: "keepLineBreaks") as? Bool ?? true
        findTextInImages = defaults.object(forKey: "findTextInImages") as? Bool ?? true
        translateHotKey = Self.load(defaults, "translateHotKey", default: keysSwapped ? .translate : .controlSpace)
        aiEnabled = defaults.object(forKey: "aiEnabled") as? Bool ?? true
        stackEnabled = defaults.object(forKey: "stackEnabled") as? Bool ?? true
        captureEnabled = defaults.object(forKey: "captureEnabled") as? Bool ?? true
        floatEnabled = defaults.object(forKey: "floatEnabled") as? Bool ?? true
        translationEnabled = defaults.object(forKey: "translationEnabled") as? Bool ?? true
        aiHotKey = Self.load(defaults, "aiHotKey", default: keysSwapped ? .askAI : .optionSpace)
        editHotKey = defaults.data(forKey: "editHotKey").flatMap { try? JSONDecoder().decode(KeyCombo.self, from: $0) }
        writingStyle = defaults.string(forKey: "aiWritingStyle") ?? ""
        lastEdit = defaults.string(forKey: "aiLastEdit").flatMap(TextEdit.init(id:)) ?? .fix
        let others = defaults.data(forKey: "otherServices").flatMap { try? JSONDecoder().decode([OtherService].self, from: $0) } ?? []
        otherServices = others
        OtherServices.shared.keep(others)
        aiProvider = defaults.string(forKey: "aiProvider").flatMap(AIProvider.init(rawValue:)) ?? .automatic
        aiService = defaults.string(forKey: "aiService").flatMap(TranslationService.init(rawValue:))
        aiBackup = defaults.string(forKey: "aiBackup")
        aiKeepsChats = defaults.object(forKey: "aiKeepsChats") as? Bool ?? true
        if let days = defaults.object(forKey: "aiChatDays") as? Int, days > 0 {
            aiChatDays = days
            chatsCountedFrom = defaults.object(forKey: "chatsCountedFrom") as? Date
        } else {
            let now = Date()
            aiChatDays = RetentionStep.month.rawValue
            chatsCountedFrom = now
            defaults.set(RetentionStep.month.rawValue, forKey: "aiChatDays")
            defaults.set(now, forKey: "chatsCountedFrom")
        }
        aiLanguage = defaults.string(forKey: "aiLanguage")
        usesAboutYou = defaults.object(forKey: "aiUsesAboutYou") as? Bool ?? true
        aboutYou = AboutYou(who: defaults.string(forKey: "aiAboutWho") ?? "", wishes: (defaults.stringArray(forKey: "aiAboutWishes") ?? []).compactMap(AnswerWish.init),
                            own: defaults.string(forKey: "aiAboutOwn") ?? "")
        aboutYouSeen = defaults.bool(forKey: "aiAboutSeen")
        aiSpeed = defaults.string(forKey: "aiSpeed").flatMap(AISpeed.init)
        let prompts = defaults.data(forKey: "aiPrompts").flatMap { try? JSONDecoder().decode([AIPrompt].self, from: $0) } ?? []
        // Once: taken out, they stay out, and who has prompts of their own needs no samples.
        let needsSamples = !defaults.bool(forKey: "aiSamplePromptsGiven") && prompts.isEmpty
        aiPrompts = needsSamples ? AIPrompt.samples : prompts
        aiAllowed = defaults.stringArray(forKey: "aiAllowed") ?? []
        answerWindowFrame = defaults.array(forKey: "aiWindowFrame") as? [Double] ?? []
        aiShowsChats = defaults.object(forKey: "aiShowsChats") as? Bool ?? true
        aiTextSize = (defaults.object(forKey: "aiTextSize") as? Int).flatMap(AITextSize.init(rawValue:)) ?? .standard
        translationTargets = defaults.stringArray(forKey: "translationTargets") ?? Translator.defaultTargets
        translationStandIn = defaults.object(forKey: "translationStandIn") as? Bool ?? true
        translationService = TranslationService(rawValue: defaults.string(forKey: "translationService") ?? "") ?? .google
        translateSelection = defaults.object(forKey: "translateSelection") as? Bool ?? true
        translateScreenText = defaults.object(forKey: "translateScreenText") as? Bool ?? true
        pictureService = defaults.string(forKey: "pictureService").flatMap(TranslationService.init(rawValue:))
        saveImageTranslations = defaults.object(forKey: "saveImageTranslations") as? Bool ?? true
        microsoftRegion = defaults.string(forKey: "microsoftRegion") ?? ""
        translationModelLists = defaults.dictionary(forKey: "translationModelLists") as? [String: [String]] ?? [:]
        translationShowsOriginal = defaults.object(forKey: "translationShowsOriginal") as? Bool ?? true
        let models = defaults.dictionary(forKey: "translationModels") as? [String: String] ?? [:]
        translationModels = Dictionary(uniqueKeysWithValues: models.map { ($0, TranslationService.successor(of: $1, from: $0) ?? $1) })
        if needsSamples { defaults.set(try? JSONEncoder().encode(aiPrompts), forKey: "aiPrompts") }
        defaults.set(true, forKey: "aiSamplePromptsGiven")
        // ⇧⌘2 copied text from the screen before it translated it; a copy of that shortcut saved
        // then (by resetting shortcuts) moves along with the new default.
        if defaults.data(forKey: "translateScreenHotKey") == nil, captureTextHotKey == .translateScreen {
            captureTextHotKey = .captureText
            store(captureTextHotKey, "captureTextHotKey")
        }
        // AI was ⌃⇧A, and ⌥Space copied text from the screen: each moves to its new default once, unless the
        // user chose otherwise.
        if !defaults.bool(forKey: "aiKeyMovedToOptionSpace") {
            let others = [shelfHotKey, stackHotKey, pasteNextHotKey, screenshotHotKey, translateScreenHotKey, translateHotKey, floatImageKey,
                          newTimerHotKey, newNoteHotKey, allNotesHotKey, archivedNotesHotKey]
            if defaults.data(forKey: "aiHotKey") == nil || aiHotKey == .firstAskAI {
                aiHotKey = others.contains(.optionSpace) ? .firstAskAI : .optionSpace
                store(aiHotKey, "aiHotKey")
            }
            if captureTextHotKey == .optionSpace || defaults.data(forKey: "captureTextHotKey") == nil {
                // Free when AI has a key of the user's own.
                captureTextHotKey = aiHotKey == .optionSpace || others.contains(.optionSpace) ? .captureText : .optionSpace
                store(captureTextHotKey, "captureTextHotKey")
            }
            defaults.set(true, forKey: "aiKeyMovedToOptionSpace")
        }
        // Then AI and translating traded ⌥Space and ⌃Space, once. Only when both were as they came: a user
        // who changed either keeps both, so no key they know does something else.
        if !keysSwapped {
            if aiHotKey == .optionSpace, translateHotKey == .controlSpace {
                aiHotKey = .askAI
                translateHotKey = .translate
            }
            store(aiHotKey, "aiHotKey")
            store(translateHotKey, "translateHotKey")
            defaults.set(true, forKey: "aiAndTranslateKeysSwapped")
        }
        // New in 2.10: a key the user already gave to something else stays there.
        if defaults.data(forKey: "pauseHotKey") == nil,
           [shelfHotKey, stackHotKey, pasteNextHotKey, screenshotHotKey, translateScreenHotKey, captureTextHotKey, translateHotKey, floatImageKey,
            aiHotKey, editHotKey, newTimerHotKey, newNoteHotKey, allNotesHotKey, archivedNotesHotKey].contains(.pauseSaving) {
            pauseHotKey = nil
        }
        // Floating an image was ⇧⌘P, VS Code's Command Palette, at first; a key kept as it was moves
        // to the new default once.
        if !defaults.bool(forKey: "floatImageKeyMoved") {
            if floatImageKey == KeyCombo(keyCode: 35, modifiers: KeyCombo.command | KeyCombo.shift, keyName: "P") {
                floatImageKey = .floatImage
            }
            defaults.set(true, forKey: "floatImageKeyMoved")
        }
        // Then ⌥⌘P; a key kept as that moves to ⌃F once.
        if !defaults.bool(forKey: "floatImageKeyMovedToControlF") {
            if floatImageKey == KeyCombo(keyCode: 35, modifiers: KeyCombo.command | KeyCombo.option, keyName: "P") {
                floatImageKey = .floatImage
            }
            defaults.set(true, forKey: "floatImageKeyMovedToControlF")
        }
    }

    public func resetShortcuts() {
        shelfHotKey = .openShelf
        stackHotKey = .toggleStack
        pasteNextHotKey = .pasteNext
        pauseHotKey = .pauseSaving
        nextPinboardKey = .nextPinboard
        previousPinboardKey = .previousPinboard
        captureTextHotKey = .captureText
        floatImageKey = .floatImage
        screenshotHotKey = .captureArea
        translateScreenHotKey = .translateScreen
        translateHotKey = .translate
        aiHotKey = .askAI
        editHotKey = nil
        newTimerHotKey = .newTimer
        newNoteHotKey = .newNote
        allNotesHotKey = .allNotes
        archivedNotesHotKey = .archivedNotes
        quickPasteModifier = .command
        plainTextModifier = .shift
    }

    /// A missing key means "use the default"; a stored empty value means "no shortcut".
    private static func load(_ defaults: UserDefaults, _ key: String, default value: KeyCombo) -> KeyCombo? {
        guard let data = defaults.data(forKey: key) else { return value }
        return try? JSONDecoder().decode(KeyCombo.self, from: data)
    }

    private func store(_ combo: KeyCombo?, _ key: String) {
        defaults.set(combo.flatMap { try? JSONEncoder().encode($0) } ?? Data(), forKey: key)
    }
}
