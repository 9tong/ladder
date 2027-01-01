<div align="center">

<img src="docs/icon.png" width="128" alt="Ladder icon">

# Ladder

Swipe up or down with three fingers to move between your Mac apps.

English · [简体中文](README.zh-CN.md)

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/demo-dark.svg">
  <img src="docs/demo-light.svg" width="800" alt="Demo: swipe up with three fingers and the current app slides away as the next one comes in from below; swipe down to go back">
</picture>

</div>

Put the apps you use most in a group, and they line up one above another. Swipe up with three fingers and the current app slides off the top while the next one follows from below. Swipe down to go back.

- **Follows your fingers.** The picture moves with your hand and settles smoothly when you let go. You can change direction halfway.
- **Two effects.** *Step* moves one app at a time, pulling back slightly before it lands. *Continuous Scroll* joins your apps into one long page: flick harder to pass several, and feel a gentle catch as one lands. Choose in Settings > Gestures.
- **Fills the screen.** Regular windows expand to fill the screen, and full-screen apps stay full screen. Moving between the two feels the same.
- **Groups.** Each group holds up to 8 apps, and you can have as many groups as you like. The app in front decides which group you are in.
- **Multiple displays.** The next app appears on whichever display you swipe on.

Requires macOS 14 or later. The Liquid Glass look requires macOS 26 or later. The app is available in English and Simplified Chinese, and follows your system language.

## Install

Download the latest `Ladder-x.y.z.zip` from [Releases](https://github.com/9tong/ladder/releases/latest) (Apple silicon only), unzip it, and move Ladder to your Applications folder.

The app isn't notarized by Apple, so macOS blocks it the first time you open it. If you trust it, go to System Settings > Privacy & Security, scroll down, and click Open Anyway. If you'd rather not, build it yourself with Xcode 26 or later:

```bash
./scripts/build.sh --install && open /Applications/Ladder.app
```

On first launch, Ladder asks for two permissions:

- **Accessibility** (required): brings app windows forward, positions them, and tells a swipe from a three-finger drag.
- **Screen & System Audio Recording** (recommended): shows the real window contents while you swipe. Images stay in memory only. Without it, you see icon cards instead. Restart Ladder after turning it on.

The build script signs with a self-signed certificate named "Ladder Local Signing" from your login keychain, so permissions survive updates. If you don't have that certificate, it falls back to ad-hoc signing and you will need to grant the permissions again after every build. To use another certificate, set `SIGN_ID=…`.

## Usage

| Action | How |
| --- | --- |
| Switch apps | Quick three-finger swipe up or down, or ⌃⌥⌘↑ / ⌃⌥⌘↓ |
| Show the group | Rest the pointer at the middle of the screen's side edge, or press ⌃⌥⌘L |
| Add an app | Click + in the group, or drag an app in from Finder |
| Remove an app | Hover over its icon and click ×, or drag it out. You can undo for 5 seconds |
| Reorder | Drag icons up or down |

**Groups follow your apps.** Swiping moves within the group that contains the front app. If the front app isn't in any group, Ladder ignores the swipe and leaves it to the system.

- An app belongs to one group at a time. Adding it to another group moves it there.
- Groups aren't tied to a display or a macOS desktop. If the next app's window is on another display, it moves to the one you're swiping on.
- A full-screen app on another display also moves over and stays full screen. macOS requires it to leave and re-enter full screen, so that switch takes a couple of seconds.
- Create, rename, and delete groups in Settings.

**Settings.** Open Ladder again, right-click the group at the side of the screen, or use the menu bar icon.

**Open at Login.** Turn it on in Settings > General, and Ladder starts quietly in the background when you log in to your Mac. It's off by default.

**Works with three-finger drag.** Swipe vertically as soon as your fingers land to switch apps. A slow start is fine too. Pause for about 0.3 seconds first, or move sideways, and it's a normal drag. A palm or thumb resting on the trackpad doesn't count as a finger.

When you remove an app from a group, its window returns to its original size, as long as Ladder hasn't been restarted since.

## Known limitations

- Reading the trackpad relies on a private system framework, so Ladder can't be sold on the App Store and may need changes after major macOS updates.
- macOS doesn't let apps move other apps' windows between desktops on the same display. If an app's only window is on another desktop, switching to it takes you to that desktop.

## Development

- `Sources/LadderCore`: gesture recognition, the spring, and groups. Pure logic, covered by `swift test`.
- `Sources/Ladder`: trackpad input, window control, screen capture, animation, and interface.
- `build/Ladder.app/Contents/MacOS/Ladder --bench`: simulates continuous swiping and reports frame times without touching other apps. Add `--scroll` to test Continuous Scroll.
- The smoothness check in Settings switches apps a few times and checks each frame for flicker. It logs numbers only and saves no images.
- `open -n -W build/Ladder.app --args --bench --shots DIR [--dark]`: saves pictures of each screen, showing only Ladder's own windows.
- The icon is `Resources/AppIcon.icon`, editable in Icon Composer. The menu bar glyph is in `Glyph.swift`.
- Interface text lives in the source in Chinese, with English in `Resources/en.lproj/Localizable.strings`.
- Logs: `/usr/bin/log show --last 5m --predicate 'subsystem == "local.ladder.app"'`.
