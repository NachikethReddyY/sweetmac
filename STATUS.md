# Status of requested features

Updated 24 Dec 2026. Installed build: 0.5.0 (6).
Full test run: 237 XCTests (13 skipped, 0 failures), 142 Swift Testing tests passed.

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

## Not possible or not built

- Closed-lid keep awake needs administrator rights.
- macOS has no way for an app to switch Do Not Disturb, so that button opens Focus settings.
- OpenCode has no real sandbox.
- Keep Awake triggers for Wi-Fi and downloads are not built.
- Not built: notch lyrics, voice-following prompter, WEBP, Reminders sync, Allow/Deny for Claude Code in the notch.
