# Status of requested features

Updated 25 Dec 2026. Installed build: 0.5.0 (6), without the rows marked **new**.
Full test run: 310 XCTests (20 skipped, 0 failures), 142 Swift Testing tests passed.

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

## Not possible or not built

- Closed-lid keep awake needs administrator rights.
- macOS has no way for an app to switch Do Not Disturb, so that button opens Focus settings.
- OpenCode has no real sandbox.
- Sky High only looks and answers, and only with Claude Code. Clicking, voice, on-screen hints and other agents are not built.
- Keep Awake triggers for Wi-Fi and downloads are not built.
- Not built: Raycast extensions, playing copied videos in the clipboard, per-app volume, Quick Look for folders and ZIPs, searching inside ZIPs, default apps manager, AI upscaling.
- Not built: notch lyrics, voice-following prompter, WEBP, Reminders sync, Allow/Deny for Claude Code in the notch.
