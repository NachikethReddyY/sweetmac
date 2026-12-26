# Sweetmac

A suite of essential utilities for everyday use on macOS.

## Working together

**Quick Find.** Press **⌃⌥Q** anywhere to open an app, or search copies, notes, captures, dictations, shelved files, timers, to-dos and every action. Return opens a result, or pastes a copy where you were typing. It also does sums and conversions, starts timers (“tea 5 min”) and makes a note or to-do from what you typed. Previews that Clipboard hides are hidden here too. Change the keys, to ⌥Space for one, in **Settings → Quick Find**.

Turn on **Find files on this Mac** there to find files in your home folder by name, using Spotlight’s index, and drag them out of the list. Some folders need Full Disk Access. The last result searches the web with Google, DuckDuckGo or Bing; nothing you type is sent until you choose it.

**App Shortcuts.** In Settings, give an app its own keys to open it or bring it forward from anywhere.

Select text in an app before opening it to act on that text: work out a sum and paste the answer over it, open a link, show a file path in Finder, add a date to Calendar, or send it to a utility. This reads the selection through Accessibility and leaves the clipboard alone, so it finds nothing in apps that don’t share their selection.

**Send To.** Right-click a copy, capture, shelved file, note, dictation or downloaded video, or press **⌘K** in Quick Find, to hand it to another utility that is on, such as a new note, the notch’s to-dos or prompter, Dock Shelf, the screenshot editor or Converter. Text sent to the prompter is added after the script already there.

**While you focus or record.** A screen recording keeps the Mac awake until it ends. Focus can do the same, play a background sound, and quieten Sweetmac’s own alerts; turn these on in Focus settings.

**Next event in the menu bar.** Turn on **Settings → Menu Bar → Count down to the next event** to see its name and the time left, from 10, 30 or 60 minutes before. A **Join** button for Zoom, Meet, Teams and Webex appears in the quick actions panel. A focus session or timer shows first until the event is ten minutes away.

**Hidden menu bar icons.** Turn this on in Settings, hold ⌘ and drag the icons you rarely need left of the line, then click the chevron to show or hide them. They can hide again by themselves after a few seconds, and turning it off brings every icon back. On macOS 27 this uses a newer, less proven method.

## Clipboard history

Build with Xcode installed on macOS 14 or newer.

```sh
./build.sh
open .build/Sweetmac.app
```

Open Sweetmac from Spotlight or click the S in the menu bar for quick actions, including **Open Sweetmac**. The panel is a grid of tiles you can edit in place: drag to reorder, add or remove controls, and resize them. Discover lets you install, disable and remove bundled utilities. Uninstalling a utility leaves its data on disk. Closing the window keeps the menu bar active.

Open Clipboard to search saved items, filter by type or change capture settings. Press **⌘⇧V** to toggle just the shelf above the Dock. Allow pasteboard access if macOS asks. If the shortcut is already registered, right-click the S and choose Show Clipboard.

- **⌘F** searches text, file names, content types, image labels and source apps. Try “links from Safari”, “images with mountains” or “text from Messages today”. Use Tab to complete a suggestion. Return confirms the search and moves focus to the matching cards. Use ← or → to select a result, then Return to use it. Source attribution uses a sender marker when available, otherwise the active app at capture time.
- Apple Vision runs text recognition and image classification on the Mac. Right-click a recognized image to copy its text.
- **← / →** selects cards outside the search field. **Return** copies the selection and attempts to paste into the same focused, editable field. Enable Sweetmac in System Settings → Privacy & Security → Accessibility for automatic paste. If access is missing or the field cannot be confirmed, use **⌘V**. Double-click to copy only.
- Swipe horizontally to browse all saved clips. A blue date card marks each earlier day.
- **⌘-click** toggles individual cards. **Shift-click** or **Shift-← / →** extends a range. **⌘A** selects all matches. Use **⌘C** to copy or **Return** to paste. Text selections are joined with line breaks. Mixed selections depend on destination app support.
- Drag a card into an app that accepts its content. Drag selected cards as a stack. The shelf hides after 140 ms outside its bounds or 700 ms over the cards. Cancel to bring it back. A drop target that asks for image files receives temporary PNG copies scheduled for cleanup after ten minutes.
- Use **+** to create a collection. Drop a clip on a tab to move it. Right-click a tab to rename, recolor, reorder or remove it. Right-click a card to organize or delete it.
- Right-click the menu bar icon to pause, resume, clear history or quit. **Esc** dismisses the shelf.

**Paste recent copies.** Turn on **Cycle recent copies** in Clipboard settings. Hold **⌃⌘** and tap **V** to step through your last eight copies in a small list by the caret (⇧ or the arrows go back), then let go to paste. Esc cancels. It is off at first and needs Accessibility.

