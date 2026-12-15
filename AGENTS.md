# Wield

macOS menu-bar app: point at anything on screen and ask a model about it.

## Commands

- `make test` runs the unit tests.
- `make run` builds, signs, and launches `build/Wield.app`.
- `make stop` quits the running app.
- `make run` and `make stop` quit every running Wield, whichever worktree
  started it: `stop` is `pkill -x Wield`. The hooked `WieldVerify` that the
  verifiers start is not affected.
- `make e2e` builds the app and checks it end to end. It runs on a GitHub
  Mac, not on the user's. See below.
- `scripts/release.sh <major|minor|patch>` signs and pushes the next version
  tag. Add `-n` to print the tag and its commits without tagging.
- `scripts/cut-changelog.sh <version>` moves the `## [Unreleased]` entries in
  `CHANGELOG.md` to a section for that version.
- `make verify` runs every check that leaves the desktop alone. See Verify
  below.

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
- `.github/workflows/desktop-checks.yml` runs `make verify-app` and `make e2e`
  on a GitHub Mac, for pull requests and on demand.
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
Last, it selects a sentence in Safari and checks the shortcut starts with it
highlighted, then closes the fixture tab.

- It takes over the pointer and keyboard, so it runs on a GitHub Mac. See
  "Headless here, real input on GitHub" below.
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
- Get a passing `make e2e` from the Desktop checks workflow before reporting a
  change to pointing, the overlay label, or the captured text as done.
  `make test` covers `WieldCore` only and passes while the running app is
  wrong. A pull request's test plan cites `make e2e` checks, never a step that
  only a person can do.
- A pull request for a change a user would see carries before and after
  screenshots from the run's `build/e2e`. They hold the fixture window only, so they
  show nothing else on the screen.

Launch arguments set defaults for one launch: `-TraceFile <path>` turns on the
trace, and `-SupportDirectory <path>` replaces the folder that holds
`connections.json`.

## Verify

Before a pull request, follow the `verifying-changes` skill. Quote the
evidence in the pull request; name anything not verified.

- `make verify` runs the unit tests, `make verify-scripts`,
  `make verify-site`, and `make verify-app`. It never touches the pointer,
  keyboard, or front window.
- `make verify-app` builds a hooked app and drives it against a fixture
  window and stub models. On this Mac it runs headless. On a GitHub Mac it
  uses real pointer and key events.
- `make verify-site` checks `site/` in headless Chrome.
- `make verify-scripts` checks the release scripts in a throwaway repo.
- `make verify-up` and `make verify-down` start and stop a session to drive
  by hand with `scripts/verify/wieldctl`. See the `driving-the-app` skill.
- `make e2e` points at a real web page in a browser, which `make verify-app`
  does not.

Each verifier writes `build/verify/evidence/<UTC time>-<commit>-<name>/`
with `report.md`, `report.json`, pictures, the requests the stubs received,
and the app log. Exit 0 is pass, 1 is a failed check, 2 is a check that
could not run. Those are the verifier scripts' own statuses. Run through
`make`, a failed verifier and a blocked one both end with `make`'s exit 2,
so take the verdict from the report. Read the report and look at the
pictures.

### Headless here, real input on GitHub

The user is working on this Mac, so no check may take its pointer, keyboard,
or screen.

- `make verify-app` and `make verify-up` run headless here. Both apps' windows
  sit beneath the wallpaper, input goes straight to Wield's own windows, and
  nothing activates or records the screen. The run fails if a window comes
  into view or either app becomes active.
- A headless run does not cover real input events, focus staying with the app
  underneath, or screenshots. Its report says so. The workflow covers them.
- `make e2e` points at a real browser and cannot run headless, so it refuses
  to run here.
- `Sources/Wield/Desktop.swift` is the one place the app reads the pointer,
  shows a window, takes the keyboard, or activates. New code that does any of
  these goes through it, or a headless run reaches the user's desktop.
