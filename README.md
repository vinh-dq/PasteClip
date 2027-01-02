# PasteClip

<img src="docs/icon.png" width="128" align="right" alt="PasteClip icon">

A free, open-source clipboard manager for macOS, written in Swift (AppKit + SwiftUI).

PasteClip keeps everything you copy (text, links, images, files, colours) and brings it back with
one shortcut: press **⌃V**, pick a card, and it is pasted into the app you were using.

## Highlights

### Your clipboard history, one shortcut away
Press **⌃V**: every recent clip is there as a card, and the chosen one stands beside them, ready to
read, change, translate or ask AI about. Arrow through them, Space to look closer, ⌘F to search,
Return to paste.

<img src="docs/media/shelf.svg" width="760" alt="Animation: the shelf opens over a mail window, the frame shows the chosen clip and grows with Space, a search finds a clip and Return pastes it">

### Ask AI about anything you copied
Press **A** on a clip and the answer appears right there, or **⌃Space** on text selected in any app, or
on nothing for a new chat. Ask about a
screenshot, a PDF or a spreadsheet, get tables and code that paste cleanly, and go on with it later:
chats are kept on your Mac, searchable, and pinned if you like. It runs on Apple Intelligence, or
with your own key for Gemini, Claude, OpenAI and others, or with any service or local model that is
compatible with OpenAI's API.

<img src="docs/media/ask-ai.svg" width="760" alt="Animation: A opens the list of what can be asked about a screenshot of a chart, a question is typed, the answer appears in its place and Return pastes it into a note">

### Translate what you select
Select text in any app and press **⌥Space**: the translation appears by the pointer. Number keys
switch the language, Return copies it, ⌘Return pastes it in place of the selection. Google and
Bing work without a key, Apple's translation runs on your Mac, and DeepL, Microsoft and AI models
work with your own API key.

<img src="docs/media/translate-text.svg" width="760" alt="Animation: a Japanese message is translated into English, then Vietnamese, and put in its place">

### Translate the text in an image, in place
Press **⇧⌘1**, drag over anything on screen and press **T**, like a camera translator: the translation is drawn
where the text was, over the same background. Point at any line to see the original; click it to
copy. T switches between the translation and the original.

<img src="docs/media/translate-image.svg" width="760" alt="Animation: a Japanese cafe menu turns into English in place, and pointing at a line shows the original">

### Capture, mark up, ask
**⇧⌘1** captures an area of the screen; a card in the corner offers Copy Text, Edit, Float, Translate and Ask AI.
The editor has arrows, boxes, text, highlighter, numbered steps, pixelate, spotlight and crop, each on one key.

<img src="docs/media/screenshot.svg" width="760" alt="Animation: an area is captured, the card offers what to do with it, and a box, an arrow and a numbered step are drawn">

### Copy text from the screen, paste several things in order
**⇧⌘1**, a drag and **C** copy the text in any area of the screen, read on your Mac. The paste stack (**⌃⇧C**)
collects what you copy, and **⌃⇧V** pastes it back one by one, in the same order.

<table>
<tr>
<td width="50%"><img src="docs/media/screen-text.svg" alt="Animation: a drag over a slide copies three lines of its text"></td>
<td width="50%"><img src="docs/media/paste-stack.svg" alt="Animation: three clips fill the three fields of a form, one after the other"></td>
</tr>
</table>

### Keep an image in view, and copy its text
**⌃F** floats an image above every window: for a reference, a spec or a colour palette while you
work. Zoom or fade it. Its text can be selected with the pointer and copied (⌘C), read the same way translation reads it.

<img src="docs/media/float.svg" width="760" alt="Animation: a poster floats over a window, is made fainter, and a line of its text is selected and copied">

### Timers above the Dock
**⌥⌘T** adds a task: its minutes, a name, Return. Its ring goes from green to yellow to red, and glows
when the time is up until you click it, for five more minutes or Done.

<img src="docs/media/timers.svg" width="760" alt="Animation: a task of 25 minutes is added, its ring runs down from green to red, then glows">