### Privacy and limits

Sweetmac saves clips and tabs in `~/.sweet/clipboard` and saves local OCR and search metadata alongside each clip. Updates and ordinary app removal leave this folder in place. The folder is owner-only, without app-level encryption. Use Clear History to delete saved clips. Tab settings also remain in local preferences. Sweetmac keeps unique clips until you delete them or storage runs out. Only 20 recently used payloads are cached, with searchable metadata for older entries. Files are stored as references. Text is captured without formatting. Sweetmac polls every 450 ms, so rapid successive copies may be missed.

Card and drag previews hide likely credentials, phone numbers, verification and redemption codes, and payment card numbers. Images wait for on-device text recognition. Detection can miss secrets or hide ordinary content. Redaction only affects previews. Original data is still stored, searchable and available to the destination app when pasted or dragged.

Sweetmac skips common concealed, transient and autogenerated pasteboard markers. Unmarked secrets can still be captured. Pause before copying sensitive data. Clear History leaves the current macOS clipboard intact.

## Screenshot

Install **Screenshot** in Discover and grant Screen Recording access when macOS asks. Press **⌃⌥4** for an area, **⌃⌥5** for a window, **⌃⌥3** for the main display, **⌃⌥6** for scrolling, **⌃⌥7** for text and QR codes, **⌃⌥8** to start or stop recording, or **⌃⌥9** for Capture History. You can also right-click the menu bar S and choose **Take Screenshot**. Drag to select an area, press Space to select a window, or press Esc to cancel. The Screenshot page also offers main-display capture, a delay, window shadows and pointer inclusion for the main display.

Right after a capture, **⌘C** copies it while you stay in your app. This ends when you click elsewhere, switch apps, close the preview or after 10 seconds, and needs Accessibility access. In the editor, **⌘C** copies the edited image.

Press the shortcut again to cancel a delayed capture. **Scrolling** joins frames while you scroll a selected region. **Text & QR** copies recognized text or a QR payload without adding the selection to History. Drag a floating preview into another app, or click it to annotate. Hover for its buttons and choose what each one does in **Settings → Quick Access buttons**. Save goes to the Desktop unless you pick another folder in Settings. Click any shortcut on the Capture page to change it, or press Delete to remove it.

The editor has crop, arrows (tapered, open, double or curved), lines, rectangles and ovals, freehand, text, numbered steps, highlights, spotlight, a magnifier, pixelate, blur, erase and black boxes, a pixel ruler, and text or QR copy, plus backgrounds with custom presets. Hover a tool for its key. Pinch or **⌘+** and **⌘−** to zoom (**⌘0** actual size, **⌘1** fit), and scroll or space-drag to pan. **Tab** copies the color under the pointer. **Hide Private Text** covers likely emails, numbers and keys, but check the result. **⌘C** or **Return** copies and closes (you can turn closing off in Settings), **Esc** closes, and **⌘Z** and **⇧⌘Z** undo and redo.

**Record** captures a display, window or area with optional system audio, microphone and camera. Recordings open in Studio, with a live preview: trim, split and speed up clips, zoom on your clicks or by hand, set a background, resize and smooth the pointer, and export MP4 or GIF. **Smooth cursor** records without the pointer so Studio can draw it, so the original file has none.

**Optimize** makes a smaller copy of new captures, edited images you save and Studio MP4 exports. Auto keeps the original if it is already smaller. Videos are limited to 1080p. Choose another format, cancel, or revert at any time. Copies last until you quit unless you save or drag them out. Watching Downloads is off by default and never changes the downloaded file.

Original captures stay unencrypted in `~/.sweet/screenshots`, including details you later redact, until you move them to Trash in **History**. Capture History opens as a shelf like Clipboard. Search it by date, type or the words shown in a screenshot. Double-click or press Return to copy, drag captures into any app, press **⌘E** to edit and **⌘⌫** to move them to Trash. Recognized text is kept beside the captures in `.text.json`. Copies may also be saved by Clipboard history if enabled.

## Sky High

