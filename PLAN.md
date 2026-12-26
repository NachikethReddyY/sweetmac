# Island, menu bar and studio pass

Branch `island-and-studio`, from `main` at 756fa9b. Ticked means built **and** checked; the note says how.

## Start
- [x] Switch to the merged `main` and branch from it
- [x] Baseline speed and memory (installed app at idle: ~180 MB footprint, 4.7% CPU, ~53 wakeups/s)
- [x] Capture the offscreen UI gallery (474 renders counted in the initial review, including intermediate states)
- [ ] Capture the full-screen reminder, Focus cover, and recording controls in a live session.
- [x] Codex (Astra) reviews the screenshots (21 fixes found, all four sheets "no")

## Speed and memory
- [x] Idle CPU and memory: 0.8% CPU and ~2.5 wakeups/s in the ad-hoc test build without permissions. The signed installed build measured 0.0% CPU and 42 MB of physical footprint in five lock-screen samples. The baseline was measured with the desktop unlocked.
- [x] Sample the installed build with the desktop unlocked. After the capture workflows and closing Settings, CPU was 3.6–5.1% across five intervals and physical footprint settled at 257 MB. This session had already exercised both capture editors.

## Dynamic Island
- [x] Fix layout, animation and hover problems (focused tests and re-rendered images)
- [x] Droppy-style drop shelf (tests; dragging from real apps not tried)
- [x] Choose which activities and pages show, and in what order (tests and renders)

## Menu bar
- [x] Redesigned panel with new icons (renders)
- [x] Customise it in place: drag, add, remove and resize tiles (synthetic mouse tests)

## Keep Mac Awake (modelled on Vorssaint, our own code)
- [x] Keep running with the lid closed (tests with fakes; needs your admin password, and "Require password" set to Never to stay unlocked)
- [x] Keep the display awake (tests)
- [x] Move the pointer at a chosen interval to stay online (tests; Teams not tried)
- [x] Timers, and safe shut-off on low battery (tests)

## Capture
- [x] Screenshot editor modelled on Shottr (tests and renders; pinch, drag-out and clipboard not tried live)
- [x] Recording editor modelled on Screen Studio and Cap (tests with a synthetic movie; no live recording yet)

## Autocomplete (like Cotypist)
- [x] Suggestions while typing, from Apple's on-device model (0.24 s median; not yet tried in other apps)
- [x] Accept with Tab, off in password fields and chosen apps (tests)

## More apps (from the approved backlog)
- [x] Bluetooth device alerts in the island (tests and render; no real device tried)
- [x] Hold ⌃⌘, tap V to cycle through copies (tests and render)
- [x] Finder right-click tools: convert, new file, copy path, rename, send to shelf (tests; not tried in Finder)

## Sky High visuals
- [x] Draws on screen: points, circles and arrows (tests and renders; not run with a live model)
- [x] Animated character while listening, thinking and speaking (renders)
- [x] Spoken answers with the built-in Siri voice, no API key (tests; not heard yet)

## Tie together
- [x] Every new feature reachable from Settings, Quick Find and the menu bar, and can be turned off (code review and renders)
- [x] Apple Human Interface Guidelines pass (renders)
- [x] Full automated test run on merge `3364ddd` (734 passed, 48 skipped, zero failures)
- [x] Release build, merge into `main`, and install on this Mac (PR #4, merge `3364ddd`; installed signature and executable verified)
- [x] Confirm the installed release process is running

## Live desktop verification

Run these checks on the installed build after the Mac is unlocked. Use disposable files, text, and recordings. Restore any Sweetmac settings changed during the checks.

- [x] Open and dismiss the Island by pointer.
- [x] Reorder the Island pages by dragging Plugins to the front. Turn off Bluetooth device activities, reopen Behavior to verify the setting persisted, and restore both settings.
- [ ] Preserve the original Finder file on Island drop and verify drag-out. The Tray highlighted as expected, but two drops of the same `.txt` file each created a new file named after its contents. Dragging an item back into Finder did not produce a file in the test folder.
- [x] Add, reorder by dragging, resize, and remove menu bar tiles. Changes persisted after reopening, and the starting layout was restored.
- [x] Capture a screenshot in the installed app, open it from History, zoom and crop it. Clipboard and saved PNG both measured 776 × 500 and contained the expected test image.
- [ ] Capture the full-screen reminder and Focus cover for the UI review.
- [x] Record a 10.4-second area clip and capture the recording controls. Trim it to 6.6 seconds, add a 1.8× zoom, and export. The MP4 decoded all 199 frames at 1034 × 684 and showed the zoomed content.
- [ ] Check autocomplete in a scratch text field, including Tab and an excluded app. Autocomplete was absent from the installed utility list during this pass.
- [x] Verify Finder’s Copy Path and Send to Notch Shelf services with a disposable file. Both retained the original file path.
- [ ] Verify clipboard cycling with disposable entries.
- [x] Verify Keep Awake is blocked on a discharging Mac below its 20% cutoff. The live check observed 19% on battery.
- [ ] Start and stop a short Keep Awake session with sufficient power. Verify the timer, power assertion, and optional idle pointer nudge. Check physical lid-close behavior separately.

## ⏸ Pause here

## Sky High testing (after you say go)
- [ ] Connect Sky High to Codex with the Luna model
- [ ] Test it live
- [ ] Benchmark first-word and full-answer times
