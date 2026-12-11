# Thataway

macOS menu-bar app: point at anything on screen and ask a model about it.

## Commands

- `make test` runs the unit tests.
- `make run` builds, signs, and launches `build/Thataway.app`.
- `make stop` quits the running app.

## Layout

- `Sources/ThatawayCore` holds logic with no UI. Everything here has tests.
- `Sources/Thataway` holds the AppKit and SwiftUI app.
- `scripts/bundle.sh` assembles and signs the app bundle.

## Rules

- No third-party dependencies.
- Launch the app with `make run`, never `swift run`. macOS grants Accessibility
  to the signed bundle, not to the bare binary.
- The chat panel must never activate Thataway. Do not call `NSApp.activate`
  outside the settings window.
- Accessibility calls run on `ElementReader`'s queue, never on the main thread.
