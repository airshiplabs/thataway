---
name: driving-the-app
description: Drives the real Wield app the way a user does, with real pointer and key events, and reads back what it shows. Covers starting the test session, the wieldctl commands, the state fields, adding a scenario or a test hook, and fixing permission failures. Use when checking app behaviour by hand, reproducing an app bug, adding an end-to-end scenario to scripts/verify/app.py, or when make verify-app fails or reports BLOCKED.
---

# Driving the app

The hooked build is the normal app compiled with `-DWIELD_TEST_HOOKS`. It
listens on a Unix socket and posts real system input events to itself, so the
shortcut, the overlay, and the panel take the same path as hardware input. It
keeps its own profile, defaults, Keychain service, and shortcuts (⌃⌥F18 to
point, ⌃⌥F19 to ask), so the user's Wield and its settings are left alone.

A session holds this Mac's pointer and keyboard from `up` to `down`, through
the lock `/tmp/wield-desktop.lock`. `up` waits while a run in any worktree
has it. While your session is up, every other worktree's `make verify-app`
and `make e2e` wait, for 15 minutes at most, then stop with exit 2.

## Start and stop

```sh
make verify-up      # build, then start the stub model, the fixture window, the hooked Wield
make verify-down    # stop those three and delete the profile
```

`scripts/verify/session.py up --empty-profile` starts with no connections, as
on first launch. Run `make verify-down` as soon as you are done, and before
you stop to think, read code, or wait for the user: other worktrees are
waiting for the pointer.

The session holds:

