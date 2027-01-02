# Toggle

Toggle is a free, open-source Mac menu bar app that lets you switch Dark Mode, keep your Mac awake, mute audio or change AirDrop in one click, then put settings back on a timer.

<img src="site/public/panel.png" width="356" alt="Toggle in Grid view with Share, Focus and Night scenes, four favorites and groups of Mac switches">

## Install

**[Download the latest release](https://github.com/lu-zhengda/toggle/releases/latest)**, open the DMG and drag Toggle into Applications. Open Toggle and look for its switch in the menu bar.

Or install with Homebrew from the public tap.

```sh
brew install --cask lu-zhengda/tap/toggle
```

## Try it

- **Share your screen.** Choose Present to hide desktop icons and keep the display awake for the meeting.
- **Change a few settings together.** Start with Share, Focus or Night, or make a scene of your own. Right-click a scene to set a timer. When it ends, Toggle restores only what it changed and respects changes you made by hand.
- **Find your everyday switches.** Pin up to four favorites and press 1–4 with the panel open. Choose Grid or List in **Settings → Toggles → Layout**. With the panel focused, press ⌘1 for Grid or ⌘2 for List. You can also reorder or hide switches in Settings.
- **Connect and adjust.** Switch Wi-Fi or Bluetooth, connect AirPods, select an audio device, mute your mic or adjust Night Shift. Available controls depend on your Mac.
- **See what’s using power.** On Apple silicon, click the power reading to see estimates by app and coding agent.
- **Make a shortcut.** Enable Links in Settings → General, then right-click a switch and choose Copy Link for Shortcuts, Raycast or Stream Deck.

[Read the user guide](docs/GUIDE.md) for all controls, keyboard shortcuts and `toggle://` links.

## FAQ

**Will it work on my Mac?** Toggle runs on macOS 14 Sonoma or later on Intel and Apple silicon. Some switches depend on your hardware or macOS version.

**Why does it ask for permission?** Bluetooth and AirPods use Bluetooth access. Finder and system actions may need Automation or Accessibility. Changing Low Power Mode requires administrator approval. Toggle never stores your password.

**What stays private?** Energy readings stay on your Mac, with no history. Update checks contact GitHub. Links are off by default because any app or website can request a change once you enable them.

**How do I update?** Open Settings → General → Updates to check GitHub Releases, or run `brew upgrade --cask lu-zhengda/tap/toggle` for a Homebrew install.

## How did it work for you?

[Send feedback](https://github.com/lu-zhengda/toggle/issues/new?template=feedback.md) ·
[Report a bug](https://github.com/lu-zhengda/toggle/issues/new?template=bug.md) ·
[Request a feature](https://github.com/lu-zhengda/toggle/issues/new?template=feature.md)

[Contribute](CONTRIBUTING.md) · [Release notes](CHANGELOG.md) · [Security](SECURITY.md) · [MIT license](LICENSE)
