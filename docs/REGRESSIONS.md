# Regression checks

Run `swift test --filter InvariantTests` for the bounded checks below. They exercise the same models the app uses. They do not change system preferences, request elevated privileges, or write to audio devices.

| What is enumerated | Invariant |
| --- | --- |
| All 128 combinations of the seven availability flags | Each visible control has one location. Pins retain their slots. List and grid have the same keyboard order when expanded. |
| Every ordered pair of action and probe keys | The action gate and stale-read check agree about shared services. Every scene setting that can write a preference maps to a control. |
| All 16 modifier subsets with a letter, digit, and Space | Accepted shortcuts round-trip through storage. Bare keys, Shift alone, and Command alone cannot be recorded. |
| Each control in both states | Glyphs are distinct and available. The custom Bluetooth and AirDrop paths fit at menu and tile sizes. |
| All pairs of allowed, denied, undecided, and failed Automation results | Both Finder and System Events must grant access. |

## History and focused checks

The full `swift test` run includes the following regression families. The commit IDs point to the original change or the squash that contains it.

| History | Behavior to preserve | Where to look |
| --- | --- | --- |
| `bcc0ae2`, `402747f`, `264c054`, `4ff2d78` | Unsupported True Tone stays disabled, glyphs remain distinct, and the rocker keeps its transparent details. | InvariantTests, ToggleMarkTests |
| `5229cef`, `d09e1c7`, `63d476b` | Keep Awake requires every requested assertion. Look for Low Power Mode in custom profiles when absent from the live profile. Keep one parameterized administrator script and distinguish cancellation. | ControlsReliabilityTests, InvariantTests, LowPowerModeTests, SystemParsingTests |
| `f1a507c`, `aad19fd`, `2f7c808`, `ba2b7ab` | Drain both pipes, bound cancellation even with inherited descriptors, and keep logged-in system probes out of headless CI. | ShellTests, RefreshIndependenceTests, SystemControllerSmokeTests |
| `30900ab`, `d749e72` | Preserve a newer AirPods selection, reject stale reads, close a menu before dispatch, keep keyboard focus visible, and clear hover across window transitions. | AirPodsSelectionTests, RefreshIndependenceTests, PanelLayoutTests, PanelChromeTests, PanelCornersTests, SettingsWindowTests |
| `3e91f64`, `b7e04b1` | Restore timers after interruption, preserve manual changes and standalone Keep Awake, serialize links and require fresh reads and confirmations. | TemporarySessionTests, QuickControlsTests, ToggleLinkTests, LinkRunnerTests |
| `28488b6`, `f0dd7ed` | Check process identity at signal time, stop sampling on close, track all mute channels, bind writes to one device, and refuse ambiguous Focus targets. | EnergyTests, AudioReliabilityTests, ControlsReliabilityTests |
| `69f8ec2` | Preserve intervening changes during rollback and restore, retain unreadable settings for retry, batch Finder reloads, and exclude overlapping timer and panel edits. | SceneTests |
| `2d5c580`, `8b23dae` | Validate versions before packaging, plan exactly one release, preserve the cask target, and enforce the PR format. | `script/test-plan-release.sh`, `script/test-update-cask.sh`, `script/test-check-pull-request.sh`, `build-app.sh` |

The simulated tests cover the decisions around device changes and consent. Actual permission dialogs, private framework availability, and hardware event delivery still depend on macOS. The strict concurrency build and universal bundle check cover compiler and packaging regressions separately.

## Interruption and retry checks

- `SceneTests` enumerates all 45 original/target pairs across the ten settings with readable values. Matching values require zero writes. A changed value that becomes unreadable must remain the sole pending entry until recovery succeeds.
- At each of the 18 apply and restore writes in the starter scenes, the tests capture the saved record and replay it against a fresh simulated system. A later, unattempted setting and an already restored setting must both survive, even if their new value matches the scene target.
- If a value changes between snapshot and apply, activation stops and rolls back earlier attempts. Failed Finder, Dock, WindowManager and AirDrop reloads leave retry work. Once the saved value is restored, retrying the reload cannot write that value again. Temporary Finder changes follow the same rule.
- `RefreshIndependenceTests` checks notifications arriving during edits. `AudioReliabilityTests` moves the default device during a link read. `EnergyTests` checks that a reused process ID cannot hide an agent command or adopt older children.

These checks exercise saved records and simulated failures. They cannot guarantee disk persistence during power loss, or detect a change away and back between two system reads. macOS does not offer an atomic transaction across these settings.
