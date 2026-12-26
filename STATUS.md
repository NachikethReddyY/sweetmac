# Status of requested features

Updated 26 Dec 2026. The installed build, 0.5.0 (6), has neither the rows marked **new** nor today’s, at the end of the table.
Full test run: 640 XCTests (48 skipped, 0 failures), 142 Swift Testing tests passed.

**Live** = used in the installed app. **Render** = drawn off screen by a test and looked at. **Tests** = automated logic tests only.

| Feature | Built | Checked | Still to check |
|---|---|---|---|
| ⌥Tab and ⌘Tab window switcher | Yes | Live: both open with thumbnails (⌘Tab turned on for this Mac) | Choosing a window, W / M / H / Q, `/` search |
| Dock hover previews (rework) | Yes | Builds only | Everything: placement, size, hover buttons, minimised and other-desktop windows |
| Dock player title on one line | Yes | Builds only | Look at it |
| Large battery card removed | Yes | Tests | Look at it |
| Small battery figure red when low, figures smaller | Yes | Builds only | Look at it |
| Switches page and menu bar grid | Yes | Render | Menu panel in the live app, each switch |
| Keep Awake | Yes | Tests: real sleep assertions held and released | Triggers (power, display, app), end of a timed session |
| Dark Mode, Hide Desktop Icons, Show Hidden Files, Night Shift, Mute | Yes | Not exercised | Flip each one and back |
| Screen Saver, Clean Keyboard, Do Not Disturb buttons | Yes | Not exercised | Press each |
| Headphone connect and disconnect | Yes | Not exercised (needs Bluetooth permission) | With paired headphones |
| Notch opening animation and Liquid Glass | Yes | Live | Darker glass from today |
| Notch remembers the last page | Yes | Live | |
| Notch shorter Music, Calendar, Agents panels | Yes | Render | In the live app |
| Notch Flow page and focus sounds | Yes | Render | Sounds, coffee break |
| Notch widgets and layout editor | Yes | Render | Mirror, Shortcuts, drag to reorder |
| **New:** Notch Stats page | Yes | 5 tests and offscreen normal, compact, and first-sample previews | Live hardware readings and menu bar behavior |
| **New:** Volume and brightness HUD | Yes | 32 combined HUD and Island tests, including offscreen notch and fallback pill previews | Live media keys, hardware controls, and Liquid Glass on an external display |
| **New:** Automatic scrolling screenshots | Yes | 29 isolated tests, 14 integrated smoke tests, and offscreen light and dark controls | Automatic and manual capture in real apps |
| **New:** Focus blur with cursor shake | Yes | 23 Backdrop tests, shared shake regression, and offscreen light and dark previews | Window stacking and blur on the live desktop |
| **New:** Finder Quick Look for folders and archives | Yes | 19 functional tests, offscreen light and dark previews, release extension build, and strict verification of a signed sample bundle | Finder extension registration and previews in Finder |
| **New:** Calendar in the menu bar, notch and Dock Shelf | Yes | 24 tests with sample events and offscreen light and dark previews | Calendar permissions, live popup placement, and Liquid Glass |
| **New:** Dynamic Island activity stack, hover and notices | Yes | 28 tests, including offscreen hover, banner and droplet animations | Live menu bar interaction |
| **New:** Native window switcher redesign | Yes | 15 tests and inspected offscreen light and dark previews | Shortcut timing, window actions, and Liquid Glass in use |
| **New:** App Ring around the pointer | Yes | 14 tests, including App Keys shortcut coexistence, and offscreen light and dark previews | Global shortcuts, pointer input, app activation, and Liquid Glass in use |
| **New:** App Keys with Right Option default | Yes | 37 App Keys tests, 13 App Ring tests, and offscreen light and dark settings previews | Global keyboard input, app activation, and desktop switching |
| **New:** Dock player, notch controls, and full-screen lyrics | Yes | 19 tests and offscreen renders of output selection and lyrics | Live playback, AirPlay routing, and Liquid Glass. Queue shows Apple Music playlist order, and full-screen lyrics require an unlocked session. |
| **New:** Battery panel and alerts | Yes | 17 synthetic tests, including offscreen light and dark previews | Live hardware readings and System Settings handoff. Charge control is handled by macOS. |
| **New:** Animated agent mascots in the notch | Yes | 5 tests and offscreen working and completion previews with synthetic sessions | Live menu bar animation |
| **New:** Per-window Work and Personal desktops | Yes | 33 tests covering persisted assignments, recovery, and legacy settings | Live Accessibility moves and macOS Spaces interaction |
| Notch side buttons | Yes | Right side live | Left side (missing from the render), clicking them |
| Studio: plugin library | Yes | Tests | Plugins page in the live app |
| Studio: build with Claude Code, Codex, OpenCode | Yes | Claude run live; folder limit held | Codex and OpenCode runs |
| **New:** Quick Find (⌃⌥Q) | Yes | Render and tests with sample results | Opening it, each source, pasting back, ⌘K |
| **New:** Quick Find: apps, files, web | Yes | Tests; file search run on this Mac; Render | Opening apps, dragging a file out |
| **New:** Shortcuts for apps | Yes | Tests: saving; Render | Pressing them |
| **New:** Quick Find on selected text | Yes | Tests: dates, paths, event file | Reading the selection in real apps, Add to Calendar |
| **New:** Send To between utilities | Yes | Tests: what is offered where | Sending to each one |
| **New:** Focus companions, awake while recording | Yes | Tests: awake holds | A real session and recording, quieter alerts, sound |
| **New:** Watched folders in Converter | Yes | Tests: a real folder and PNG; Render | A phone’s HEICs, an unplugged drive |
| **New:** Drag windows from anywhere | Yes | Tests: keys and sizes; Render (setting) | Moving, resizing and snapping real windows |
| **New:** Click a Dock icon to hide its app | Yes | Tests: click or hold only | In the real Dock |
| **New:** Key Sounds | Yes | Tests; Render; engine started silently | Hearing it, delay, silence during dictation |
| **New:** Extra Brightness | Yes | Tests only; hidden on this Mac, whose display has too little headroom | Everything, on an XDR display |
| **New:** Audio in Converter | Yes | Tests: real sound in all five formats, sound from a video, cancel; Render | In the live app, a protected file |
| **New:** Hidden menu bar icons | Yes | Tests of the rules; Render | Everything in a real menu bar, macOS 27 above all |
| **New:** Next event in the menu bar | Yes | Tests; Render | With a real calendar, Join |
| **New:** Sky High: ask about the window in front (⌃⌥A) | Yes | Tests: limits, stream, prompt, blocked apps, text limits, passwords, stopping, no process left behind; Render | Everything in the live app: opening it, clicking back to the app, Esc, dragging, follow-ups |
| **New:** Sky High: answers from Claude Code | Yes | Live test with a made-up picture, Opus and Haiku: right answers, ignored an instruction on the picture, refused to make a file | Sonnet, usage limit, no network |
| **New:** Sky High: reading a real window | Yes | Tests with made-up windows only | Text, picture and text recognition from real apps, each permission missing |
| **Today:** Drop shelf in the notch, per-activity switches | Yes | Tests; Render | Dragging from real apps |
| **Today:** Editable menu bar panel | Yes | Render; synthetic mouse tests | Editing it in the live app |
| **Today:** Keep running with the lid closed | Yes | Tests with stand-ins; never run with a real password | The whole session, restore after quit and crash, lock delay |
| **Today:** Move the pointer while away | Yes | Tests with stand-ins | On a real Mac, and with Teams |
| **Today:** Screenshot editor rebuild | Yes | Tests; Render | Pinch, drag-out and clipboard in the live app |
| **Today:** Recording studio rebuild | Yes | Tests with a synthetic movie; no live recording | Record, edit and export a real clip with sound and camera |
| **Today:** Autocomplete | Yes | Tests with a stand-in model; Render | Suggestions and keys in other apps |
| **Today:** Bluetooth device alerts | Yes | Tests; Render; no real device | Real devices, battery levels, the permission question |
| **Today:** Paste recent copies (⌃⌘V) | Yes | Tests; Render | Holding, releasing and pasting in real apps |
| **Today:** Finder right-click tools | Yes | Tests on temporary files | Whether the items appear and work in Finder |
| **Today:** Sky High drawing and character | Yes | Tests; Render; never with a live model | Placement on real windows and displays |
| **Today:** Sky High spoken answers and questions | Yes | Tests with stand-ins; never heard or spoken to | The voice, hold to talk, Escape |

Default shortcuts that overlap: ⌃⌥3 to ⌃⌥6 are used both by Screenshot and by Dock Shelf desktops 3 to 6, so with both on, only one of each pair works. Change the screenshot keys on the Capture page.

## Not possible or not built

- Closed-lid keep awake needs an administrator’s password each session.
- macOS has no way for an app to switch Do Not Disturb, so that button opens Focus settings.
- OpenCode has no real sandbox.
- Sky High only looks and answers, and only with Claude Code. Clicking and other agents are not built.
- Keep Awake triggers for Wi-Fi and downloads are not built.
- Not built: Raycast extensions, playing copied videos in the clipboard, per-app volume, searching inside ZIPs, default apps manager, AI upscaling.
- Not built: notch lyrics, voice-following prompter, WEBP, Reminders sync, Allow/Deny for Claude Code in the notch.
