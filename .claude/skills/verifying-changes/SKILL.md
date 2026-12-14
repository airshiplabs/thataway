---
name: verifying-changes
description: Verifies a change to Wield end to end before a pull request and collects the evidence. Runs the unit tests, the release-script checks, the site checks in headless Chrome, and the app scenarios that drive the real signed app with real pointer and key events, then proves the changed behaviour itself. Use when the user says "verify this", or before opening or updating any pull request in this repo, or when asked for proof that a change works.
---

# Verifying changes

A change is verified when a check that can fail has run against the built
thing and you have read what it produced. Passing unit tests alone are not
that.

1. List the changed paths: `git diff --name-only origin/main...HEAD` plus
   `git status --short`.
2. Run every verifier the paths call for. When unsure, run `make verify`.

   | Changed | Run | Takes |
   | --- | --- | --- |
   | `Sources/`, `Package.swift`, `Resources/`, `scripts/bundle.sh` | `make test` and `make verify-app` | 2 min |
   | Pointing, the overlay label, or the captured text | also `make e2e` | 1 min |
   | `site/` | `make verify-site` | 20 s |
   | `scripts/*.sh`, `CHANGELOG.md` | `make verify-scripts` | 10 s |
   | `scripts/verify/`, `Sources/Wield/TestHooks/`, `Sources/WieldFixture/` | `make verify` and the negative control in step 6 | 3 min |

   `make verify-app` and `make e2e` take the pointer and keyboard. Say so
   before you start one. `make e2e` also quits the running Wield and starts
   it again afterward; `AGENTS.md` describes it. Each verifier exits 0 for pass, 1 for a failed
   check, 2 when a check could not run.

   `make e2e` quits every running Wield, whichever worktree started it. List
   them first with `pgrep -lf 'MacOS/Wield$'`.

   When one runs from another worktree, ask the user for the run before the
   pull request is opened: an unchecked `make e2e` box in the test plan
   fails the pull request's `task-list-completed` check until the run has
   happened.

   Other worktrees can run their verifiers at the same time as yours. The
   parts that drive the pointer wait for each other, so a run can print
   `Waiting for the desktop: ...` and sit for a few minutes. Let it wait. Do
   not stop the run it names, and do not delete `/tmp/wield-desktop.lock`.
   If it gives up after 15 minutes with exit 2, the named worktree has a
   session left up: tell the user, and stop it only if you started it.
3. Prove the changed behaviour itself. The standing scenarios cover what the
   app did before your change. For new or changed behaviour, do one of:
   - Add checks to a scenario in `scripts/verify/app.py`, or a check to
     `site.py` or `scripts.py`. Prefer this. See the `driving-the-app` skill.
   - Drive it by hand with `scripts/verify/wieldctl` and save the commands,
     the `state` output, and a screenshot.

   When practical, show the check failing without the change: revert the
   changed lines, run the one scenario, see FAIL, and restore them.
4. Read the evidence. Each run prints the path of its `report.md` under
   `build/verify/evidence/<UTC time>-<commit>-<app|site|scripts>/`. Open the
   report and every picture in `screens/` and look at them. A check can pass
   while the picture shows something wrong: clipped text, a panel off the
   screen, the wrong window outlined.
5. A FAIL is a finding. Find the cause in the app or the check and fix it.
   Never edit an expectation to match output you have not explained. A
   BLOCKED check names what to fix (a permission, the network, a missing
   tool). Fix it or report the check as not run.
6. After changing the verify tooling itself, break one expectation on
   purpose, confirm the run reports FAIL and exits 1, and undo it.

   A change to the desktop lock, the shared app copy, or anything else two
   worktrees share also gets one `make` target run in three worktrees at
   once: `git worktree add` two more at `HEAD`, start all three together,
   and compare the `Desktop` rows of the three app reports.

   No two may hold the lock at the same time. Remove the two worktrees
   afterward.
7. Report in the pull request body, under `## Verification`:
   - One line per verifier: verdict, counts, commit, and the working-tree
     hash from the report header.
   - The new checks you added, by name, or the `wieldctl` transcript.
   - Two or three pictures that show the changed behaviour. Evidence folders
     are not committed.
   - The report's "Not covered by this run" items that your change touches,
     each marked "not verified", with why. Never imply they passed.

## Rules

- The evidence must come from the commit you are shipping. Rerun after the
  last code change; a report whose commit or working-tree hash differs from
  `HEAD` proves nothing about `HEAD`.
- Do not answer a macOS permission or Keychain dialog for the user. Stop and
  say which dialog is waiting.
- Other sessions may be running Wield from other worktrees. Never
  `pkill -x Wield`. `scripts/verify/session.py down` stops only what it
  started.
