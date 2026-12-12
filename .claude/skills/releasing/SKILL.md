---
name: releasing
description: Releases Wield. Picks the next version from the commits since the last tag, cuts the changelog entry in a pull request, signs and pushes the tag with scripts/release.sh, and watches the Release workflow publish the app to GitHub Releases. Use when the user says "release Wield", or explicitly asks to cut, tag, or publish a release. Never infer from merged work or passing checks.
---

# Releasing

`scripts/release.sh` signs and pushes the tag. `.github/workflows/release.yml`
builds, signs, notarizes, and publishes the app from that tag, with the
version's `CHANGELOG.md` section as the release notes. Never build the release
on this machine.

1. Run `scripts/release.sh -n patch`. Line one is a tag; the rest are the
   commits on `origin/main` since the last tag. If it stops with "no commits",
   say so and stop.
2. Pick the bump from the commit subjects, unless the user named one:
   - `!` after the type, or `BREAKING CHANGE` in a body: `major`. While the
     last version is 0.x, use `minor`.
   - Any `feat`: `minor`.
   - Otherwise: `patch`.
3. Run `scripts/release.sh -n <bump>` to get the tag. The version is the tag
   without its `v`.
4. On a new branch from `origin/main`, compare `## [Unreleased]` in
   `CHANGELOG.md` with the commit list. Add a bullet for each change a user
   of the app would notice that has none. Leave out docs, site, CI, and
   refactors.
5. Run `scripts/cut-changelog.sh <version>`. Show the user
   `scripts/release-notes.sh <version> < CHANGELOG.md`: these are the release
   notes.
6. Commit only `CHANGELOG.md` and open a pull request titled
   `docs: add the changelog entry for <version>`. Merging it is the user's
   approval to release. Never merge it yourself.
7. When the user says it merged, run `scripts/release.sh <bump>`. A pushed
   tag is public and is never moved.
   - If it stops because `origin/main` has commits after the changelog entry,
     go back to step 4 for those commits and edit the cut section in a new
     pull request.
   - If it stops on the signature, report the error and stop. Never push an
     unsigned tag.
8. Find the run: `gh run list --workflow release.yml --branch <tag> --limit 1
   --json databaseId,status,url`. Watch it in the background with
   `gh run watch <id> --exit-status`. Notarization takes most of the time.
9. On success, run `gh release view <tag> --json url,assets`. The assets must
   hold `Wield-<version>.zip`. Report the release URL.
10. On failure, run `gh run view <id> --log-failed` and report the step, the
    cause, and the fix.
    - A failure outside the code, such as a notarization timeout: run
      `gh run rerun <id> --failed` and watch again.
    - A failure in the code: land the fix through a pull request, then
      release the next `patch`. Leave the failed tag where it is.
