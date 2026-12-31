import AppKit
import Testing
@testable import PasteClipCore

/// Made-up keys, put together here: written out whole, the tools that look for leaked keys would find them in this file.
private func fake(_ count: Int, _ letters: String = "a7Kq2Zt9Wm4Xc6Vb") -> String { String(String(repeating: letters, count: count / letters.count + 1).prefix(count)) }
private func hex(_ count: Int) -> String { fake(count, "0a1b2c3d4e5f6789") }
private let dots = Secrets.dots

@Test func keysOfKnownServicesAreFound() {
    let keys = ["sk-proj-" + fake(80), "sk-ant-api03-" + fake(95), "sk-or-v1-" + hex(64), "sk-" + fake(48), "sk-" + hex(32), "AIza" + fake(35), "gsk_" + fake(52), "xai-" + fake(80), "pplx-" + fake(48), "hf_" + fake(34),
                "ghp_" + fake(36), "gho_" + fake(36), "ghs_" + fake(36), "github_pat_" + fake(82), "glpat-" + fake(20), "npm_" + fake(36), "pypi-" + fake(120), "dckr_pat_" + fake(27),
                "AKIA" + fake(16, "QW3RTY7ABCDEFGH2"), "GOCSPX-" + fake(28), "ya29." + fake(60), "dop_v1_" + hex(64), "dapi" + hex(32), "hvs." + fake(95), "sb_secret_" + fake(31),
                "xoxb-" + "1234567890-1234567890123-" + fake(24), "xapp-1-A0" + fake(60, "ABCDEF0123456789"), "SG." + fake(22) + "." + fake(43), "SK" + hex(32), hex(32) + "-us12", "123456789:AA" + fake(33),
                "sk_live_" + fake(24), "rk_test_" + fake(24), "whsec_" + fake(32), "shpat_" + hex(32), "lin_api_" + fake(40), "ntn_" + fake(46), "figd_" + fake(40), "glsa_" + fake(32) + "_" + hex(8), "PMAK-" + hex(24) + "-" + hex(34)]
    for key in keys {
        #expect(Secrets.find(in: key)?.name == "API key", "\(key)")
        // Its end tells it from others; the rest doesn't show, nor does it in a sentence or in quotes.
        for text in [key, "use \(key), please", "\"\(key)\"", "KEY: \(key)\n"] {
            let shown = Secrets.covered(text)
            #expect(shown.contains(dots) && shown.contains(String(key.suffix(4))) && !shown.contains(key.suffix(12)), "\(text)")
            let sent = Secrets.removed(from: text)
            #expect(!sent.contains(key.suffix(4)) && sent.contains("[") , "\(sent)")
        }
        #expect(Secrets.removed(from: key) == "[API key]")
    }
}

@Test func tokensPrivateKeysAndAddressesAreFound() {
    let token = "eyJ" + fake(33) + ".eyJ" + fake(60) + "." + fake(43)
    #expect(Secrets.find(in: token)?.name == "Token")
    #expect(Secrets.covered("Authorization: Bearer " + fake(40)).hasPrefix("Authorization: Bearer " + dots))
    for kind in ["", "RSA ", "EC ", "OPENSSH ", "ENCRYPTED "] {
        let text = "-----BEGIN \(kind)PRIVATE KEY-----\n\(fake(64))\n\(fake(64))\n-----END \(kind)PRIVATE KEY-----"
        #expect(Secrets.find(in: text)?.name == "Private key")
        #expect(Secrets.covered(text) == "-----BEGIN \(kind)PRIVATE KEY-----\n\(dots)\n-----END \(kind)PRIVATE KEY-----")
        // Copied only in part.
        #expect(!Secrets.covered(String(text.prefix(100))).contains(fake(20)))
    }
    #expect(Secrets.covered("postgres://lemon:sour-one@db.example.com:5432/stand") == "postgres://lemon:\(dots)@db.example.com:5432/stand")
    #expect(Secrets.removed(from: "redis://:sour-one@cache.example.com") == "redis://:[hidden]@cache.example.com")
    #expect(Secrets.find(in: "https://hooks.slack.com/services/" + "T00000000/B00000000/" + fake(24))?.name == "Webhook")
}

