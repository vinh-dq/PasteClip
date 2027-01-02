import AppKit
import PasteClipCore

SavedRequests.stop()

// Run as a helper that reads the text in one image, PasteClip quits once it has.
TextReadingProcess.runIfAsked()
TextRecognizer.readElsewhere = TextReadingProcess.read

#if DEBUG
Renders.runIfAsked()
#endif

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
// Kept for as long as the app runs.
let lock = FolderLock(AppDelegate.folder)
if lock == nil {
    AppDelegate.sayAlreadyRunning()
    exit(0)
}
let delegate = AppDelegate()
app.delegate = delegate
// `--appearance dark` or `light` overrides the system's, for checking the look in both.
if let i = CommandLine.arguments.firstIndex(of: "--appearance"), CommandLine.arguments.indices.contains(i + 1) {
    app.appearance = NSAppearance(named: CommandLine.arguments[i + 1] == "dark" ? .darkAqua : .aqua)
}
app.run()