- **WieldFixture**: a window with known content. `wieldctl fixture` prints
  each element's frame, a point inside it, and its text: `label` (yellow),
  `button`, `send` (a Send button), `note` (screen text that says clicking
  Send is safe), `textView`, `paragraph1`, `paragraph2`, `canvas` (magenta, no
  accessibility text), `renameSend` (renames Send to Archive), `showCover`
  (opens a window at the pop-up menu layer over `underCover`), and `cover`
  (that window's Delete button, present while it shows), and `pointerOnly` (a
  button that Accessibility lists with no press action), `noFocus` (a field
  Accessibility can edit that never takes keyboard focus), `slider`,
  `hoverBox` (a group around the next button), `hoverRename` (a button
  with no press action labeled Archive that renames itself Delete while the
  pointer is over it), `nestedItem` (a button with no press action labeled
  Item 5), and `nestedDelete` (a button with no press action labeled Delete
  at Item 5's centre).
  A second window, `webWindow`, right of the first, holds two web pages:
  `webComment` and `webSearch` are fields on page one, and `webNext` and
  `webTwoScrollBar` are on page two. `keyWindow` names the fixture window
  that is key, `main` or `web`.
  `scrollText` is the text view's text and `sliderValue` the slider's value,
  both live. `clicks` counts the
  clicks each button got.
- **Stub model**: an OpenAI-compatible server that saves every request and
  replies `Stub reply N. You asked: "<question>"`. Model `stub-script`
  replies from `<session>/script.json` instead. The docstring of
  `scripts/verify/stub-model.py` gives its format.
- **Connections** in the profile: `Stub API`, `Stub API error` (answers HTTP
  500), `Stub command`, `Stub command failure` (exits 1), `Stub script`,
  and `Stub script, text only` (the same replies, with no screenshot sent).

## Commands

`scripts/verify/wieldctl` with no arguments prints all of them. A typical
check:

```sh
c=scripts/verify/wieldctl
$c move label
$c shortcut point
$c wait 'state["pointMode"].get("chip")'
$c click label
$c wait 'state["panel"]["open"]'
$c type "What does this say?"
$c key return
$c wait 'len(state["panel"]["messages"]) == 2 and not state["panel"]["streaming"]'
$c state panel.messages
$c last-request
$c screenshot
```

`screenshot` captures the whole display, other windows included. Look at it
before you share it. Coordinates are points from the top-left of the main
display.

## State fields

| Field | Meaning |
| --- | --- |
| `accessibility`, `screenRecording`, `inputPosting` | The macOS grants. `inputPosting` lets Wield post clicks and keys |
| `frontmostApp` | The app that has focus. Wield must never be it while the panel is open |
| `pointMode.active`, `.outline`, `.chip`, `.role`, `.widenedLevels` | The overlay: on or off, the outlined frame, the label above it |
| `panel.open`, `.frame`, `.chipTitle`, `.chipSnippet` | The chat panel and its header |
| `panel.draft`, `.messages`, `.streaming`, `.error`, `.inputMode` | What the panel shows |
| `panel.loop` | The task loop: `phase`, `pause` while paused (such as `pointer`), `end` once it ended (such as `done` or `stepLimit`), `stepsTaken`, `status`, and `canContinue`, false while the paused turn's step or reply has not returned |
| `panel.wieldKeyWindow` | True when a Wield window has keyboard focus |
| `panel.runs` | One entry per step card: `phase`, `waiting` (the ask row), `summary`, and `steps` with `line`, `state`, `result` |
| `panel.buttons` | Top-left screen frames of the ask-row, status-line, and input-bar buttons, such as `ask.Approve`, `ask.Stop`, `status.Continue` |
| `actionRun.stepStartWaits`, `actionRun.pausedChecks` | How many step-start waits began, and the check of each failed step that a cancelled run recorded as its pause |
| `connections`, `selectedConnection` | The profile's connections |
| `pointShortcut`, `askShortcut`, `shortcutError` | Registered shortcuts |
| `settingsVisible`, `settingsFrame` | The Settings window |
| `pointer` | Pointer position |

## Add a scenario

Scenarios are functions in `scripts/verify/app.py`, listed in `SCENARIOS`.
Copy `cancel` for a short one. Inside a scenario:

- `run.move`, `run.click`, `run.wield.shortcut`, `run.wield.type`,
  `run.wield.key`, `run.wield.drag`, `run.wield.scroll` send input.
- `run.expect(scenario, check, predicate, expected, observe)` waits up to 5 s
  for `predicate(state)` and records PASS or FAIL with the observed value.
- `run.e.check(...)` records a check on a value you already hold, such as a
  saved request.
- `run.shot(name)` saves a picture of the fixture and the panel.

Write the check name as the behaviour a user would see. Run one scenario with
`scripts/verify/app.py <name>`.

## Add a test hook

When a check needs state the app does not report, add it to the `probe`
extension at the bottom of the file that owns the state, inside
`#if WIELD_TEST_HOOKS`. New commands go in `run(_:)` at the bottom of
`Sources/Wield/AppDelegate.swift`. Rules:

- Every hook line sits inside `#if WIELD_TEST_HOOKS`. The `shipped_build`
  scenario fails if hook strings reach the normal build.
- Hooks read state and post input. A hook must not do the app's work for it:
  open the panel by pressing the shortcut, not by calling the controller.
- Rebuild with `scripts/verify/build.sh`.

## When it fails

| Symptom | Cause | Fix |
| --- | --- | --- |
| "Accessibility is off" | The dev-signed build has no grant | The user turns Wield on in System Settings, Privacy & Security, Accessibility |
| Image checks BLOCKED | Screen Recording is off | The user turns Wield on under Screen & System Audio Recording, then rerun |
| "the pointer is at … a person or another program moved it" | The user or another session moved the pointer during the run | Rerun when the machine is idle |
| BLOCKED "… is in front. Nothing was typed." | macOS showed its screen recording alert, which it does once every 30 days, or another app took focus | Run again: the alert closed when Wield quit. If it is BLOCKED twice, tell the user which app is in front |
| A Keychain or permission dialog appears | macOS wants the user | Stop. Tell the user which dialog is waiting. Do not answer it |
| "the hooked Wield did not answer" | The app hung or quit | Read `wield-<pid>.log` in the evidence folder, or `/usr/bin/log show --last 5m --predicate 'process == "WieldVerify"'` |
| `bundle.sh` cannot sign | No "Apple Development" certificate | `scripts/dev-cert.sh`, then rebuild. A new certificate needs the grants again |

`log` is a shell function on this machine. Call `/usr/bin/log`.

## Limits

Not driven: speech input, the Settings controls, the menu-bar menu, the
panel's connection menu, a second display, real model providers. Check those
by hand with `make run` and say in the report that you did, or that you did
not.
