# Toggle

Toggle puts macOS system switches in the menu bar. Open the panel to change a
setting, see which device is active, or check how much time is left on a timer.

## Make the panel yours

Pin up to four favorites with the pin button or by right-clicking a control.
Drag favorites to rearrange them. They stay in the same positions in Grid and
List, even when a device is unavailable. Settings → Toggles lets you reorder
sections and controls, hide items, and see the result in a live preview.

A fresh layout starts with Keep Awake, Mute, AirDrop, and Hidden Files. An
existing custom order or hidden controls leave the favorites row empty until
you choose what to pin.

Click a grid tile to use it. The small arrow beside it opens its choices. In
List, click a switch to change it and the row or arrow to see its choices.
A checkmark means a switch is on. For Desktop Icons, Hidden Files, and File
Extensions, on always means shown.

## Controls

- **Wi-Fi and Bluetooth** control the system radios. Toggle warns before
  disconnecting Bluetooth devices.
- **AirDrop** switches between Off and Contacts Only. Choose Everyone explicitly
  from the visibility menu.
- **AirPods** connects or disconnects the selected pair. If several pairs are
  available and none is selected, the device picker opens first.
- **Mute and Mute Mic** control audio output and microphone mute natively via
  CoreAudio on devices with master mute or mute on every channel. Toggle never
  changes volume to simulate mute. The arrows open the output and input device pickers.
- **Dark Mode, Night Shift, and True Tone** control appearance and display warmth.
- **Keep Awake** prevents system sleep, display sleep, or both. Choose the
  default duration and available timer choices in Settings → General.
- **Low Power Mode, Do Not Disturb, and Stage Manager** control power, Focus,
  and window management. Do Not Disturb shows the live Focus state when
  readable and uses best-effort Control Center scripting to toggle.
- **Finder & Dock** controls desktop icons, hidden files, file extensions,
  and Dock auto-hide.
- **Actions** includes Presentation, Screen Saver, Lock Screen, and Sleep Display.
  The **More** menu holds Sleep Now, Clear Clipboard, Eject All Disks, Empty
  Trash with confirmation, and Quit.

Each control shows its own progress. Unrelated controls stay available.
Failures remain visible until dismissed, retried, or resolved.

## Scenes

Switch multiple settings at once from the Scenes strip at the top of the panel
(**Share**, **Focus**, and **Night** out of the box), or create custom scenes
from the Scenes drawer. Right-click any scene to pick a duration (`15m`, `30m`,
`1h`, `2h`, or `Indefinitely`).

Before changing anything, Toggle snapshots each setting's live state and only
writes settings that differ. Ending a scene — in one click, when its timer
expires, on quit, or after an unexpected exit — restores only what the scene
changed and leaves any manual overrides untouched. Scene Keep Awake uses its
own power assertion so standalone Keep Awake stays intact.

## Energy

The header shows how much power the Mac is drawing right now. On battery it
reads in battery percent per hour. On a desktop, or plugged in, it reads in
watts. Click it or press ⌘B to see where the power goes.

- The bar splits the total into coding agents, apps, and everything else
  (display, radios, and system work).
- The list ranks agents and apps. Claude Code, Codex, Cursor Agent, OpenCode,
  and Copilot CLI are recognized by name. The builds and tools an agent starts
  count toward the agent, not the terminal or app that hosts it.
- **Pause** stops an app for one minute, then lets it continue. Click again to
  resume sooner. It stops the app and the helpers inside the app's own bundle.
  Shells, command-line tools, and system services working for the app keep
  running, and so does anything that was already suspended. **Quit** asks the
  app to quit, so it can still offer to save. Terminal agents, and apps started
  from a terminal, are listed without these buttons.
- **Low Power Mode** is on the same page when the Mac supports it.

The figures are estimates from the energy macOS bills to each process, and need
Apple silicon. Toggle measures only while its panel is open, keeps no history,
and sends nothing off the Mac. When the per-process estimates add up to more
than the measured draw, they are scaled down to fit it. If Toggle exits while an
app is paused, the app resumes the next time Toggle launches. Hide the reading under
Settings → General.

## Temporary changes

Use the arrow on Dark Mode, Desktop Icons, or Hidden Files to change the
setting for 15 minutes, 30 minutes, 1 hour, 2 hours, or until 8 AM tomorrow.
Click the active timer to restore the original setting early, or choose
**Keep Current Setting** to cancel restoration.

**Presentation** lets you pick how long to hide desktop icons and prevent
system and display sleep. It leaves an existing Keep Awake timer intact.
Finder changes can restart Finder. Use **More** to end a timer even when its
control is hidden.

Toggle checks the current value before restoring a change and leaves manual
overrides alone. Timers end on normal quit. If the Mac sleeps past a deadline,
Toggle checks again on wake. After an unexpected exit, Toggle tries to restore
pending changes the next time it launches. A failed restore offers a retry.

