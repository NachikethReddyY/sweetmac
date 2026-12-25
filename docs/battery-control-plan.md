# Controlling how the battery charges: findings and plan

Researched on 25 December 2026, on a MacBook Air (Mac16,13), macOS 27.3.1, firmware 20457.61.4. Nothing was written: no SMC key, no setting, no helper.

## In short

1. **Don’t build an SMC helper for the charge limit.** On macOS 27 Apple closed those keys to everyone but itself, root included.
2. **For 80 to 100%, use the limit built into macOS.** It holds during sleep and needs no helper from us. Today Sweetmac shows it, explains it and leads to it. The next step, setting it from Sweetmac, probably needs no administrator rights, but goes through a private Apple class and has to be tried first.
3. **Below 80%, discharge and heat protection need a root helper** and stand on undocumented behaviour that has changed twice in the past year. Treat them as a separate, opt-in, experimental step, only after a paid Developer ID and notarisation are in place.

## What works on this Mac

Read without administrator rights through the `AppleSMC` service:

| Key | What tools used it for | Result here |
| --- | --- | --- |
| `CH0B`, `CH0C` | Stop charging, up to macOS 15 | Gone (SMC says not found) |
| `CHTE` | Stop charging, macOS 26 | Gone |
| `bfF0`, `bfD0`, `bfE0` | Firmware limit: on, upper, lower | There, but even reading is refused: `kIOReturnNotPrivileged` |
| `CH0I`, `CH0J` | Cut the adapter, older | `CH0I` gone, `CH0J` refused |
| `CHIE` | Cut the adapter, macOS 26 and later | Readable, `00` (adapter in use) |
| `ACLC` | MagSafe light | Readable, `04` |

Reading `CHIE` and `ACLC` shows only that they exist. Others report that root can still write them [1][3]; that was not tried here.

This matches what the open-source tools found. From firmware `20457.0.125.0.2` (macOS 27 beta 4), charge control asks for the private entitlement `com.apple.private.iokit.soc-limit` [1][2]. macOS 26.7 brought the same change; macOS 15.8 has the new firmware but leaves the `bf…` keys usable [1][4]. **Look for the key, never at the macOS version.**

## Apple’s own limit

- macOS 26.4 and later on Apple silicon: System Settings → Battery → ⓘ beside Charging, 80 to 100% [5]. macOS offers 80, 85, 90, 95 and 100 on this Mac.
- Charging starts again once the level falls more than 5%, **Charge to Full Now** in the battery menu is a top up, and macOS still goes to 100% now and then to keep its estimate right [5]. That last part is about every 21 days and can last some 12 hours [6].
- Above the limit, macOS may run down the battery while plugged in [1].

Ways to set it:

| Route | Works for us? |
| --- | --- |
| Public API | None found in the macOS 27.3 SDK |
| `pmset` | `pmset -g battlimit` shows a limit; nothing in its manual sets one |
| Shortcuts | **Set Battery Charge Limit**, with “until tomorrow”. Official, but the person has to make the shortcut first. Sweetmac could then run it by name |
| `PowerUISmartChargeClient`, private | Reading works as a normal user, tried here: limit 80, on. Its `setMCLLimit:error:` is what Settings itself appears to use. Setting without root is **not tried** |
| Writing PowerUIAgent’s own preferences as root | How batt and Ampere get 10 to 99% on macOS 27 [1][6]. Needs a helper |
| `IOPSLimitBatteryLevel` | Refused, even to root [2] |

## Recommended steps

### Step 1, done: show and remind
Sweetmac reads the macOS limit, draws it on the bar, explains a pause and opens the right settings page. Reminders work at any level.

### Step 2: choose 80 to 100% in Sweetmac, without a helper
Try `setMCLLimit:error:` once, with the owner’s agreement, on this Mac: note the present value, set 85, check System Settings and `pmset -g battlimit`, put 80 back. If it works unprivileged:

- **Limit**: a menu with the values macOS offers. macOS does the work, so quitting, crashing or removing Sweetmac leaves an ordinary macOS setting behind.
- **Top up**: set 100, then put the old limit back when full, after 24 hours, or at the next launch. Save the old limit before changing it. If Sweetmac is removed halfway, charging is simply unlimited, which is macOS’s normal state.
- Check the class, method names and their types before each use, as the reading code does now, read the value back afterwards, and hide the control when anything differs.
- If it is refused: offer the Shortcuts route, or leave things as they are.

