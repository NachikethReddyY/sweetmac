# A player on the real lock screen

Sweetmac does not do this. Its full screen player is an ordinary window. This note says what it would take, and why it is left out.

## What was found, on macOS 27.3.1 (26C91)

macOS has no public way for an app to draw on the lock screen. What apps such as this do instead is use private calls in SkyLight, the framework that talks to the window server:

1. `SLSSpaceCreate` makes a space that isn't a desktop.
2. `SLSSpaceSetAbsoluteLevel` places it. The lock screen is known to be at 300, and Notification Center over the lock screen at 400.
3. `SLSSpaceAddWindowsAndRemoveFromSpaces` moves a window there, and `SLSShowSpaces` shows it.

The names and levels come from the open source [SkyLightWindow](https://github.com/Lakr233/SkyLightWindow) package.

A small test program, unsigned and with no entitlements or permissions, tried these on this Mac with an invisible window placed off the screen:

| Step | Result |
| --- | --- |
| All the calls are still in SkyLight | Yes |
| Make a space and set its level to 400 | Accepted, and reads back as 400 |
| Move a window into it | Yes. The window server lists the window in that space |
| Remove the space afterwards | Yes |

So macOS 27.3 still accepts every step without locking the Mac. **Whether the window can then be seen on the lock screen was not tested**, because that means locking the Mac. It is likely, not shown.

## Risks

- **It sits over the password field.** A window at 400 is above the lock screen itself. A mistake in its size, or a hang, could cover the password field and leave someone unable to see how to unlock their Mac. It could also take clicks meant for the lock screen.
- **It shows private things to anyone passing.** Titles, artwork and lyrics would be readable without unlocking, and the controls would work for anyone.
- **It can stop at any update.** None of this is documented. Arguments could change meaning, which can crash the app rather than fail neatly.
- **It rules out the Mac App Store**, which doesn't allow private calls.
- **It looks like an attack.** Drawing over a login screen is what a fake password prompt does. Security tools may flag it.
- **It costs power** while the screen is locked, when Sweetmac otherwise stops nearly everything.

## If it is ever built

It should be off by default, behind a switch that says what it shows and to whom. It should also:

- be a small card well below the middle of the screen, never full screen, and never near the password field, clock or user picture;
- ignore the pointer and keyboard unless someone asks for controls;
- take itself away the moment the password field appears or the Mac unlocks, and if Sweetmac stops responding;
- look the calls up by name and give up quietly if any is missing;
- be tested on a spare Mac, with another way to log in to it, on each macOS release.

macOS has its own player on the lock screen for what is playing, which covers the main need with none of this.