## Keyboard

Record an optional system-wide shortcut under Settings → General → Open Toggle.
No shortcut is registered by default. Escape cancels recording and Delete
clears the shortcut.

| While the panel is open | Action |
| --- | --- |
| 1–4 | Use the corresponding favorite |
| Arrow keys | Move focus or navigate a menu |
| Space | Use the focused control |
| Return | Open choices, select an option, or use a control without choices |
| Escape | Go back or dismiss the panel |
| ⌘1 and ⌘2 | Switch to Grid and List |
| ⌘E | Edit favorites |
| ⌘B | Open Battery or Energy |
| Space, on a Battery or Energy row | Pause or resume the app |
| Delete, on a Battery or Energy row | Quit the app |
| ⌘, | Open Settings |
| ⌘Q | Quit Toggle |

## Links

Links are off by default. Enable **Settings → General → Links**, then
right-click a control and choose **Copy Link**. Use the link in Shortcuts,
Raycast, a Stream Deck button or a script to run the control without opening
the panel. Once enabled, any app or website that opens a `toggle://` URL
can request a change.

```sh
open -g "toggle://dark-mode"                   # the same as a click
open -g "toggle://wifi/off"                    # does nothing if Wi-Fi is already off
open -g "toggle://keep-awake/on?minutes=90"    # stay awake for 90 minutes
open -g "toggle://hidden-files/on?minutes=15"  # show hidden files, restore after 15 minutes
open -g "toggle://presentation/on?minutes=60"
open -g "toggle://airdrop/everyone"
open -g "toggle://lock-screen"
```

A link is `toggle://<control>/<state>?minutes=<n>`. State and minutes are optional except for Presentation.

| Part | Values |
| --- | --- |
| Control | `wifi`, `bluetooth`, `airdrop`, `airpods`, `dark-mode`, `night-shift`, `true-tone`, `mute`, `mute-mic`, `keep-awake`, `low-power-mode`, `do-not-disturb`, `stage-manager`, `desktop-icons`, `hidden-files`, `file-extensions`, `dock-auto-hide`, `presentation`, `screen-saver`, `lock-screen`, `sleep-display`, `sleep-now`, `clear-clipboard`, `eject-all-disks`, `empty-trash` |
| State | `on`, `off`, or `toggle`. AirDrop also takes `contacts` and `everyone`. Actions and Do Not Disturb take no state. Presentation takes `on` with minutes, or `off`. |
| Minutes | 1 to 1440, with `keep-awake/on`, `presentation/on`, and `on` or `off` for `dark-mode`, `desktop-icons`, and `hidden-files` |

Toggle reads the control from macOS before it acts, so `on` and `off` are safe
to repeat. Toggle asks first for Wi-Fi, AirDrop, Low Power Mode, Bluetooth off
and all one-shot actions such as Lock Screen, Clear Clipboard and Empty Trash.
Other links can run without confirmation.

Toggle accepts up to 16 links at a time and processes them in order. Cancelling
a link prompt drops queued links and pauses new ones until links stay quiet for
a few seconds. Toggle reports overflow, unknown links and failed changes in the
panel. If a timer failed to restore a setting, retry the restore before starting
another timer for it. Toggle refuses a timed link while a scene holds the same
setting. Links cannot start or end scenes.

## Install

Via Homebrew (from a private tap):

```sh
brew install --cask lu-zhengda/tap/toggle
```

Or build from source (see below), then move `build/Toggle.app` to `/Applications`.

Open Toggle’s native Settings window (gear or ⌘,) for Launch at Login, update checks,
Keep Awake durations, toggle order, and permission shortcuts.

## Permissions

macOS gates a few toggles behind privacy approvals — click Allow on first use:

- **Automation** (Finder, System Events) — Eject All Disks, Empty Trash, Do Not Disturb, and the Dark Mode fallback
- **Accessibility** — Do Not Disturb
- **Bluetooth** — Bluetooth toggle and AirPods connect

Low Power Mode changes use macOS administrator authorization because the system
tool that applies them requires root access. Toggle never stores the password.

## Build from source

Requires a recent Xcode / Swift toolchain.

```sh
./script/lint-secrets.sh           # scan all local Git refs with Gitleaks 8.30.1
swift test                         # run parser/process tests
./build-app.sh                     # universal arm64 + x86_64 app
./script/build_and_run.sh --verify # rebuild, launch, verify
```

When a Developer ID certificate is installed, `build-app.sh` signs the
bundle with that identity, Hardened Runtime, and the Apple Events entitlement.
CI or contributors without the certificate receive an ad-hoc signed build.
Set `TOGGLE_CODESIGN_IDENTITY=-` to request ad-hoc signing explicitly.

## License

MIT — see [LICENSE](LICENSE). Use at your own risk; several toggles rely on
private system frameworks and may need adjustment across macOS versions.
