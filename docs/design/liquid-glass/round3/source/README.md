# Round 3 mockup source

Static Settings mockups rendered from the real PR #8 views (head 72d0514).

Build:
1. Create a SwiftPM executable target `Mock` (see Package.swift) with `Sources/Mock/`.
2. Copy all PR #8 sources from `Sources/Toggle/` except `ToggleApp.swift` into it.
3. Patch the copy only: make `SystemController` state `var` instead of `private(set) var`, and stub the live refresh / Accessibility / Automation probes so `Seed.swift` state is kept.
4. Add `Controls.swift`, `Variants.swift`, `Seed.swift`, `main.swift`.
5. `Mock panel-light out` and `Mock panel-dark out` host the real panel in a borderless window and write the capture rect; capture that region (`screencapture -R`) to `out/panel-light.png` / `out/panel-dark.png`. Then `Mock render out` writes the PNGs with ImageRenderer (scale 2).
