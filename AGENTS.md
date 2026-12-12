# Wield

macOS menu-bar app: point at anything on screen and ask a model about it.

## Commands

- `make test` runs the unit tests.
- `make run` builds, signs, and launches `build/Wield.app`.
- `make stop` quits the running app.
- `scripts/release.sh <major|minor|patch>` signs and pushes the next version
  tag. Add `-n` to print the tag and its commits without tagging.
- `scripts/cut-changelog.sh <version>` moves the `## [Unreleased]` entries in
  `CHANGELOG.md` to a section for that version.

## Layout

- `Sources/WieldCore` holds logic with no UI. Everything here has tests.
- `Sources/Wield` holds the AppKit and SwiftUI app.
- `scripts/bundle.sh` assembles and signs the app bundle.
- `.github/workflows/release.yml` builds, notarizes, and publishes the app
  when a `v*` tag is pushed. Releases are never built on a local Mac.
- `.claude/skills/releasing` is the agent skill that runs a release.
- `site/` is the website at getwield.ai. Vercel serves it and runs the
  domain's DNS (nameservers `ns1.vercel-dns.com`, `ns2.vercel-dns.com`). The
  repo holds no Vercel config; deploys are set up in Vercel.

## Rules

- A change a user of the app would notice gets a bullet under
  `## [Unreleased]` in `CHANGELOG.md`, in the same pull request.
- No third-party dependencies.
- Launch the app with `make run`, never `swift run`. macOS grants Accessibility
  to the signed bundle, not to the bare binary.
- The chat panel must never activate Wield. Do not call `NSApp.activate`
  outside the settings window.
- Accessibility calls run on `ElementReader`'s queue, never on the main thread.