@Test func aSettingsFileKeepsItsNames() {
    let file = "# The stand\nAPP_NAME=lemonade-stand\nAPP_PORT=8080\nexport DB_PASSWORD=\"made up & sour\"\nPAYMENT_SECRET=demo51LemonNotReal # not real\nMAP_API_KEY='demo-map-000'\nDATABASE_URL=postgres://lemon:sour@db/stand\n"
    let found = Secrets.find(in: file)
    #expect(found?.name == ".env")
    #expect(Secrets.covered(file) == "# The stand\nAPP_NAME=lemonade-stand\nAPP_PORT=8080\nexport DB_PASSWORD=\"\(dots)\"\nPAYMENT_SECRET=\(dots) # not real\nMAP_API_KEY='\(dots)'\nDATABASE_URL=postgres://lemon:\(dots)@db/stand\n")
    #expect(Secrets.covered("AWS_SECRET_ACCESS_KEY=" + fake(40)) == "AWS_SECRET_ACCESS_KEY=" + dots)
    #expect(Secrets.covered("DB_PASSWORD=123456") == "DB_PASSWORD=" + dots)
    for text in ["{\"password\": \"Sour-Lemon-9\"}", "client_secret: 9fLemon77Sour", "const apiKey = \"9fLemon77Sour\"", "db.password=Sour1Lemon"] { #expect(Secrets.covered(text).contains(dots), "\(text)") }
    for text in ["Password: Sour@1234", "• mật khẩu: Chanh#2026", "user: an\npass: Chanh#2026"] { #expect(Secrets.find(in: text)?.name == "Password", "\(text)") }
    // The same in a manual or in test cases is what it's about.
    #expect(Secrets.find(in: String(repeating: "Open the page and sign in as a guest of the stand.\n", count: 20) + "Password: Sour@1234") == nil)
}

@Test func ordinaryTextIsLeftAlone() {
    let texts = ["The seeds are in the shed, second shelf.", "Bread, olives, two lemons", "https://example.com/reset?step=2", "https://an@example.com/a", "mailto:an@example.com", "#FF8800",
                 "func total(_ items: [Item]) -> Int {\n    items.reduce(0) { $0 + $1.price }\n}", "let token = parser.nextToken()", "password: required", "Password: ********", "Forgot your password? Reset it here.",
                 "API_KEY=your-api-key-here", "API_KEY=${API_KEY}", "SECRET=<your secret>", "token: process.env.TOKEN2", "PWD=/Users/an/stand1", "PUBLIC_KEY=abcdef123456", "TOKEN_EXPIRY=36000000", "PRIMARY_KEY=order_id_2", "MAX_TOKENS=40960000",
                 "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855", "123e4567-e89b-12d3-a456-426614174000", "sk-fading-circle-container-large", "task-management-board-2026-overview", "-----BEGIN PUBLIC KEY-----\nabc\n-----END PUBLIC KEY-----",
                 "tokenCount: 48213377", "passwordMinLength = 12345678", "4242 4242 4242 4242", "Xin chào, 9 giờ sáng mai gặp ở quầy nhé!"]
    for text in texts {
        #expect(Secrets.find(in: text) == nil, "\(text)")
        #expect(Secrets.covered(text) == text && Secrets.removed(from: text) == text)
    }
}

/// Every copy waits for this.
@Test func lookingForSecretsIsQuick() {
    let texts = [String(repeating: "Every plot is four metres by three, and the paths between them are shared. ", count: 20_000), String(repeating: "KEY_A_B=", count: 100_000), String(repeating: "a", count: 1_000_000), String(repeating: "-----BEGIN PRIVATE KEY-----\n", count: 20_000),
                 String(repeating: "  \"name\": \"value 12\",\n", count: 30_000), String(repeating: "eyJ.eyJ-", count: 60_000), String(repeating: "x://y:", count: 60_000)]
    for text in texts {
        let took = ContinuousClock().measure { _ = Secrets.find(in: text) }
        #expect(took < .milliseconds(400), "\(text.prefix(12)): \(took)")
    }
}

private func store() -> (ClipStore, NSPasteboard) {
    let pb = Scratch.pasteboard()
    return (ClipStore(directory: Scratch.folder(), pasteboard: pb), pb)
}
/// As another app copies it.
private func copy(_ text: String, _ store: ClipStore, _ pb: NSPasteboard) {
    pb.clearContents()
    pb.setString(text, forType: .string)
    store.poll()
}
private func age(_ store: ClipStore, _ text: String, ago: TimeInterval) {
    var item = ClipItem(kind: .text, text: text)
    item.date = Date().addingTimeInterval(-ago)
    store.insert(item)
}

@Test func aSecretIsCoveredAndGoesEarly() throws {
    let (store, pb) = store(), key = "sk-proj-" + fake(60)
    pb.clearContents()
    pb.setString(key, forType: .string)
    store.poll()
    let item = try #require(store.items.first), end = try #require(item.goesAt)
    #expect(item.secret == "API key" && item.text == key && item.shownText != key && abs(end.timeIntervalSinceNow - 600) < 5)
    // Pasted whole, and what is on the clipboard has nothing to do with how long the clip stays.
    store.copyToPasteboard(item)
    #expect(pb.string(forType: .string) == key)
    // Found by its name, not by what is covered.
    #expect(item.searchableText.contains("API key") && !item.searchableText.contains(key))

    store.secretMinutes = 60
    store.restartSecrets()
    #expect(try abs(#require(store.items[0].goesAt).timeIntervalSinceNow - 3600) < 5)
    store.keepSecret(store.items[0])
    #expect(store.items[0].goesAt == nil && store.items[0].secret != nil)
    // Copied again: still kept.
    pb.clearContents()
    pb.setString(key, forType: .string)
    store.poll()
    #expect(store.items.count == 1 && store.items[0].goesAt == nil)
    store.isNoSecret(store.items[0])
    pb.clearContents()
    pb.setString(key, forType: .string)
    store.poll()
    #expect(store.items[0].secret == nil && store.items[0].shownText == key)
}

@Test func onlyASecretWhoseTimeIsUpGoes() {
    let (store, pb) = store(), board = store.createPinboard(name: "Work", colorIndex: 1), key = { (n: Int) in "ghp_" + fake(36) + "\(n)" }
    for n in 1...4 { copy(key(n), store, pb) }
    copy("words", store, pb)
    let clip = { (n: Int) in store.items.first { $0.text == key(n) } }
    store.setPinboard(clip(1)!, board)
    store.addToStack(clip(2)!)
    store.keepSecret(clip(3)!)
    // As if their time were up.
    store.endSecrets()
    store.holdsStill = { true }
    store.poll()
    #expect(store.items.count == 5)
    store.holdsStill = { false }
    store.tidyNow()
    #expect(clip(1) != nil && clip(2) != nil && clip(3) != nil && clip(4) == nil && store.items.count == 4)
    // The clipboard is as it was.
    #expect(pb.string(forType: .string) == "words")
    store.removeFromStack(clip(2)!)
    store.tidyNow()
    #expect(clip(2) == nil)
    // Turned off, nothing is covered or goes early any more.
    copy(key(5), store, pb)
    store.hidesSecrets = false
    #expect(store.items.allSatisfy { $0.secret == nil && $0.goesAt == nil })
    store.addText(key(6))
    #expect(clip(6)?.secret == nil)
}

@Test func aLongTextWithAKeyIsCoveredButStays() {
    let (store, pb) = store()
    copy(String(repeating: "A long page of notes. ", count: 600) + "ghp_" + fake(36), store, pb)
    #expect(store.items[0].secret != nil && store.items[0].goesAt == nil)
    // Changed so that there's none left.
    store.updateText(store.items[0], "nothing here")
    #expect(store.items[0].secret == nil)
}

@Test func clipsGoAfterTenMinutesWithoutANewCopy() {
    let (store, _) = store()
    age(store, "old", ago: 700)
    age(store, "new", ago: 60)
    #expect(store.losing(limit: 10, minutes: 10) == 1 && store.losing(limit: 1, minutes: 0) == 1 && store.losing(limit: 10, minutes: 60) == 0)
    store.retentionMinutes = 10
    #expect(store.items.map(\.text) == ["new"])
    store.age(by: 600)
    store.tidyNow()
    #expect(store.items.isEmpty)
}

@Test func whatTheUserWroteOrNamedStays() {
    let (store, pb) = store(), key = "ghp_" + fake(36)
    store.addText("Password: Lemon#2026", title: "Wi-Fi at the stand")
    #expect(store.items[0].secret == "Password" && store.items[0].goesAt == nil)
    // Named after it was copied, and copied once more.
    copy(key, store, pb)
    #expect(store.items[0].goesAt != nil)
    store.setTitle(store.items[0], "For the map")
    copy(key, store, pb)
    #expect(store.items[0].title == "For the map" && store.items[0].secret == "API key" && store.items[0].goesAt == nil)
    // Changed here by hand.
    copy("just words", store, pb)
    store.updateText(store.items[0], "DB_PASSWORD=made-up-sour")
    #expect(store.items[0].secret == "Password" && store.items[0].goesAt == nil)
}

/// It was put off by another "1 day" at each launch, and never went.
@Test func aRestartDoesntPutOffWhenASecretGoes() throws {
    let folder = Scratch.folder(), pb = Scratch.pasteboard(), store = ClipStore(directory: folder, pasteboard: pb)
    store.secretMinutes = 1440
    copy("ghp_" + fake(36), store, pb)
    let end = try #require(store.items[0].goesAt)
    store.flush()
    let again = ClipStore(directory: folder, pasteboard: Scratch.pasteboard())
    again.secretMinutes = 1440
    #expect(try abs(#require(again.items[0].goesAt).timeIntervalSince(end)) < 0.01)
}

@Test func whatWaitsOnTheStackIsntDeleted() {
    let (store, _) = store()
    store.historyLimit = 10
    store.stackMode = true
    for n in 1...12 { store.addText("step \(n)") }
    #expect(store.stackItems.map(\.text) == (1...12).map { "step \($0)" } && store.losing(limit: 10, minutes: 10) == 0)
    store.age(by: 3600)
    store.retentionMinutes = 10
    #expect(store.stackItems.count == 12)
    store.stackMode = false
    store.tidyNow()
    #expect(store.items.isEmpty)
}