### Step 3, only if wanted: below 80%, discharge and the rest
With the helper below. Everything is off at first and marked experimental.

| Feature | How, on macOS 27 | What stands in the way |
| --- | --- | --- |
| Limit from 50 to 79% | Write `MCLFeatureState` and `mclLimitValue` in root’s `com.apple.smartcharging.topoffprotection`, post `com.apple.smartcharging.defaultschanged` | Undocumented. Applies after about a minute. macOS still goes to 100% now and then |
| Discharge while plugged in | Native: a limit below the present level. Or `CHIE` = `08`, which cuts the adapter | With the lid closed and the adapter cut, the Mac sleeps |
| Sailing (let it drift between two levels) | macOS already allows 5% below its limit. A wider band means moving the limit as the level changes | Only works while the Mac is awake |
| Heat protection | Move the limit to the present level when hot, and back after cooling | macOS takes about a minute to act. Never cut the adapter for this: using the battery heats it too |
| Calibration | Discharge, charge to 100%, hold, return | macOS does this itself; leave it out |
| Schedule | Change the limit at set times | Needs the Mac awake, or a planned wake |
| MagSafe light | `ACLC`: `00` system, `01` off, `03` green, `04` orange | Must go back to `00`. Cosmetic; last |
| Stop charging in sleep | The native limit already holds in sleep | Nothing to build |

Below macOS 26.4, the older keys still work on older firmware. Supporting them doubles the helper and its testing, so leave those Macs with reminders.

## The helper, if step 3 goes ahead

**Installing.** A small separate Swift executable in the app, with a plist in `Contents/Library/LaunchDaemons`, registered by `SMAppService.daemon(plistName:)`. The person approves it once under Login Items & Extensions. No password box, no sudoers file, no shell.

**Who may talk to it.** An `NSXPCListener` on one Mach service, with `setConnectionCodeSigningRequirement(_:)` (macOS 13) before it resumes. The requirement names the bundle identifier, Apple’s anchor and our team identifier, so an ad-hoc or altered copy is refused. The app sets the matching requirement on its side. Never check by process number, which can be reused. The app must be built with the hardened runtime and without `get-task-allow`; otherwise other code can get inside it and speak in its name. `build.sh` does not turn the hardened runtime on today.

**What it accepts.** Fixed commands only:

| Command | Values |
| --- | --- |
| `status` | none |
| `setLimit` | whole number, 50 to 100 |
| `dischargeTo` | whole number, 50 to 95, and at most 8 hours |
| `heartbeat` | none |
| `restore` | none |

No key names, paths or raw bytes ever cross the connection. The helper checks each value again, allows one change a second, reads back what it wrote and logs each change.

**Back to normal by itself.** Before its first change the helper saves the person’s macOS limit in a root-only file. `restore` puts it back through PowerUI’s own class: Ampere found that switching the preference off alone leaves the limit registered [6]. It also writes `CHIE` = `00` and `ACLC` = `00`.

| When | What happens |
| --- | --- |
| Sweetmac quits or Battery is turned off | `restore`, then the helper exits |
| Sweetmac crashes or hangs | No heartbeat for 60 seconds: `restore` |
| The helper crashes | launchd starts it again and the first thing it does is `restore` |
| The helper keeps crashing | The adapter key needs a reboot to clear. This is why the adapter is only cut for a timed discharge |
| Sleep | The adapter is always connected again before sleep is allowed |
| Shutdown, `SIGTERM` | `restore`. Others report that a reboot clears the SMC keys [7]; the macOS preference stays, so it is checked at boot |
| Sweetmac is dragged to the Trash | The daemon lives inside the app, so it can’t clean up after it is gone. While running, it watches its own bundle and does `restore` when it goes |
| Uninstall from Discover | `restore`, wait for the answer, then `unregister()` |
| The battery is at 20% or less, or its level can’t be read | `restore` |

One consequence to decide on: with these rules a limit under 80% lasts only while Sweetmac runs. Keeping it after a quit would mean giving up that safety.

## Can the present signing register a daemon?

