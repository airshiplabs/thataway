---
name: verifying-changes
description: Verifies a change to Wield end to end before a pull request and collects the evidence. Runs the unit tests, the release-script checks, the site checks in headless Chrome, and the app scenarios, headless on the user's Mac and with real pointer and key events on a GitHub Mac, then proves the changed behaviour itself. Use when the user says "verify this", or before opening or updating any pull request in this repo, or when asked for proof that a change works.
---

# Verifying changes

A change is verified when a check that can fail has run against the built
thing and you have read what it produced. Passing unit tests alone are not
that.

1. List the changed paths: `git diff --name-only origin/main...HEAD` plus
   `git status --short`.
2. Run every verifier the paths call for. When unsure, run
   `make verify` here and the Desktop checks workflow on GitHub.

   | Changed | Run | Takes |
   | --- | --- | --- |
   | `Sources/`, `Package.swift`, `Resources/`, `scripts/bundle.sh` | `make test` and `make verify-app` here, then the workflow | 2 min, then the workflow run |
   | Pointing, the overlay label, or the captured text | also `make e2e` on GitHub | same workflow run |
   | `site/` | `make verify-site` | 20 s |
   | `scripts/*.sh`, `CHANGELOG.md` | `make verify-scripts` | 10 s |
   | `scripts/verify/`, `Sources/Wield/TestHooks/`, `Sources/WieldFixture/` | `make verify` here, the workflow, and the negative control in step 6 | workflow run |

   `make verify-app` runs headless on the user's Mac. The Desktop checks
   workflow runs it with real input, and runs `make e2e`, which refuses to
   run here. A
   pull request starts it. Before there is one, push the branch, which needs
   the user's go-ahead like any push, and start it yourself:

   ```sh
   gh workflow run desktop-checks.yml --ref <branch>
   gh run list --workflow desktop-checks.yml --branch <branch> --limit 1
   gh run download <run id> -n desktop-evidence -D build/desktop-evidence
   ```

   Never set `WIELD_TAKE_DESKTOP=1` unless the user asked, in this
   conversation, for real input on this Mac. Until the workflow has run,
   report what the headless report lists as not covered as not verified. Each verifier exits 0 for pass, 1 for a failed
   check, 2 when a check could not run.
3. Prove the changed behaviour itself. The standing scenarios cover what the
   app did before your change. For new or changed behaviour, do one of:
   - Add checks to a scenario in `scripts/verify/app.py`, or a check to
     `site.py` or `scripts.py`. Prefer this. See the `driving-the-app` skill.
   - Drive it by hand, headless, with `make verify-up` and
     `scripts/verify/wieldctl` and save the commands, the `state` output, and
     a screenshot.

   When practical, show the check failing without the change: revert the
   changed lines, run the one scenario, see FAIL, and restore them.
4. Read the evidence, downloaded for a workflow run. Each run prints the path
   of its `report.md` under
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
   once, headless: `git worktree add` two more at `HEAD`, start all three together,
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
