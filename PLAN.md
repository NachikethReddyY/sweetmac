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
- [x] Verify the memory follow-up on the installed release. About two seconds after opening Sweetmac on the unlocked Mac, physical footprint was 803 MB before deferring Dictation model loading and 69 MB afterward. The updated build measured 107 MB at ten seconds and 100 MB after Settings was closed. Dictation now prepares its models during the first recording.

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
- [x] Follow-up tests for the file and memory fixes (56 passed, 3 skipped), plus 48 passing Dictation controller tests after deferring model setup.
- [x] Release build, merge into `main`, and install on this Mac (PR #4, merge `3364ddd`; installed signature and executable verified)
- [x] Confirm the installed release process is running

## Live desktop verification

Run these checks on the installed build after the Mac is unlocked. Use disposable files, text, and recordings. Restore any Sweetmac settings changed during the checks.

- [x] Open and dismiss the Island by pointer.
- [x] Reorder the Island pages by dragging Plugins to the front. Turn off Bluetooth device activities, reopen Behavior to verify the setting persisted, and restore both settings.
- [x] Preserve the original Finder file on Island drop and verify drag-out. The Tray retained the original path on the fixed release, and dragging it into a separate Finder folder produced a byte-for-byte copy.
- [x] Add, reorder by dragging, resize, and remove menu bar tiles. Changes persisted after reopening, and the starting layout was restored.
- [x] Capture a screenshot in the installed app, open it from History, zoom and crop it. Clipboard and saved PNG both measured 776 × 500 and contained the expected test image.
- [x] Capture the full-screen reminder and Focus completion alert. Both appeared on expiry and dismissed through their onscreen controls.
- [x] Record a 10.4-second area clip and capture the recording controls. Trim it to 6.6 seconds, add a 1.8× zoom, and export. The MP4 decoded all 199 frames at 1034 × 684 and showed the zoomed content.
- [x] Verify autocomplete and Tab acceptance. Suggestions appeared in Sweetmac’s scratch field and in a disposable TextEdit document. Restored the utility’s original disabled state afterward.
- [ ] Verify autocomplete suppression in an excluded app live. The exclusion behavior has automated coverage.
- [x] Verify Finder’s Copy Path and Send to Notch Shelf services with a disposable file. Both retained the original file path.
- [x] Verify clipboard cycling with disposable entries. Cycling past the newest entry pasted the expected earlier entry into TextEdit, and the setting was restored.
- [x] Verify Keep Awake is blocked on a discharging Mac below its 20% cutoff. The live check observed 19% on battery.
- [x] Start and stop a 15-minute Keep Awake session on AC power. The UI showed the deadline and macOS released Sweetmac’s power assertion when stopped.
- [x] Verify the idle pointer nudge on the live desktop. A mouse-event monitor attributed the one-point move and return to Sweetmac after the 30-second interval.
- [ ] Check physical lid-close behavior. Automated coverage uses injected power controls. A physical test needs someone at the Mac and admin authorization.

## ⏸ Pause here

## Sky High testing (after you say go)
- [ ] Connect Sky High to Codex with the Luna model
- [ ] Test it live
- [ ] Benchmark first-word and full-answer times
