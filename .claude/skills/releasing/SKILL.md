---
name: releasing
description: Releases Wield. Picks the next version from the commits since the last tag, signs and pushes the tag with scripts/release.sh, and watches the Release workflow publish the app to GitHub Releases. Use when the user says "release Wield", or explicitly asks to cut, tag, or publish a release. Never infer from merged work or passing checks.
---

# Releasing

`scripts/release.sh` signs and pushes the tag. `.github/workflows/release.yml`
builds, signs, notarizes, and publishes the app from that tag. Never build the
release on this machine.

1. Run `scripts/release.sh -n patch`. Line one is a tag; the rest are the
   commits on `origin/main` since the last tag. If it stops with "no commits",
   say so and stop.
2. Pick the bump from the commit subjects, unless the user named one:
   - `!` after the type, or `BREAKING CHANGE` in a body: `major`. While the
     last version is 0.x, use `minor`.
   - Any `feat`: `minor`.
   - Otherwise: `patch`.
3. Run `scripts/release.sh -n <bump>` and show the user the tag and the commit
   list. Wait for a yes. A pushed tag is public and is never moved.
4. Run `scripts/release.sh <bump>`. If it stops on the signature, report the
   error and stop. Never push an unsigned tag.
5. Find the run: `gh run list --workflow release.yml --branch <tag> --limit 1
   --json databaseId,status,url`. Watch it in the background with
   `gh run watch <id> --exit-status`. Notarization takes most of the time.
6. On success, run `gh release view <tag> --json url,assets`. The assets must
   hold `Wield-<version>.zip`. Report the release URL.
7. On failure, run `gh run view <id> --log-failed` and report the step, the
   cause, and the fix.
   - A failure outside the code, such as a notarization timeout: run
     `gh run rerun <id> --failed` and watch again.
   - A failure in the code: land the fix through a pull request, then release
     the next `patch`. Leave the failed tag where it is.
