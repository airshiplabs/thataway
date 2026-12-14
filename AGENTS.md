# Wield

macOS menu-bar app: point at anything on screen and ask a model about it.

## Commands

- `make test` runs the unit tests.
- `make run` builds, signs, and launches `build/Wield.app`.
- `make stop` quits the running app.
- `make e2e` builds the app and checks it end to end. See below.
- `scripts/release.sh <major|minor|patch>` signs and pushes the next version
  tag. Add `-n` to print the tag and its commits without tagging.
- `scripts/cut-changelog.sh <version>` moves the `## [Unreleased]` entries in
  `CHANGELOG.md` to a section for that version.
- `make verify` runs every end-to-end check. See Verify below.

## Layout

- `Sources/WieldCore` holds logic with no UI. Everything here has tests.
- `Sources/Wield` holds the AppKit and SwiftUI app.
- `scripts/bundle.sh` assembles and signs the app bundle.
- `Sources/WieldE2E` is the end-to-end driver. `Tests/EndToEnd/fixture.html`
  is the page it points at.
- `Sources/Wield/Trace.swift` writes what Wield shows and sends to a file, for
  the driver to read.
- `.github/workflows/release.yml` builds, notarizes, and publishes the app
  when a `v*` tag is pushed. Releases are never built on a local Mac.
- `.claude/skills/releasing` is the agent skill that runs a release.
- `Sources/Wield/TestHooks` and the `#if WIELD_TEST_HOOKS` blocks are the
  test hooks: a control socket, real input events, and state readers.
- `Sources/WieldFixture` is the window with known content that the app
  checks point at.
- `scripts/verify` holds the verifiers, the stub model, and `wieldctl`.
- `site/` is the website at getwield.ai. Vercel serves it and runs the
  domain's DNS (nameservers `ns1.vercel-dns.com`, `ns2.vercel-dns.com`). The
  repo holds no Vercel config; deploys are set up in Vercel.

## End-to-end check

`make e2e` drives the built app as a person would. It presses ⌃⌥Space, moves
the real pointer over the fixture page in a Chromium-based browser, clicks,
types a question into the chat panel, and sends it to a command that saves
the prompt. It checks the label and outline Wield showed, the text Wield
captured, the prompt that reached the command, and the reply in the panel.

- It takes over the pointer for about 20 seconds. Keep hands off the keyboard
  and mouse, and leave the fixture window uncovered.
- It needs Accessibility for the terminal that runs it and for
  `build/Wield.app`, and Chrome, Chromium, Brave, or Edge in `/Applications`.
- It quits the running Wield, uses its own settings folder, and starts Wield
  again afterward if it was running. Your connections are not touched.
- Results go to `build/e2e`: `report.md`, `trace.jsonl`, `prompt.txt`, and a
  screenshot per step. Exit status is 0 when every check passes.
- To show a fix matters, build the app from the commit before it and run
  `WIELD_APP=<that Wield.app> make e2e`. The same checks must fail.
- A change to pointing, the overlay label, or the captured text gets a case in
  `Tests/EndToEnd/fixture.html` and a check in `Sources/WieldE2E/main.swift`.

Launch arguments set defaults for one launch: `-TraceFile <path>` turns on the
trace, and `-SupportDirectory <path>` replaces the folder that holds
`connections.json`.

## Verify

Before a pull request, follow the `verifying-changes` skill. Quote the
evidence in the pull request; name anything not verified.

- `make verify` runs the unit tests, then the three verifiers below. About
  3 minutes.
- `make verify-app` builds a hooked app and drives it with real pointer and
  key events against a fixture window and stub models. It takes the pointer
  and keyboard for about a minute.
- `make verify-site` checks `site/` in headless Chrome.
- `make verify-scripts` checks the release scripts in a throwaway repo.
- `make verify-up` and `make verify-down` start and stop a session to drive
  by hand with `scripts/verify/wieldctl`. See the `driving-the-app` skill.
- `make verify` does not run `make e2e`. Run `make e2e` as well for a change
  to pointing, the overlay label, or the captured text: it points at a real
  web page in a browser, which `make verify-app` does not.

Each verifier writes `build/verify/evidence/<UTC time>-<commit>-<name>/`
with `report.md`, `report.json`, pictures, the requests the stubs received,
and the app log. Exit 0 is pass, 1 is a failed check, 2 is a check that
could not run. Read the report and look at the pictures.

Skills: `verifying-changes` (start here), `driving-the-app`,
`verifying-the-site`.

## Rules

- Test hooks stay inside `#if WIELD_TEST_HOOKS`. `make app` and the release
  build never define it, and the `shipped_build` check fails if a hook
  reaches them.
- New or changed behaviour gets an end-to-end check in `scripts/verify` in
  the same pull request, or the pull request says why not.
- A change a user of the app would notice gets a bullet under
  `## [Unreleased]` in `CHANGELOG.md`, in the same pull request.
- No third-party dependencies.
- Launch the app with `make run`, never `swift run`. macOS grants Accessibility
  to the signed bundle, not to the bare binary.
- The chat panel must never activate Wield. Do not call `NSApp.activate`
  outside the settings window.
- Accessibility calls run on `ElementReader`'s queue, never on the main thread.
