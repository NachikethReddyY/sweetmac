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
- [ ] Repeat the installed-build measurement with the desktop unlocked for a comparable baseline.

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

- [ ] Open and dismiss the Island by pointer. Change the visible activities and page order, then reopen it to confirm the layout persists.
- [ ] Drag a test file from Finder to the Island shelf, then drag it back out. Check that both the pointer feedback and the resulting file are correct.
- [ ] Open the menu bar panel. Add, drag, resize, and remove a tile. Reopen the panel to confirm the resulting layout persists.
- [ ] Capture a screenshot, zoom and crop it, then confirm the clipboard and saved image reflect the edits. Capture the full-screen reminder and Focus cover for the UI review.
- [ ] Record a short clip and capture the recording controls. Trim the clip, add a zoom, then play the export and compare it with the studio preview.
- [ ] Check autocomplete in a scratch text field. Accept a suggestion with Tab and confirm suggestions stay off in an excluded app.
- [ ] Try Finder’s copy-path and send-to-shelf services with a test file. Cycle two disposable clipboard entries and confirm the selected item pastes.
- [ ] Start and stop a short Keep Awake session. Verify the timer, power assertion, and optional idle pointer nudge. Track physical lid-close behavior separately if the setup permits it.
- [ ] Record outcomes and attach screenshots from the live checks. Remeasure idle footprint and CPU with the desktop unlocked.

## ⏸ Pause here

## Sky High testing (after you say go)
- [ ] Connect Sky High to Codex with the Luna model
- [ ] Test it live
- [ ] Benchmark first-word and full-answer times
