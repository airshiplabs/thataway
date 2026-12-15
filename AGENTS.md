# Wield

macOS menu-bar app: point at anything on screen and ask a model about it.

## Commands

- `make test` runs the unit tests.
- `make run` builds, signs, and launches `build/Wield.app`.
- `make stop` quits the running app.
- `make run` and `make stop` quit every running Wield, whichever worktree
  started it: `stop` is `pkill -x Wield`. The hooked `WieldVerify` that the
  verifiers start is not affected.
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
- `Sources/Wield/Act` posts Wield's clicks, keys, and scrolls
  (`InputPoster`) and watches for the user's own input (`InputWatcher`).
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
Last, it selects a sentence in Safari and checks the shortcut starts with it
highlighted, then closes the fixture tab.

- It takes over the pointer for about 30 seconds. Keep hands off the keyboard
  and mouse, and leave the fixture window uncovered.
- An agent tells the user before each run that it is about to take the
  pointer. The shortcut, pointer moves, and clicks go to the whole desktop,
  so input from a person during a run lands in the wrong place.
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
- Run `make e2e` yourself before reporting a change to pointing, the overlay
  label, or the captured text as done. `make test` covers `WieldCore` only and
  passes while the running app is wrong. A pull request's test plan cites
  `make e2e` checks, never a step that only a person can do.
- A pull request for a change a user would see carries before and after
  screenshots from `build/e2e`. They hold the fixture window only, so they
  show nothing else on the screen.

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
could not run. Those are the verifier scripts' own statuses. Run through
`make`, a failed verifier and a blocked one both end with `make`'s exit 2,
so take the verdict from the report. Read the report and look at the
pictures.

### Several worktrees at once

Every verifier can run in several worktrees at the same time.

- Builds, unit tests, the site checks, and the script checks overlap. Each
  uses its own build folder, port, browser profile, and temporary folder.
- A Mac has one pointer, one keyboard, and one frontmost app, so the parts
  that drive them go one at a time across all worktrees: each
  `make verify-app` session, a hand-driven session from `make verify-up` to
  `make verify-down`, and the `make e2e` driver. Each takes the lock
  `/tmp/wield-desktop.lock` and waits while another has it. A run that waits
  prints who holds the lock. After 15 minutes it stops with exit 2.
- The lock is released when its holder exits, however it exits. A session
  left up keeps it: run `scripts/verify/session.py down` in that worktree.
- The lock file's text names its last holder and stays after the lock is
  released. To see whether the lock is free, run
  `scripts/verify/with-desktop --wait 0 true`: exit 0 means free, exit 2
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
- Wield acts without a Run click. It asks before a step that sends, deletes,
  buys, or submits, or a step whose target it cannot read. An approval covers
  one step and the target Wield showed.
- Wield also asks before it types into a web page field for the first time
  in a task, and before it types into an app other than the one pointed at.
  Approving that first step also lets later steps type into the same field
  until the task ends.
- Wield asks before the first click, scroll, or key on each web page in a
  task, one Approve per page per task. Only Approve on that page ask approves
  the page. Approving another ask covers only its own step. A page whose
  address Wield cannot read is never approved. Page approval never covers
  typing into a field or any other ask.
- After a step in a task that can change a form, every later click or press
  on a button or a link in that task asks. Only the steps that
  `TaskLoop.changesNoFormValue` lists change no form. The flag stays set
  until the task ends, and a button click does not clear it.
- Every picture sent to the model shows only the windows of the app the user
  pointed at. Never send a picture of the whole display. Wield asks before
  any step in another app, because the model did not see that app.
- Only what Wield reads itself decides an ask. The model can add an ask and
  cannot remove one. User input outside the panel pauses a run, Esc stops it,
  and Wield never posts input onto its own windows.