Choose **Discover → Sky High → Get**. It needs [Claude Code](https://code.claude.com/docs/en/setup) installed and signed in on this Mac. Press **⌃⌥A** in any app, type a question such as “What does this error mean?” and press Return. Claude answers about the window in front, in a panel that stays while you work. Ask follow-ups in the same panel; the window is read again for each one. **Esc** stops an answer, or closes the panel. Copy an answer, or hand it to another utility with **Send To**. Change the shortcut and the model (Opus, Sonnet or Haiku) on its page. Every question uses your Claude plan.

It only looks. Claude Code runs without tools, connected accounts or your own Claude settings, so it can’t click, type, open files or run commands. Before each conversation Sweetmac checks that Claude Code reports no tools and no servers, and stops it if there are any, before your window is read. Text on the screen is marked as untrusted, but a page could still mislead an answer, so check what matters.

**Drawing and voice.** Claude can point at, circle and number things on the window; it still can’t click. A small character by the pointer shows when it is listening, thinking or speaking. Answers are read aloud by a voice on this Mac, and **Esc** stops at once. Hold the shortcut instead of tapping it to ask by voice: speech is turned into text on this Mac, so it needs Microphone access and an on-device speech engine (Dictation’s model or Apple speech). Each of these has its own switch on the Sky High page.

**What is sent.** Nothing is read until you send a question. Then one picture of that window and its text go to Anthropic through your own Claude Code account. Turn off **Send a picture of the window** to send only text. The text comes from Accessibility, never from password fields. If an app shares little text, as many web-based apps do, it is recognized from the picture on this Mac. The picture shows whatever the window shows. Sweetmac doesn’t save windows, questions or answers, and closing the panel forgets the conversation. An answer you copy is kept by Clipboard like any other copy.

Password managers, Passwords and Keychain Access are blocked from the start and never read. Add your own under **Blocked Apps**. The list goes by app, so a password manager’s web page in a browser isn’t covered. Screen Recording is needed for the picture and Accessibility for the text; with one missing, Claude answers from the other. Only a Claude account signed in to Claude Code works, not an API key.

## Autocomplete

Choose **Discover → Autocomplete → Get** and allow Accessibility. Pause while typing in another app and Apple’s on-device model suggests the next words in grey. **Tab** accepts it all and **→** one word (you can swap them), **Esc** dismisses it, and otherwise those keys behave as usual. It needs macOS 26 with Apple Intelligence. Password fields are never read, terminals and password managers are excluded from the start, and you can add apps or pause it. What you type is not saved or sent. Not every app shares its text or caret position, so some get no suggestions.

## Notes

Choose **Discover → Notes → Get**. Press **⇧⌘N** to open a quick note from another app, and press it again to close the note and go back. Click the shortcut in Notes settings to change it. **⌘N** creates a note and **⌘P** opens the searchable library. **⌘K** searches actions and **⌘F** finds text in the current note. Notes floats across apps and Spaces by default. Close with **⌘W**. Resizing manually locks the size until you choose **Enable Window Auto-Sizing** in Actions. Swipe horizontally with two fingers to switch tabs. The first line supplies the title until you rename the note.

```text
monthly revenue = 10k
expenses = 3.5k
profit = monthly revenue - expenses

1m + 50 cm
1 mil + 43k
10 USD to EUR
```

Click an answer to copy it. Search for **Export** in **⌘K** to save Markdown source, plain text or a PDF. Plain text and PDF include calculated answers when calculations are enabled. Use the formatting menu for Markdown headings, lists and links. Mark a note as a snippet to find it in the library’s Snippets filter. Writing Tools can summarize, proofread or draft a checklist on compatible Macs with Apple Intelligence enabled. Review the output and save it as a separate note.

Notes are stored locally in `~/.sweet/notes/notes.sqlite` without app-level encryption. Standard units and a dated exchange rate table are built in. While Notes is enabled, Sweetmac checks Frankfurter for USD-based reference rates roughly every 12 hours and keeps the last successful table offline. The request contains no note text. Disable automatic refresh in Notes settings if desired.

## Reminders

Choose **Discover → Reminders → Get**. Press **⌃⌥R** to bring up the widget, drag the three bars to set the minutes, choose Task or Reminder with the round icon or the up and down arrows, type and press Return. Click the minutes to type a value up to 999. The widget leaves once the timer is set; turn on **Keep widget on screen** to leave it there, with a countdown ring per timer.

While a timer runs, the menu bar icon becomes a capsule showing the countdown beside the S. Click it for the quick actions panel, and choose **Timers** there to see or add them. Click a timer to delete it. When a timer ends, Sweetmac shows a full-screen alert or a small banner with a sound. Finished and deleted timers appear in History.

Turn on **Sync with Apple Reminders** to get alerts on an iPhone or Apple Watch through iCloud. Timers are saved in `~/.sweet/reminders`. Alerts on this Mac need Sweetmac running; a timer that ended while it was closed or asleep alerts when it returns.

## Focus

Choose **Discover → Focus → Get**. Press **⌃⌥F** to start or pause a session, or use the timer in the quick actions panel. Focus lasts 25 minutes, followed by a 5 minute break, with a 15 minute break after every fourth session. Change these in Focus settings. You can add five minutes, skip a phase or start it over. A running session counts down in the menu bar, ahead of any reminder. When a phase ends, Sweetmac shows a banner or a full-screen alert with a sound. Breaks start on their own unless you turn that off.

Turn on **Blocking** to hide chosen apps and cover chosen websites while a session runs. Websites work in Safari, Chrome, Arc, Brave, Edge, Vivaldi and Opera. macOS asks you to let Sweetmac control each browser so it can read the front tab’s address. This is a nudge rather than a lock: pausing the session lifts it.

**Progress** shows time focused, sessions and your streak for up to a year. History is stored in `~/.sweet/focus`. Sessions need Sweetmac running.

## Converter

Choose the output format before dropping a still image. Screenshot optimization keeps PNG as PNG and JPEG as JPEG; PNG files are reduced to up to 256 colors, and photos stay in full color. Sweetmac supports JPG, PNG, lossless WebP, HEIC and TIFF. Drag an image with Option held or shake the pointer to choose JPG, PNG or WebP from the wheel. Originals stay in place. Animated and multipage files are excluded. The maximum input is 100 megapixels, and WebP dimensions cannot exceed 16,383 pixels per side. Builds use the pinned libwebp Swift package.

Choose **Discover → Converter → Get**. Select a preset and drop one local MOV or MP4 into the window. AVFoundation exports H.264 video and AAC audio when present, with no external installation. The preset preserves aspect ratio. Output size depends on the original. A new file is saved beside the original or in a folder you choose. You can browse other utilities while the export runs. Keep Sweetmac running until it finishes.

With Converter enabled, drag one video in Finder and hold **⌥ Option** or give the pointer a quick side-to-side shake. Keep holding the file, point to a preset on the wheel and release to convert. Release in the center to cancel. Wheel conversions run in the background. Choose **Show in Finder** on the brief completion notice to reveal the result. Turn off **Quick conversion wheel** in Converter to keep ordinary Option-drags unchanged.

**Audio.** Drop an MP3, M4A, WAV, AIFF, FLAC, CAF or other audio file macOS can read, and Converter saves a copy as M4A (AAC), ALAC, WAV, AIFF or FLAC. To save the sound of a video, choose **Audio only** as its preset. Sample rate and channels are kept, except that M4A is limited to stereo at 48 kHz. Title, artist, album and cover carry over to M4A and ALAC only. macOS can’t write MP3, so it isn’t offered.

**Watched folders.** Add a folder and a format on the Converter page, and each new picture that arrives there gets a converted copy beside it. Originals stay. Pictures already in the folder, in folders inside it, or that arrived while Sweetmac was closed are left alone.

## Finder right-click menu

Right-click files or folders in Finder to **Convert with Sweetmac…**, make a **New Text File Here**, **Copy Path**, **Rename with Sweetmac…** (find and replace, or a numbered pattern) or **Send to Notch Shelf** (needs Notch on). They may sit under **Services**. Each has a switch in Settings; to remove one from Finder’s menu, use **Keyboard Shortcuts → Services**.

## Permissions

Open **Permissions** in the sidebar to see and allow everything Sweetmac can use. Screen Recording and Accessibility are needed for Screenshot, Hyper Key and Sky High. Microphone, Camera, Bluetooth, Reminders, Calendars and Full Disk Access are optional. Run `./build.sh --install` to sign with your Apple Development certificate and install to `/Applications`, so permissions carry over between builds.

## Hyper Key

Choose **Discover → Hyper Key → Get** and allow Accessibility. Hold Caps Lock with another key to send ⌃⌥⇧⌘ and that key to any app. You can use a different modifier key, leave out Shift, or make the key act as Control. A quick tap toggles Caps Lock by default and can send Escape, Tab, Return or Delete instead.

Sweetmac maps the chosen key to F18 with the macOS keyboard mapping that `hidutil` uses, and keeps mappings made by other tools. The key returns to normal when Sweetmac quits. If Sweetmac is force quit, reopen it or restart the Mac to restore the key. Key presses are changed in memory and never stored. Password fields block it.

## Clean Keyboard

Choose **Discover → Clean Keyboard → Get** and allow Accessibility. Click **Lock Keyboard**, or **Clean Keys** in the quick actions panel. Typing, shortcuts and media keys do nothing until you hold **Hold to Unlock**, or after two minutes (1 to 10 in settings). Sleeping the Mac also unlocks it. Turn on the black screen to wipe the display too. The pointer keeps working, and the power and Touch ID button can’t be locked.

## Notch

Choose **Discover → Notch → Get**. Closed, the notch shows the artwork of what Music or Spotify is playing, the running Focus or reminder countdown, volume and brightness changes, charging or low battery, and the mark of a working agent. A display without a notch gets a pill at the top while something is happening. Swipe sideways with two fingers on the open Nook or Music page to change tracks. Turn on **Show your calendar** for events. Bluetooth headphones, speakers, keyboards, mice and game controllers are announced as they connect, disconnect or run low, with the battery level where macOS reports it. Choose which activities show under **Notch → Behavior**, and which pages, in what order, under **Widgets**. **Replace the macOS volume and brightness pop-ups** is on from the start and needs Accessibility access. On a screen without a notch, the level shows on Liquid Glass at the top instead.

macOS asks to let Sweetmac control each player. Artwork for Spotify and YouTube is downloaded from the address each gives.

Point at the notch to open it. A bar beneath it chooses the page:

- **Nook:** what’s playing with its controls, CPU and battery graphs, the Focus timer on a ruler you can drag, flick or slide with two fingers, with a trackpad tick for each minute, and your to-dos.
- **Music:** the current track from Spotify, Music or a browser tab, with a scrubber, favorites for Music, and a list of speakers and other players. Right-click for shuffle, the playlist’s next songs and full screen with lyrics.
- **Calendar:** the coming week, **Join** for Zoom, Meet, Teams and Webex links, and the month.
- **Stats:** processor, memory and network with their last half minute, and graphics, chip temperature, disk and battery. Figures turn orange when high and red when heavy. Anything your Mac doesn’t have is left out.
- **Tray:** a shelf for things on the move. Drag files, pictures, text or links onto the notch to park them (it can open as a drag comes near), drag them out later, or click a picture to save a JPEG, PNG, TIFF or PDF copy beside it. Removing a file from the tray leaves the file where it is.
- **Prompter:** paste or write a script and read it as it scrolls below the camera, with a countdown, speed and text size. The lock keeps the notch open.
- **Agents:** what Claude Code and Codex are doing: the latest steps, the command running now or what the agent last said. While one works, its mark sits beside the notch, and a banner appears when it finishes. Sweetmac only reads the logs those tools keep in `~/.claude/projects` and `~/.codex/sessions`; it changes nothing in either, sends nothing anywhere, and cannot approve or stop an agent.

## Dictation

Choose **Discover → Dictation → Get**. Hold **fn/🌐**, speak and let go, or press it twice to talk hands-free. Set **Press 🌐 key to → Do Nothing** in Keyboard settings. Speech is recognized on your Mac (Parakeet, or Apple speech on macOS 26), tidied by S1-mini and Apple Intelligence when they are there, styled for the app in front and typed where you are. ⌃⌥⇧E edits the selected text by voice, ⌃⌥⇧Z pastes the last dictation and ⌃⌥⇧M changes microphone. The first use needs Microphone and Accessibility access and downloads the speech model (about 470 MB).

The cleanup model’s version is refused, and basic rules used instead, if it invents or drops text, changes a number, or adds or loses a “not”. Transcription happens while you record, in the pauses, including with steady background noise.

Dictation came from Ultra Mac, the author’s other app. The first time it is switched on it copies Ultra Mac’s dictation settings and downloaded cleanup model, if they are there. Don’t run both on the same key.

## Window Snap

Choose **Discover → Window Snap → Get** and allow Accessibility. Hold **Right Option**, move the pointer toward an edge or corner and let go to place the front window there. Click while holding to maximize or center. With the key held, arrows give halves (press again for two thirds, then one third), **U I J K** quarters, **D F G** thirds, **Return** maximizes, **M** almost maximizes, **C** centers, **Z** puts the window back and **Esc** cancels. Change the trigger key, spacing, dial and preview in its settings. Some apps limit how small or large their windows can be.

Drag a window to a side for a half, to a corner for a quarter, to the top to fill the screen or to the bottom for thirds. Swipe two fingers on a title bar: left or right for halves, up to fill, down to put it back. macOS may show its own tiling outline as you drag; the window goes where Sweetmac puts it.

Choose keys for **Drag from anywhere in a window** to move a window without reaching for its title bar: hold them and drag. Add **⇧** to resize from the nearest corner. It is off at first, since apps no longer see clicks made with those keys.

Every action also has a shortcut, which you can change in its settings. These follow Rectangle’s, except center third, since ⌃⌥F is Focus’s.

| Keys | |
| --- | --- |
| ⌃⌥← → ↑ ↓ | Halves; press again for two thirds, then one third |
| ⌃⌥U I J K | Quarters |
| ⌃⌥D, ⌃⌥⇧F, ⌃⌥G | First, center and last third |
| ⌃⌥E, ⌃⌥T | Left and right two thirds |
| ⌃⌥↩, ⌃⌥C, ⌃⌥⌫ | Maximize, center, put back |
| ⌃⌥⇧↑ | Maximize height |
| ⌃⌥− = | Smaller and larger |
| ⌃⌥⌘← → | Previous and next display |

You can also set extra space at the screen edges and add sizes of your own, each with its shortcut. While desktop tiling is on, the arrows and −/= belong to it.

**Window switcher.** Hold **⌥** and press **Tab** to see every window on every desktop, most recent app first. Choosing a window on another desktop takes you to that desktop and leaves the one you were on as it was. Tab, ⇧Tab and the arrows move, letting go chooses and Escape cancels. It can take over ⌘Tab too, from the Window Snap page. It needs Accessibility; pictures need Screen Recording.

## Float

Choose **Discover → Float → Get** and allow Screen Recording. Press **⌃⌥P** to float the front window above everything, and again to close it. **⌃⌥⇧P** lets you drag over just a part. Drag a picture to move it and its edges to resize. Double-click it to go to its window. Pinch or ⌘-scroll to zoom, scroll to move around and press **0** for the whole window. **Space** pauses, **⌫** closes and **D** plays a sound once the window has been still for 10 seconds and again when it changes. Right-click for the frame rate. Turn on click-through to let a picture fade under the pointer.

There are two ways to watch besides a window:

- **Video** (**⌃⌥V**) floats only the video in the front window, or in the app that is playing. Sweetmac finds it by what moves, so it has to be playing; if nothing is found you can drag over it. Point at the picture for play and pause, or press **Space**.
- **Screen** (**⌃⌥S**) floats a live view of a whole display, pointer included. With two displays it is the one the pointer isn’t on. Sweetmac’s own windows are left out so the picture never shows itself.

A video picture is a view of part of its window: switching tabs, or resizing the window, changes what it shows. Press the shortcut to close it, and again to find the video afresh.

Pictures are live views and are never saved. Some apps stop drawing while hidden or minimized, which freezes their picture.

## Orbit

Choose **Discover → Orbit → Get**. Press **⌃⌥O**, or shake the pointer while dragging files, and your destinations appear around it. Click one (or press **1–9**) to open it. Drop files on a folder to move them there, holding **⌥** to copy; on an app to open them; on a script or a Shortcut to run it with them; or on AirDrop or the Trash. **⌘-click** a destination to paste the clipboard into it. Moves, copies and pastes into a folder can be undone from the notice that follows, and nothing is ever written over.

Drop files in the middle to hold them, then drag them all out together. The hold keeps references and survives a restart. Pin up to 12 folders, apps, files, scripts and Shortcuts in its settings, where you can also reorder them, choose icons, a matte or glass style, the size and how readily a shake counts. Pasting text or a picture into an app needs Accessibility.

## App Ring

Choose **Discover → App Ring → Get**. Press **⌃⌥W** and your open apps appear in a ring around the pointer. Point toward one and let go to switch to it; the pointer doesn’t have to reach it. A quick tap leaves the ring open, so you can click an app, use the arrow keys, or type: a letter leaves only the apps that start with it, and when one is left it opens. The middle or Escape cancels.

In its settings you can also open it with a mouse button, which needs Accessibility and keeps that button’s clicks from other apps, and choose whether to hold or press, a ring or a list, the size, the animation and its speed. Apps go by how often you switch to them, or by name. Set an app to **Always** to keep it first and open it from the ring, or to **Never** to leave it out. With more than 16 apps a second ring appears around the first.

## Video Downloader

Choose **Discover → Video Downloader → Get**. [yt-dlp](https://github.com/yt-dlp/yt-dlp) comes inside the app. Paste a link to see its thumbnail and title, pick **Best**, **1080p**, **720p** or **Audio only** and press **Download**. YouTube and the other sites [yt-dlp](https://github.com/yt-dlp/yt-dlp) knows work. With a YouTube link copied, **Get Video** in the menu panel starts it at once. Full resolution needs `ffmpeg`, and YouTube needs `deno` or `node`; both can come from Homebrew.

Download only videos that are yours or that you have permission to keep. YouTube’s terms don’t allow downloading without permission.

## Switches

Keep Awake, Dark Mode, Hide Desktop Icons, Show Hidden Files, Night Shift, Mute, Screen Saver, Clean Keyboard, Focus settings and Key Sounds, in the menu bar panel and on the Switches page. Keep Awake runs for 15 minutes to 5 hours or until turned off, and can turn itself on while plugged in, with an external display, or while an app you pick is open. It can let the display sleep and stops at a battery level you choose (20% at first). macOS lets no app turn on Do Not Disturb.

**Lid closed** keeps the Mac running with its lid shut. It asks for an administrator’s password, switches sleep off with `pmset`, and switches it back on when the session ends, Sweetmac quits or crashes, or the battery runs low. macOS may still lock the screen; the page says how to change that. A closed, busy Mac gets hot: never leave it in a bag. **Move the pointer while I’m away** nudges it a point and back after the idle time you pick, only while the Mac is being kept awake, so apps such as Teams don’t mark you away. It needs Accessibility.

**Key Sounds** plays a mechanical keyboard sound for each key you press in any app, in a Soft, Clicky or Deep style. It is off at first and needs Accessibility. The sounds are made in code, it goes silent while Sweetmac uses the microphone, and it never stores which keys you press.

**Extra Brightness** takes XDR and other HDR displays past their usual maximum, for working in bright light. It uses more battery, so it starts off and stops at 20% when unplugged. The switch appears only with a display that supports it.

## Dock Shelf

Choose **Discover → Dock Shelf → Get**. A shelf appears on each side of the Dock. The shelves are as tall as the Dock and resize with it, scaling what is on them. With Dock magnification on, icons you point at on a shelf rise out of the glass the same way. Each widget sits on its own section of glass, with a clock, the system monitor and desktops left of the Dock, and the Smart Card and files right of it; right-click a shelf to add or remove one, such as Quick Actions.

**Player.** While something plays, a slim player stands on the Dock’s top edge with the artwork, title, artist and moving bars. Rest the pointer on it and it grows into a card with a scrubber, playback buttons and a glow in the artwork’s colour. It shows what macOS itself has as playing, the same as Control Center, so it works with Music, Spotify, YouTube and most other apps and tabs. Click the title to go to where it plays, or the artwork for a full-screen view with lyrics (Escape closes it). The button on the right lists speakers, which you drag across to set the volume, and anything else that can play. The player stays for five minutes after the sound stops and goes down with a Dock that hides. Right-click it to hide it, or turn it off on the Dock Shelf page. If you had the player on the shelf, it moves to the Dock by itself. With **Allow JavaScript from Apple Events** switched on in a browser, its other media tabs are listed too.

What the player can offer depends on the source. The list button shows **the next songs in the playlist Music is playing**; Music doesn’t share its own Playing Next, and Spotify and browsers share no queue, so the button is hidden there, and while shuffling. Favorites work in Music. Lyrics come from the copy saved with a song in Music, and follow the song if they carry times. **Find lyrics online** is off; turned on, it sends the title, artist and length of each song you view to [LRCLIB](https://lrclib.net). The bars and glow are drawn, not measured from the sound. The player isn’t shown on the lock screen; [why](docs/lock-screen-player.md).

**Desktops** sit just left of the Dock as icons. Point at one to see its name, apps and shortcut. Click one to switch: the apps showing now are remembered on the desktop you leave, and the ones remembered for the other come back. **+** adds an empty one. To move an app, have it in front, then right-click the desktop it belongs on and choose **Move … to …**, or use **Add App…** to put one there without opening it. The same menu renames a desktop, changes its icon or deletes it, including the one you are on; its apps move to the desktop beside it. Choosing an app that lives on another desktop, with ⌘Tab or the Dock, takes you to that desktop. These are Sweetmac’s own, not macOS Spaces, and they move whole apps, so all of an app’s windows go together.

Turn on **Show Notifications on the Shelf** for a desktop, say one for chat apps, and their notifications appear in a bubble above the shelf instead of macOS’s corner, with **Open**, **Snooze** and dismiss, and a badge on the desktop’s icon. macOS offers no way to hand notifications over, so Sweetmac reads each banner as it appears and closes it, which also takes it out of Notification Center. The banner may flash briefly first. You can’t reply from the bubble, **Open** brings up the app rather than the exact message, and what is held is forgotten when Sweetmac quits. It needs Accessibility and banners allowed for those apps in macOS.

The button beside the desktops turns **tiling** on. Right-click it to pick a layout: **Main and Stack**, **Scrolling Columns**, where each window keeps its width on a strip that scrolls to the focused one, or **Grid**. Turning it off puts windows back where they were. It needs Accessibility.

| Keys | |
| --- | --- |
| ⌃⌥1–6 | Go to a desktop |
| ⌃⌥⇧1–6 | Move the front app to a desktop |
| ⌃⌥Tab | Go back to the last desktop |
| ⌃⌥⇧T | Tiling on or off |
| ⌃⌥← → | Focus the window to the left or right |
| ⌃⌥⇧← → | Move the window left or right |
| ⌃⌥− = | Narrow or widen a column |

**Smart Card** gathers what is going on into one section: an upcoming event, a reminder timer, a focus session, notifications, a video download, and a nearly full disk. It appears only while there is something to show. Swipe on it with two fingers, or click its dots, to see the others. On the Dock Shelf page, rank the cards by importance and switch off those you don’t want, or switch on Now Playing; right-click the card to put one first or hide it. An event within ten minutes, a timer in its last minute go to the front by themselves. Events show only if Sweetmac already has calendar access; the shelf never asks.

**Point at the Dock.** Rest on an app’s icon to see its windows, then click one to bring it forward, or close or minimize it from its corner. Rest on a folder to see what is in it, open a file or drag it into another app. Turn either off on the Dock Shelf page. Pictures of windows need Screen Recording. Turn on **Click the front app’s icon to hide it** there to put an app away with the same click that brought it up.

An empty File Shelf is just its icon, and widens with what you put on it.

Drop files on the shelf and drag them out later, including a new screenshot’s floating preview. A picture that arrives without a file, such as one from a web page, is saved in `~/.sweet/dockshelf`. Click to select, **⌘-click** to select several and double-click to open. Right-click a file for Open With, Quick Look, Get Info, Rename, Duplicate, Compress, Share, Move to Trash and more. The shelf keeps references, so removing an item never deletes the file. macOS may ask for access to your Desktop and Downloads folders.

Choose what each side shows on the Dock Shelf page, or right-click a shelf and choose **Customize Dock Shelf…**. Widgets can be reordered, moved across or removed:

- **File Shelf**, **Screenshots**, **Downloads** or any **Folder**.
- **System Monitor**, with CPU, GPU, memory, battery, disk, chip temperature and network speed, each named above its value, with a small graph of where it has been. Text keeps the same size on screen however small the Dock is. Choose the figures you want. Bars stay plain until a figure is high (yellow) or heavy (red), and the battery turns green when plugged in. Every piece has light text on the same shaded glass, shaded more over a bright wallpaper so it stays readable. Click a figure to open a panel showing the apps behind it. The readings follow [Stats](https://github.com/exelban/stats); temperature uses an undocumented macOS sensor interface.
- **Life Stats** for year, month, week and day progress, plus age and life progress if you add your birthday.
- **Command** to show the first four lines of any zsh command, run on a schedule with your account’s access. A command that takes over 10 seconds is stopped.

Allow Accessibility so Sweetmac can measure the Dock and shrink the shelves as it magnifies; otherwise its width is estimated and **Space beside the Dock** corrects any overlap. The shelves hide with the Dock, both with auto-hiding on and under a full-screen window. Move the pointer to the bottom edge to bring them back.

To build a new kind of widget, add a case to `DockWidgetKind` in `Sources/Sweetmac/DockShelf/DockConfig.swift` and draw it in `DockWidgetView` in `DockShelfView.swift`.

## Mac Care and Glance

**Mac Care → Storage → Map** draws the chosen folder as a treemap, with each file sized by the space it takes, including hidden files. Color it by folder, type or age. Click a tile to see its path, open it, show it in Finder or move it to Trash, and double-click to go into its folder. Files under 256 KB are grouped.

Open Mac Care → Storage → Startup Disk for a read-only summary of logical file sizes. Settings links to the optional Full Disk Access permission, which applies to the entire app. Folder scans provide separate review and Trash actions.

Glance is an optional clipboard privacy screen. Enable presence monitoring to check for any face while history is visible. After eight seconds without one, Touch ID or macOS user authentication is required to reveal history. Camera frames are discarded. This does not authenticate a face, unlock macOS, encrypt clips or hide the system pasteboard.

### Tests

```sh
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test
```

Tests use a private pasteboard and synthetic clips.

## Website and product video

Vercel serves the static `site` directory. The checked-in preview download is ad hoc signed for Apple silicon and has no Apple notarization. Use `./build.sh --site` to replace the download with a fresh local build before publishing app changes.

Run the following on macOS with Xcode and Node installed to regenerate the icon, SwiftUI screenshots and Remotion demo. The video uses sample data and an animated desktop.

```sh
cd motion
npm ci
npx playwright install chromium --only-shell
npm run icon
npm run render
node check.mjs
```

The sample photographs come from Unsplash ([lake](https://images.unsplash.com/photo-1470770841072-f978cf4d019e), [interior](https://images.unsplash.com/photo-1600210492486-724fe5c67fb0), [flowers](https://images.unsplash.com/photo-1490312278390-ab64016e0aa9)). Inter is bundled under the SIL Open Font License.