### Notes on the edge of your screen
A slim bar on the right edge of the screen holds your notes. Rest the pointer on it and it opens
into one tab per note; point at a tab to peek at the note, click it to write. Type **/** on an empty
line for a title, checklist, list, quote or highlight, or select text for a bar of formats. Notes are
plain Markdown with the marks out of the way, links open with ⌘-click, and a text clip in the shelf
becomes a note with right-click, Save as Note. ⌥⌘N starts a new note from any app.

<img src="docs/media/notes.svg" width="760" alt="Animation: the notes bar opens into tabs, a note is previewed, opened and formatted with the slash menu">

The animations are drawings of the app with sample content; nothing in them comes from a real clipboard.

## Install

1. Download **`PasteClip-<version>.dmg`** from the [latest release](https://github.com/classmethod-dn-labs/cmdn-tool-pasteclip/releases/latest).
2. Open it and drag **PasteClip** into **Applications**.
3. Open PasteClip from Applications. It runs in the menu bar (there is no Dock icon).

Requires macOS 15 Sequoia or later, on Apple silicon or Intel.

### First launch

PasteClip is not notarized by Apple yet, so macOS blocks the first launch: open the app once
and close the warning, then go to **System Settings → Privacy & Security**, scroll down and
click **Open Anyway**.

Or, from Terminal: `xattr -dr com.apple.quarantine /Applications/PasteClip.app`

### Permissions

The first time it opens, PasteClip shows what macOS has to allow, and **Turn On All** goes through
it in one go. Everything is optional:

- **Accessibility**: pastes straight into other apps. Without it, clips are copied and you press ⌘V.
- **Notifications**: tells you when a timer ends.
- **Screen Recording**: screenshots and text from the screen. macOS needs PasteClip to reopen after it.

Skipped one? PasteClip offers it when you need it, or open **Settings → General → Permissions**.

### Update and uninstall

- **Update:** **Settings → General → Updates → Check for Updates**, then **Update**: PasteClip replaces
  itself and opens again. Or download the new `.dmg` or `.zip` and pick it with **Choose File…**. Your
  history, pinboards and settings are kept. PasteClip never looks for updates by itself.
- **Uninstall:** quit PasteClip, move it to the Trash, and delete
  `~/Library/Application Support/PasteClip` to remove your history.

## All features

### Clipboard history

- **History** of text, formatted text (RTF/HTML), links, colours, images and files, with the app each clip came from
- **Shelf**: ⌃V slides in a panel from the bottom (or top) of the screen: your clips as cards in rows, day by day, and beside them a frame with the chosen one. Drag its top edge to make it taller and see more clips; double-click the edge to go back.
- **One frame, two sizes**: the frame shows the clip with Paste, Copy and Edit always in the same place. Space makes it larger, over the cards: a long text to read through, a page-long screenshot as wide as it was, a picture whole or as close as you like (pinch, ⌘ scroll or ⌘+ ⌘−; a click for its own size, drag to move). Files through Quick Look
- **Search** across text, titles, file paths, source apps and text found in images (Vision), with or without accents (`da nang` finds Đà Nẵng), plus filters by type, app and date
- **Undo a deletion**: ⌘Z in the shelf brings back the clips you just deleted, for 5 minutes
- **Pinboards**: named, coloured collections for clips you want to keep
- **Paste stack**: copy several things, then paste them one by one in the same order
- **Change a clip where it is**: ⌘E edits its text in the frame, ⌘R (or a click on the name) names it, ⌘N writes a new one. Esc saves an edit everywhere, ⌥Esc discards it
- **Everything else in one menu**: … in the frame, or a right click on any card: plain text, float, note, stack, pin, delete
- **Direct paste** into the current app, or paste as plain text (needs Accessibility permission)

### AI

- **Ask AI about a clip**: press A in the shelf and pick by number, or type what you want. Summarize, translate, rewrite, fix grammar, explain, key points or a reply for text; read the text (tables stay tables), describe, explain or alt text for a picture; several clips together can be merged or compared. Key points end with what there is to do, if anything. The answer takes the clip's place in the frame, Return pastes it, and **Both** puts it beside the original; for a picture, pointing at a line shows where it is. Ask on, or have it shorter, right there; **Chat** goes on in the AI window with everything said so far. Answers stay with their clip (✦ on the card) until PasteClip quits, and in the list of chats after that
- **Chat about anything**: press ⌃Space with nothing selected, or Ask AI in the shelf (the same shortcut) or the menu bar. Paste a picture or a text with ⌘V, drop a card or a file (PDF, Word, Excel, PowerPoint, text), or pick a recent clip, and ask. Answers take the form the question needs: a plain sentence for a yes or no, numbered steps for a how-to, the cause and the fix for an error, points and tables for more; links can be clicked, and all of it pastes cleanly. Earlier chats are listed beside it (⌃⌘S hides or shows the list, and it stays that way), kept on your Mac to go on with later: a month after you last used them unless you choose otherwise, and pinned ones for good (can be turned off); ⌘F searches them. Type / for your saved prompts, make the words larger or smaller with ⌘+ and ⌘− (⌘0 for the standard size), and pick Fast or Thorough under the name of the AI
- **In any app**: select text and press ⌃Space. **Ask** opens an answer in a window: summarize, explain, translate, key points with what there is to do, a reply, a table, or your own question
- **Change text where it is**: press ⌃Space once more (or Tab) for **Edit**: fix the spelling, rewrite, make it shorter or more natural, write it in your own style, or translate it, and the result takes the place of what you selected. ⌘Z brings the old text back. Text that can't be changed, such as a web page, shows the result to copy instead
- **About you**: say once who you are, and pick how you like your answers: Short or In depth, Plain words, Examples, Be frank (says when you're wrong instead of agreeing), Say how sure (tells facts from guesses), Ask me first (one question when yours could mean different things), Fewer lists, or your own words. How you write goes there too, as a description or two or three messages you wrote: My style and replies follow it. Kept on your Mac and sent only with a question to the service that answers; off for one chat in the menu under the name of the AI, or for all in Settings → AI. The model on this Mac isn't told, as it answers worse with it
- **Number keys** start every action, shown beside it
- **My prompts**: save the prompts you use often and run them with one click or a number key. Two are there to start with: Meeting notes and Check my message
- **Ask about a link**: paste one in the chat, or press A on a link in the shelf, and PasteClip reads the page: summarize it, get its key points, or ask anything about it. Pages drawn by scripts are opened in a hidden browser without your cookies or accounts. A page that needs signing in or can't be read says so rather than being guessed at.
- **Change a question** you already asked: the pencil beside it, or ⌘E for the last one. The text it was about can be changed in the same box, without touching the clip. The new answer replaces what followed; ⌘Z brings it back.
- **What fits comes first**: an error offers Find the cause (what went wrong, how to fix it, how to check), a message Reply, data Table, a long text Summarize, another language Translate. On text selected in an app Return does it, and on a card it is the first button beside the field; every other button keeps its place and its number. It's told on your Mac, before anything is sent
- **Ask about one part**: select words in an answer and press Ask about this.
- **You choose who answers**: with your own key for OpenAI, Claude, Gemini, DeepSeek, Grok, Qwen, Kimi or GLM, that service answers; **Other…** in Settings → AI → Add Service takes any service, or a model running on your Mac, that is compatible with OpenAI's API: give its address, model and, if it needs one, key. When a service is busy or out of requests, another one you've agreed to answers at once, and the window says so (**If it fails, use**); without one, Apple Intelligence does, free, private and offline (macOS 26; pictures from macOS 27). PasteClip asks before the first clip goes to a service, always shows who answers (click the name to pick another), and can be kept to this Mac only or turned off in Settings → AI

### Translation

- **Translate**: ⌥Space translates the selected text (or the clipboard) in a small panel by the pointer. It picks the language for you: Vietnamese text into English, anything else into Vietnamese; 1–4 switch between Vietnamese, English, Japanese and Chinese. Click the text (or press E) to edit it in place: the translation follows as you type. R translates the translation back. Return copies, ⌘Return pastes the translation back into the app. The field at the bottom asks AI to make it more natural or shorter, to explain it, to lay it out as a table, or for anything else you type; earlier versions are a click away, and Paste takes the one you see. What you ask there is kept as a chat, and **Chat** (or ⌃Space) goes on with it in the AI window. Pin the panel to keep it on screen. With the shelf open, ⌥Space translates the selected clips instead. Uses Google Translate or Bing Translator (free, no key; one steps in when the other is busy) or Apple's on-device translation; Google Cloud, DeepL and Microsoft, and the AI models of OpenAI, Claude, Gemini, DeepSeek and Grok, work with your own API key (the model can be chosen). Sentences broken over several lines (from a PDF or an e-mail) are put back together first, lists and paragraphs keep their layout, and with Apple's service a text in several languages is translated line by line, each from its own language
- **Translate images**: the translation drawn where the text is, like a camera translator: the original letters are taken out while the photo or gradient behind them stays, turned text stays turned, vertical Chinese and Japanese are read and written in columns, and codes, IDs and logos are left alone. On macOS 26 Vision's layout keeps columns and table cells apart. With an AI service (your own key) the model sees the picture itself, so misread letters are put right and short labels are translated for where they stand, and the translation appears as it is written; Automatic uses your AI key, then Google, then Apple's translation when you're offline; pick one yourself in Settings → Translation or with the arrow beside Translate (This Mac sends nothing anywhere). Point at any text on the translated image to see what was read there, translated or not; click it to copy that text. ⇧⌘2 does it for an area of the screen, in place; ⌥Space for images in the shelf; T on a floating image. The translated image is saved as a clip (can be turned off in Settings → Translation)

### Images and the screen

- **Screenshots**: ⇧⌘1 opens PasteClip's own picker: drag an area, or switch with the bar at the top (click, or press 1, 2, 3; Space goes on to the next; drag it away from what you want to capture) to a **scrolling capture** (drag a region, scroll it yourself, Space to finish; the frames are joined into one tall image) or a window or popup. Everything on screen is in the picture as it was when you pressed the shortcut: open menus and popups of any app, and PasteClip's own shelf, timers and notes. The result is an image clip, copied; a card in the corner then offers Edit (E), Float (P) and Translate (T); any other key closes it and goes on to the app you're typing in
- **Mark up images**: ⌘E on an image clip opens an editor with arrows, boxes, text, highlighter, numbers, pixelate, spotlight (dims everything outside the boxes you draw, as many as you like) and crop, each on one key. Esc saves the result as a new clip
- **Float images**: ⌃F keeps an image above every window. Its text can be selected (drag; double click a word, triple click a row, ⌘A all) and copied (⌘C), read the same way translation reads it, so Vietnamese, English and Japanese in one sentence copy right. Scroll up or down to make it clearer or fainter, pinch to zoom
- **Copy text from the screen**: ⇧⌘1, pick an area, press C, and its text is copied. Do it often? Give it a shortcut of its own in Settings → Shortcuts. English, Vietnamese, Japanese and Chinese by default; more languages in Settings → Capture. Read on your Mac with Vision (needs Screen Recording permission)

### Timer

- **Timers above the Dock**: a small "+" at the bottom left of the screen adds a task (⌥⌘T): a length, a name, Return. Each running task has its own ring with the minutes left; point at it for its full name (up to three lines) and when it ends, click it to open its pill. A running ring is a thick arc, green, then yellow, then red as its time runs out. A task that runs out gets a full red ring with a glow that breathes until you click it. Drag the minutes (or the handle) to set the length, up to 24 hours: the pill stretches like clay and the trackpad ticks per minute. Click the end time to type one (16:30). When a task ends you get a sound and a notification, with Snooze and Done on the widget. Done and cancelled tasks are listed in the first tab of the notes bar: point to peek, click to open the list and delete lines. Drag the "+" or a ring to put the widget anywhere, on any screen; it folds back to the rings when you click in another app. The widget shows at most 8 rings by default (4–10); the rest are counted in a "+N" chip and take a ring's place as others finish; point at the chip to list them (click to keep it open, click a row to open it). Rings are kept in the order added, or sorted by time left. Rings can also stack in a vertical column (Settings → Timer → Layout): it stands on the "+" in the lower half of the screen and hangs from it in the upper half; the pill and the tooltip open beside the ring. Settings → Timer (size, how many, order, layout, look: dark by default, light or as the system, Timer tab colour, position, sound, shortcut)

### Notes

- **Notes on the screen edge**: a slim bar with a coloured pill per note sits on the right edge of the screen. Rest the pointer on it and it opens into one tab per note; point at a tab to peek at the note, click to write. Drag a tab to reorder your notes; right-click one to pin, colour, copy, archive or delete it. Not while you scroll or drag
- **Writing**: plain Markdown that is styled as you type, with the marks out of the way (bold, italic, strikethrough, highlight, code, headings, lists, quotes, tasks you tick with a click); Type `/` on an empty line for a format menu (title, checklist, list, quote, highlight, code), or select text for a bar of formats; Return continues a list, Tab and ⇧Tab indent and outdent; drag a line by the grip in its left margin, or by its bullet or checkbox, to reorder it (its sub-items go along, Esc cancels, ⌘Z undoes); find, undo, font and size, eight colours on tinted Liquid Glass. Links open with ⌘-click. Notes save as you type; pin one to keep it on screen, archive or delete it (with Undo)
- **Save as Note**: right-click a text clip in the shelf. ⌥⌘N a new note, ⌥⌘A all notes, ⌥⌘L archived notes (changeable). Notes live in an encrypted file on this Mac; import and export in Settings → Notes

### Privacy and settings

- **Only what you need**: Settings → Features has a switch for each part of the app: paste stack, capture, floating images, AI, translation, timers, notes. Off, its buttons, menu items and shortcuts go away; nothing you made is deleted
- **Settings that show what they do**: the shelf, screenshots, translation, timers and notes each open with a short looping picture of the feature that follows your settings and shortcuts, and short choices sit side by side instead of in menus
- **Privacy**: skips clips that password managers mark as private, and anything copied in apps you exclude. Links in a copied text open only web pages, e-mail and phone numbers
- **Encrypted**: clips, pinboards, AI chats, notes and timers are files on this Mac, in `~/Library/Application Support/PasteClip`, encrypted for this Mac (AES-256). A copy of them or a backup can't simply be read; on another Mac they can't be opened, so export your notes before you move. It doesn't stop a program made to attack PasteClip that already runs under your account
- **Pause saving**: **⌃⇧P**, the pause button in the shelf or the menu bar stops PasteClip from keeping what you copy, at once; the same again goes on. You copy and paste as always meanwhile, screenshots and translations too, and nothing of it is caught up on later. A notice under the menu bar icon lets you pick 15 minutes, 1 hour or until you resume; the icon shows two bars while it lasts, also after a restart. Clips you already have stay, and chats with AI are kept as usual
- **Keys and passwords**: API keys, tokens, private keys, `.env` values and passwords in links are recognised on this Mac, covered in the shelf and deleted from it after 10 minutes (or an hour, a day, like others). They paste in full; ⌘J shows them, ⌘K keeps them, and in the shelf AI and translation get them only if you say so. A password standing alone looks like any word and isn't recognised
- **Light or dark**: the sun / moon button at the top right of the shelf switches PasteClip between light and dark; Settings → General → Appearance goes back to following the system
- **Settings**: paste into the front app or only copy, always plain text, how long and how many clips are kept (10 minutes to a month, 10 to 5,000), translation (languages and their order, service, API keys), privacy options (screen sharing, link previews (off unless you turn them on), passwords, temporary clips, ignored apps), shortcuts, sounds, launch at login

See [docs/SPEC.md](docs/SPEC.md) for the full functional spec.

## Build from source

Only Command Line Tools are needed (Xcode is not required):

```sh
./scripts/bundle.sh          # creates build/PasteClip.app
open build/PasteClip.app
./scripts/test.sh            # run the tests
./scripts/release.sh         # universal build, packaged as dist/PasteClip-<version>.dmg and .zip
```

The version comes from `CFBundleShortVersionString` in `Resources/Info.plist`. The app icon is
drawn by `swift scripts/make-icon.swift`, which writes `Resources/AppIcon.icns`.

Run `./scripts/make-signing-cert.sh` once before building. It creates a self-signed
"PasteClip Local Signing" certificate in your login keychain, and `bundle.sh` signs with it, so
every build has the same identity and macOS keeps the Accessibility permission. Without it the
app is signed ad hoc, macOS treats each rebuild as a new app, and asks for permission again
(`tccutil reset Accessibility io.github.cmdn-vinhdang.pasteclip` clears the stale entries).

## Global shortcuts

All of them can be changed or removed in Settings → Shortcuts. They come before the app in front's own
shortcuts, so change any that get in the way.

| Key | Action |
|---|---|
| ⌃V | Open or close the shelf |
| ⌃⇧C | Start or stop the paste stack |
| ⌃⇧V | Paste the next clip from the stack |
| ⌃⇧P | Pause or resume saving what you copy |
| ⇧⌘1 | Screenshot: 1 an area, 2 a scrolling capture (scroll by hand, Space to finish), 3 a window; Space goes from one to the next; saved as a clip and copied; a card in the corner offers Copy Text C, Edit E, Float P, Translate T, Ask AI A (Settings → Capture can instead always copy, edit or float) |
| ⇧⌘2 | Translate an area of the screen in one step: the translation floats over it, where the text was (not set on a new install; use ⇧⌘1, then T) |
| ⌥&#96; | Copy text from an area of the screen in one step (not set on a new install; use ⇧⌘1, then C) |
| ⌃F | Float the latest image (with the shelf open: the selected images) |
| ⌥⌘N / ⌥⌘A / ⌥⌘L | New note / all notes / archived notes |
| ⌃Space | Ask AI about the selected text, or open a new chat when nothing is selected (with the shelf open: the selected clips) |
| ⌃Space twice | Change the selected text where it is: 1–9 pick what to do, Return does the last one again. Settings → Shortcuts can give it a key of its own |
| ⌥Space | Translate the selected text, or the clipboard: text opens the translation panel, an image is translated where its text is |

⌃Space, which asks AI, is also macOS's shortcut for switching input sources. If that one is turned on
(System Settings → Keyboard → Keyboard Shortcuts → Input Sources), macOS takes the key first:
turn it off there or pick another shortcut. Settings shows a warning next to any shortcut macOS uses.

## In a translation

| Key | Action |
|---|---|
| 1…9 / ← → | Translate into another language (⌘1…⌘9 while editing) |
| E / Tab / click the text | Edit the text; it's translated again as you type. Esc finishes editing; Revert brings back the text as it came |
| R | Translate the translation back, into the language the text was in |
| ↑ ↓ | Switch to the previous / next translation service |
| ⌘C / Return | Copy the translation and keep it as a clip |
| ⌘Return | Paste it into the app you were using, replacing the selection |
| ⌘O | Show or hide the text being translated |
| ⌘I | Show on Image: the image floated with the translation where its text was (when translating an image) |
| A | Ask AI: change the translation, or ask anything. Esc or ■ stops an answer |
| ⌃Space | Go on in the AI window, with the translation and all that was asked about it |
| ⌘+ / ⌘− / ⌘0 | Larger or smaller words, the same as in the AI window |
| ⌘P | Pin: the panel stays after pasting and when you click elsewhere |
| Esc / click outside | Close (while editing or asking AI, Esc first leaves that) |

## In the image editor

| Key | Action |
|---|---|
| V R O L A T P H B S N C | Select, rectangle, ellipse, line, arrow, text, pen, highlighter, pixelate, spotlight, number, crop |
| 1…6 / [ ] / F | Colour / size / fill |
| ⇧ while drawing | Square, circle, 45° line |
| ⌫ / arrows | Delete / nudge the selected mark |
| ⌘Z / ⇧⌘Z | Undo / redo |
| ⌘+ ⌘− ⌘0 | Zoom in, out, fit |
| Esc / Return / ⌘S | Save as a new clip and close (in crop: Esc cancels, Return applies) |
| ⌘C / ⌃F | Save, then copy / float it |
| ⌥Esc | Close without saving |

## On a floating image

These work with the pointer over the image, without clicking it first.

| Key | Action |
|---|---|
| Scroll up / down, ↑ ↓ | Clearer / fainter |
| Pinch, ⌘ scroll, ⌘+ ⌘−, − + in the readout | Zoom |
| ⌘0 / double-click | Actual size / fit |
| T / hold Space / ← → or 1…9 | Translate where the text is, or back to the original / peek at the original / into the previous, next or that language |
| A | Ask AI about the image: opens a chat with it, to read its text, translate it, or ask anything |
| E / ⌘C | Edit / copy |
| Esc / ⌘W | Close |

## Shortcuts in the shelf

| Key | Action |
|---|---|
| ← → ↑ ↓ | Select a card |
| ⇧ with an arrow / ⇧-click | Select several cards in a row |
| Drag a card (several picked) | Drags all picked clips into another app or Finder: files by reference (never copied), pictures as files named by date |
| ⌥← ⌥→ (on a clip of several files) | Previous / next file of the clip |
| ⌘-click | Add a card to the selection, or take it out |
| ⌘A | Select every card (when the search is empty; otherwise the search text) |
| Return / double-click | Paste what the frame shows, the clip or an answer, into the app you were using (hold ⇧ for plain text). With several cards selected, Return pastes them together, a line apart; pictures go in all at once |
| ⌘R / click the name in the frame | Name the clip (Return or Esc saves, ⌥Esc cancels, empty removes it) |
| ⌘1…⌘9 | Paste a card quickly (hold ⌘ to see the numbers; hold it a moment longer to see the shelf's keys) |
| Space / ⌘Y | Make the frame larger or smaller; the arrows go on walking (Space works when the search field is empty) |
| Pinch / ⌘ scroll / ⌘+ ⌘− | Zoom the picture in the large frame around the pointer; ⌘0 fits it again, a click goes between fitting and 100%. In the small frame it makes that large first |
| A | Ask AI about the selected clips: then a number, the arrows, or your own words |
| ⌘E | Edit a text clip (Esc or ⌘S saves, ⌥Esc discards), or mark up an image (also a single copied image file) |
| ⌃F | Float the selected images on the screen (configurable) |
| ⌘C | Copy without pasting, and close (several cards: copied together; text selected in the search or the frame is copied as text) |
| ⌘V ⌘X ⌘Z | Edit the search text |
| ⌥Space (the translate shortcut) | Translate the selected clips in the frame: a text, or a picture where its text is |
| ⌘I | Show only images (the Images button), or every type again |
| ? | List every shortcut, as set now (also the ? button in the shelf header) |
| ⌘⌫ | Delete (every selected card) |
| ⌘Z | Bring back what was just deleted (for 5 minutes) |
| ⌘→ / ⌘← or Tab / ⇧Tab | Next / previous pinboard |
| ⌘N | New text item (Esc saves, ⌥Esc discards) |
| ⌘F | Search |
| ⌘, | Settings |
| Esc | One step back: stop an answer, make the frame small, back to the clip, one card, no search, then close |
| Click outside | Close; an edit is saved |

Right-click a card for everything it can do: paste, copy, edit, AI, translate, name, float, note, stack, pin, delete. Right-click a
pinboard tab to edit or delete it. Drag a pinboard tab onto another to reorder the pinboards, and drag cards within a pinboard to arrange them.

## Architecture

```
Sources/
  PasteClipCore/          Library, no UI
    ClipItem.swift        Clip model, kind detection, hex colours
    Pinboard.swift        Pinboard model
    ClipStore.swift       Polls NSPasteboard.changeCount, de-duplicates, limits, stack, pinboards, JSON files
    ClipQuery.swift       Search and filters
    AppSettings.swift     Preferences and shortcut definitions (UserDefaults)
    TextRecognizer.swift  Text in images through Vision, one pass per writing system, merged line by line
    ImageMarkup.swift     Image marks, drawing and saving them; opacity steps of floating images
    ImageTranslation.swift  Lines into paragraphs, and translations drawn where the text was
    Vault.swift           Everything saved, encrypted for this Mac
    Secrets.swift         Keys and passwords in a copied text, told by their looks
    PictureTranslator.swift Translates the text of a picture with a model that sees it
    AIActions.swift       Ready-made AI actions, saved prompts and what models are told
    DocumentText.swift    The text of PDF, Word, Excel and PowerPoint files
    AnswerBlocks.swift    The parts of an answer: words, code, tables
    AnswerSpans.swift     Bold, italic, links and code within a line of it
    AboutYou.swift        Who the user is and how they like their answers
    ClipHint.swift        What a text is most likely wanted for, told on this Mac
    TableReading.swift    Text in pictures with its tables kept
    PageText.swift        The words of a web page, for a question about a link
    HTMLText.swift        What there is to read in a page's source
    AIClient.swift        AI services with the user's key, answers as they're written, conversations
    OtherService.swift    AI services the user sets up by their address
    OnDeviceAI.swift      Apple's model on this Mac
  PasteClipSystem/        Library, OS integration
    HotKey.swift          Global hotkeys through Carbon RegisterEventHotKey
    Paster.swift          Sends ⌘V through CGEvent
  PasteClip/              The app
    main.swift            Entry point; runs as an accessory app (no Dock icon)
    AppDelegate.swift     Menu bar item, hotkeys, wiring
    ShelfPanel.swift      Non-activating NSPanel and keyboard handling
    ShelfView.swift       Toolbar, pinboard tabs, filters, cards
    CardsGrid.swift       The cards in rows under their days: selection, clicks, drag, scrolling
    CardPainter.swift     Paints each card once, away from the main thread
    ClipFrameView.swift   The frame beside them, in both sizes: header, content, field for AI, buttons
    FrameModel.swift      What the frame shows: the chosen clip, and the answer or translation kept with it
    FrameContent.swift    Long text, pictures (whole, as wide, zoomed), files
    FrameZoom.swift       How closely a picture is looked at; pinches, which macOS sends to the app in front
    CardPanel.swift       The panel for text selected in another app: its window, keys and view
    CardPanelModel.swift  What can be asked about it, or about the clips in the frame
    AnswerWindow.swift    The floating window an answer opens in: keys, resizing and view
    AnswerModel.swift     One conversation: the answer, the changes asked for, consent and failures
    AnswerBlocksView.swift  Code and tables in an answer
    AnswerHistory.swift   The chats, and keeping them on disk
    AskedMaterial.swift   What a question was about, over it in the conversation
    AnswerAttachments.swift  Pictures, files and clips sent along with a question
    TranslationTuner.swift  What AI makes of a translation: other versions, answers about it
    Brand.swift           The orange of the fields where AI is asked
    AIColors.swift        The colour that marks AI: symbol, edges, and the moving edge while it answers
    AIAccess.swift        Who can answer, what's kept ready, and the menu to choose
    SelectedText.swift    Reads the text selected in the front app, leaving the clipboard as it was
    CardDrag.swift        Dragging cards out of the shelf, one or several picked (native drag: files by reference, pictures as file promises)
    ClipCard.swift        A card (name, time, the start of the clip, wash of the app's colour), pinboard editor
    PageBrowser.swift     Pages that need a browser to be read (WebKit, never on screen)
    LinkPreviews.swift    Page titles and images for links (LinkPresentation)
    StackPanel.swift      Floating paste stack list
    ScreenTextCapture.swift  Copy text from the screen: system area picker, Vision, confirmation toast
    SettingsWindow.swift  Settings window, its pages and the shortcut recorder
    SettingsKit.swift     Cards, rows, pills and keys Settings pages are made of
    SettingsPreviews.swift  Looping guide pictures in Settings
    ImageEditor.swift     Image editor window: canvas, tools, undo, saving as a new clip
    FloatingImage.swift   Images floated above every window: opacity, zoom, translation
    ImageTranslator.swift Reads, translates and redraws an image with the chosen service
    ViewState.swift       Stand-in for @State (see below)
Tests/
  PasteClipCoreTests/     Capture, rich text, de-dup, limits, pinboards and their order, stack, query
```

How it works: macOS has no notification for clipboard changes, so `ClipStore` checks
`changeCount` every 0.4 seconds. When the shelf is open, the panel is `nonactivatingPanel`, which keeps
the app you were using frontmost. When you choose a clip, PasteClip writes it to the pasteboard,
closes the shelf, waits until you let go of modifier keys, and then sends ⌘V to that app.

### Building without Xcode

With the macOS 27 SDK, SwiftUI's `@State` is a macro whose plugin ships only with Xcode, so
views keep local state in a `ViewState` object through `@StateObject` instead. Likewise,
`swift test` doesn't find the Swift Testing macro plugin from the Command Line Tools on its
own, so `scripts/test.sh` passes its path.

Run `PasteClip --open shelf|card|preview|settings-general|settings-ai|settings-shortcuts` (the binary inside the app, or from
`swift build --show-bin-path`) to jump straight to a screen while working on the UI.

## Third-party

Service logos are drawn from [Lobe Icons](https://github.com/lobehub/lobe-icons) (MIT) and are trademarks of their owners; see [THIRD-PARTY.md](THIRD-PARTY.md).