**Not for release; perhaps on this Mac.**

- `build.sh` signs ad hoc by default, and with an Apple Development certificate for `--install`. The installed app has a team identifier, but no hardened runtime and no notarisation, and Gatekeeper’s check (`spctl`) rejects it.
- Apple’s own header, `SMAppService.h`, says: “Apps that use SMAppService APIs must be code signed” and “Apps that contain LaunchDaemons must be notarized.” [8]
- Notarisation needs a Developer ID certificate, so a paid Apple Developer membership.
- Whether macOS 27 enforces this for a development-signed copy on its own Mac was not established, and trying would have installed a helper. An ad-hoc build must not carry the daemon at all: with no team identifier there is nothing to check a caller against. The actuallymentor/battery project also reports that ad-hoc builds lose the approval on every rebuild [9].

So step 3 starts with: Developer ID, hardened runtime (with its audio, camera and Apple events entitlements, which the other utilities need), notarisation in `build.sh`, and a test of every permission afterwards, since a new signature makes macOS ask again.

## Risks

- **Apple changes it again.** `CH0B`, `CHTE`, then the `bf…` keys each stopped working. Look before using, read back, and hide what doesn’t work.
- **The adapter stays cut**, and the Mac runs flat while plugged in. The worst case: hence the time limit, the floor and the heartbeat.
- **Two tools at once.** AlDente, batt or Ampere would fight over the same setting. Look for them and refuse to start.
- **A root helper is a target.** Keep it tiny, with no dependencies, no files read from the person’s folders, and reviewed on its own.
- **Little gain.** Apple’s limit already gives most of the benefit. Step 3 is for people who keep a Mac plugged in for months.

## Licences

- `charlie0129/batt`: GPL-2.0. Read for facts only; don’t copy code.
- `actuallymentor/battery`, `az-code-lab/ampere`, `anarchy89/batterycharging`: MIT. Code may be used with the notice kept in `Licenses/`.
- AlDente: its own terms. No code, wording, icons or name.

## Testing step 3

1. **Without hardware.** Put the SMC, preferences and clock behind a small protocol. Test every row of the table above, wrong values, and write failures halfway.
2. **Callers.** An unsigned tool, an ad-hoc copy, another team’s app and an altered Sweetmac must all be refused.
3. **On this Mac, with its owner present**, on mains with more than 50%: save the limit first, then try each command once with `status` after it.
4. **Failures on purpose.** `kill -9` the app, then the helper, then both. Trash the app. Pull the cable. Close the lid, with and without a display. Restart in the middle of a discharge. After each, charging must be normal within two minutes.
5. **A week** at 70%, comparing the history graph with what was asked, including a night’s sleep.
6. Other hardware: an M1 without MagSafe, a MacBook Pro, and one Mac on macOS 26.4 to 26.6.

## Sources

1. batt, compatibility notes and source: <https://github.com/charlie0129/batt/blob/master/docs/compatibility.md>, release v0.9.0 <https://github.com/charlie0129/batt/releases/tag/v0.9.0>
2. batt issue 152, keys gated from macOS 27 beta 4: <https://github.com/charlie0129/batt/issues/152>
3. batt pull request 154, cutting the adapter with `CHIE`: <https://github.com/charlie0129/batt/pull/154>
4. batt issue 151, the same on macOS 26.7: <https://github.com/charlie0129/batt/issues/151>
5. Apple, Optimized Battery Charging and Charge Limit: <https://support.apple.com/en-us/102338>. The Shortcuts action: <https://9to5mac.com/2026/04/03/macos-26-4-adds-three-new-battery-features-on-mac-heres-how-to-use-them/>, and found in this Mac’s ActionKit as available from 26.4
6. Ampere, “Firmware without CHTE”: <https://github.com/az-code-lab/ampere>
7. batt FAQ, what a reboot resets: <https://github.com/charlie0129/batt/blob/master/docs/faq.md>
8. `SMAppService.h`, macOS 27.3 SDK, in ServiceManagement.framework
9. actuallymentor/battery 2.0 beta, helper and signing: <https://github.com/actuallymentor/battery/tree/v2.0.0-beta.1>. Its macOS 27 reports: <https://github.com/actuallymentor/battery/issues/477>