- The Desktop checks workflow runs `make verify-app` and `make e2e` on a
  GitHub Mac for every pull request that touches the app or the verifiers.
- Before there is a pull request, push the branch and run
  `gh workflow run desktop-checks.yml --ref <branch>`. It tests the pushed
  commit, not your working tree.
- `gh run download <run id> -n desktop-evidence -D build/desktop-evidence`
  fetches the reports and pictures.
- `WIELD_TAKE_DESKTOP=1` runs them with real input on this Mac. Only the user
  may ask for that, in the current conversation. An agent never sets it on its own.

### Several worktrees at once

Every verifier can run in several worktrees at the same time.

- Builds, unit tests, the site checks, and the script checks overlap. Each
  uses its own build folder, port, browser profile, and temporary folder.
- A Mac has one pointer, one keyboard, and one frontmost app, so the parts
  that drive them go one at a time across all worktrees. Headless sessions take
  turns too, because they share the app copy below: each
  `make verify-app` session, a hand-driven session from `make verify-up` to
  `make verify-down`, and the `make e2e` driver. Each takes the lock
  `/tmp/wield-desktop.lock` and waits while another has it. A run that waits
  prints who holds the lock. After 15 minutes it stops with exit 2.
- The lock is released when its holder exits, however it exits. A session
  left up keeps it: run `scripts/verify/session.py down` in that worktree.
- The lock file's text names its last holder and stays after the lock is
  released. To see whether the lock is free, run
  `WIELD_TAKE_DESKTOP=1 scripts/verify/with-desktop --wait 0 true`, which
  drives nothing: exit 0 means free, exit 2
  means held, and the message names the holder.
- The app report's `Desktop` rows show how long each session waited and when
  it held the lock.
- The hooked Wield runs from a copy at
  `~/Library/Caches/com.airshiplabs.wield.verify/Wield.app`, the same path in
  every worktree. The session copies it in and deletes it while it holds the
  lock. macOS shows an alert the first time an app records the screen from a
  path, and again every 30 days. One path means one alert per Mac, not one
  per worktree.
- An app run stops before it types anything when that alert, or any app but
  the fixture and Wield, is in front. It reports BLOCKED and exits 2. The
  alert closes when Wield quits, so the next run passes.
- A branch cut before the lock existed does not take it. Rebase it before
  running `make verify-app` or `make e2e` next to another worktree.
- `make e2e` still quits a Wield started from any worktree. It runs
  `build/Wield.app` from the worktree, so macOS shows the alert once per
  worktree, and it does not look for a dialog before it types.

Skills: `verifying-changes` (start here), `driving-the-app`,
`verifying-the-site`.

## Rules

- UI checks never take the user's pointer, keyboard, or screen unless the user
  asks for it. See "Headless here, real input on GitHub".
- Test hooks stay inside `#if WIELD_TEST_HOOKS`. `make app` and the release
  build never define it, and the `shipped_build` check fails if a hook
  reaches them.
- New or changed behaviour gets an end-to-end check in `scripts/verify` in
  the same pull request, or the pull request says why not.
- Anything that moves the pointer, types, or needs a window in front runs
  under `scripts/verify/with-desktop` or `harness.take_desktop()`. Anything
  else a verifier uses is its own: a free port, a temporary folder, a path
  under `build/`. No fixed port. A fixed path outside the worktree is
  touched only while holding that lock.
- A change a user of the app would notice gets a bullet under
  `## [Unreleased]` in `CHANGELOG.md`, in the same pull request.
- No third-party dependencies.
- Launch the app with `make run`, never `swift run`. macOS grants Accessibility
  to the signed bundle, not to the bare binary.
- The chat panel must never activate Wield. Do not call `NSApp.activate`
  outside the settings window.
- Accessibility calls run on `ElementReader`'s queue, never on the main thread.
- Before changing how `ElementReader` reads text or picks an element, print
  the accessibility tree the target app reports for that element and work
  from it. A tree's shape cannot be told from how the content looks: inline
  formatting, list markers, and wrapped text each change it.
