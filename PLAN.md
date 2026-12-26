# Island, menu bar and studio pass

Branch `island-and-studio`, from `main` at 756fa9b. Ticked means built **and** checked; the note says how.

## Start
- [x] Switch to the merged `main` and branch from it
- [x] Baseline speed and memory (installed app at idle: ~180 MB footprint, 4.7% CPU, ~53 wakeups/s)
- [x] Screenshot every screen (474 offscreen renders; full-screen reminder, Focus cover and recording controls could not be rendered)
- [x] Codex (Astra) reviews the screenshots (21 fixes found, all four sheets "no")

## Speed and memory
- [x] Idle CPU and memory: 0.8% CPU, ~2.5 wakeups/s in a test build (ad-hoc, without permissions; re-measure after install)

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
- [ ] Full tests, release build, live check
- [ ] Commit, merge into `main` and install on this Mac (approved)

## ⏸ Pause here

## Sky High testing (after you say go)
- [ ] Connect Sky High to Codex with the Luna model
- [ ] Test it live
- [ ] Benchmark first-word and full-answer times
