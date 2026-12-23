# NotchApps

Opens another app's real window under the notch and puts it back afterwards.

Almost all of this is [Dropy](https://github.com/solnikhil/Dropy), under the MIT license in [`LICENSE`](LICENSE), taken at
commit `bfa99e82b635303ab2a8e41a7756a53575a1b1f6`. Thank you to its authors.

- `Sources/DropyCore`: rules and geometry, without windows. Its tests are in `SidekickTests/NotchApps`.
- `Sources/DropyStageShim`: the private CoreGraphics classes for a hidden display.
- `Sources/NotchApps`: the windows and the animation studio. `NotchApps.swift`, `NotchAnimations.swift` and
  `HiddenScreens.swift` are Sidekick's own, and the only parts the app talks to.

## What is different from Dropy

- Left out: its app delegate, settings window, welcome screens, updater, own shortcuts and hover trigger, tabs, and
  hiding the Dock. Sidekick has its own.
- `NotchApps.swift` replaces the app delegate, and `NotchAnimations.swift` its animation settings.
- Files, preferences, notifications and log lines have Sidekick's names, so both apps can be installed at once.
- Texts are in Sidekick's style. Animation files and share codes are the same as Dropy's.
- Any app can be opened, not only favorites.
- An app with a single window opens it without asking, even if the window it remembered is gone.
- Compiled in Swift 5 mode, like the app (`Package.swift` says why that matters).
