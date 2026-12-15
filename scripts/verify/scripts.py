#!/usr/bin/env python3
"""Usage: scripts.py

Checks the release scripts against a throwaway git repository in a temporary
directory, checks that every script parses, and checks the desktop lock
against a lock file of its own and that it refuses by default. Writes an evidence folder under
build/verify/evidence/. Nothing is fetched, tagged, or pushed in this
repository, and the pointer is not touched.

Exit status: 0 when every check passed, 1 when any failed, 2 when none failed
but some could not run."""

import datetime
import os
import pathlib
import shutil
import signal
import subprocess
import sys
import tempfile

import harness

SCRIPTS = harness.ROOT / "scripts"
SYSTEM_PYTHON = "/usr/bin/python3"
NOT_COVERED = [
    "The Release workflow on GitHub: signing with the Developer ID, notarization, publishing",
    "scripts/dev-cert.sh and scripts/make-icon.swift",
    "A push to the real origin: the release checks push to a bare repository on this disk",
]
CHANGELOG = """# Changelog

## [Unreleased]

### Added

- New thing.

## [1.2.3] - 2026-01-01

- Old thing.

## [1.0.0] - 2025-01-01
"""


def sh(*command, cwd=None, stdin=None):
    done = subprocess.run([str(part) for part in command], cwd=cwd, input=stdin, capture_output=True, text=True)
    return done.returncode, done.stdout.strip(), done.stderr.strip()


def shown(result):
    status, out, err = result
    return "exit %d\nstdout: %s\nstderr: %s" % (status, out or "(empty)", err or "(empty)")


def python_files():
    verify = SCRIPTS / "verify"
    return sorted(
        path for path in verify.iterdir()
        if path.is_file() and path.read_text().startswith("#!/usr/bin/env python3")
    )


def syntax(evidence):
    name = "syntax"
    for script in sorted(SCRIPTS.rglob("*.sh")):
        result = sh("sh", "-n", script)
        evidence.check(name, "sh -n %s" % script.relative_to(harness.ROOT), result[0] == 0, "exit 0", shown(result))
    broken = []
    for path in python_files():
        try:
            compile(path.read_text(), str(path), "exec")
        except SyntaxError as error:
            broken.append("%s: %s" % (path.name, error))
    evidence.check(
        name, "every Python script in scripts/verify compiles under Python %s" % sys.version.split()[0],
        not broken, "no syntax errors", broken or "%d files compile" % len(python_files()),
    )
    check = "every Python script in scripts/verify parses under %s" % SYSTEM_PYTHON
    if not pathlib.Path(SYSTEM_PYTHON).exists():
        evidence.blocked(name, check, "%s is missing. Install the Xcode command line tools." % SYSTEM_PYTHON)
        return
    result = sh(
        SYSTEM_PYTHON, "-c",
        "import ast, sys\nfor path in sys.argv[1:]: ast.parse(open(path).read(), path)\nprint(sys.version.split()[0])",
        *python_files(),
    )
    evidence.check(name, check, result[0] == 0, "exit 0", shown(result))


def release_notes(evidence):
    name = "release-notes"
    notes = SCRIPTS / "release-notes.sh"
    result = sh(notes, "Unreleased", stdin=CHANGELOG)
    evidence.check(
        name, "prints the Unreleased entries", result[:2] == (0, "### Added\n\n- New thing."),
        "exit 0, the Added heading and its bullet", shown(result),
    )
    result = sh(notes, "1.2.3", stdin=CHANGELOG)
    evidence.check(name, "prints one version's entries and nothing after them", result[:2] == (0, "- Old thing."), "exit 0, - Old thing.", shown(result))
    result = sh(notes, "9.9.9", stdin=CHANGELOG)
    evidence.check(
        name, "a version with no section stops with an error", result[0] == 1 and "## [9.9.9]" in result[2],
        "exit 1, an error naming ## [9.9.9]", shown(result),
    )
    result = sh(notes, "1.0.0", stdin=CHANGELOG)
    evidence.check(name, "a section with no entries stops with an error", result[0] == 1 and not result[1], "exit 1, no output", shown(result))
    result = sh(notes, stdin=CHANGELOG)
    evidence.check(name, "no version prints the usage", result[0] != 0 and "usage" in result[2], "non-zero exit, usage on stderr", shown(result))
    headings = [line for line in (harness.ROOT / "CHANGELOG.md").read_text().splitlines() if line == "## [Unreleased]"]
    evidence.check(
        name, "CHANGELOG.md has the exact heading cut-changelog.sh looks for", len(headings) == 1,
        'one line "## [Unreleased]"', "%d such lines" % len(headings),
    )


def copy_scripts(directory):
    (directory / "scripts").mkdir(parents=True)
    for script in ("release.sh", "release-notes.sh", "cut-changelog.sh"):
        shutil.copy2(SCRIPTS / script, directory / "scripts" / script)


def cut_changelog(evidence, directory):
    name = "cut-changelog"
    copy_scripts(directory)
    changelog = directory / "CHANGELOG.md"
    changelog.write_text(CHANGELOG)
    today = datetime.date.today().isoformat()
    result = sh(directory / "scripts/cut-changelog.sh", "1.3.0")
    cut = changelog.read_text()
    evidence.check(
        name, "moves the Unreleased entries under a dated heading for the version",
        result[0] == 0 and "## [Unreleased]\n\n## [1.3.0] - %s\n\n### Added\n\n- New thing.\n\n## [1.2.3]" % today in cut,
        "## [Unreleased], then ## [1.3.0] - %s holding the entries, then ## [1.2.3]" % today, cut,
    )
    result = sh(directory / "scripts/release-notes.sh", "1.3.0", stdin=cut)
    evidence.check(name, "release-notes.sh reads the new section back", result[:2] == (0, "### Added\n\n- New thing."), "exit 0, the entries", shown(result))
    result = sh(directory / "scripts/cut-changelog.sh", "1.4.0")
    evidence.check(
        name, "an empty Unreleased stops with an error and leaves the file alone",
        result[0] == 1 and changelog.read_text() == cut, "exit 1, CHANGELOG.md unchanged",
        shown(result) + ("\nfile unchanged" if changelog.read_text() == cut else "\nfile changed"),
    )


def release(evidence, directory):
    name = "release"
    work, origin = directory / "work", directory / "origin.git"
    release_script = work / "scripts/release.sh"

    def git(*arguments):
        result = sh("git", *arguments, cwd=work)
        if result[0] != 0:
            raise harness.Failure("git %s: %s" % (" ".join(str(a) for a in arguments), result[2]))
        return result[1]

    def commit(subject, path=None, text=None):
        if path:
            (work / path).write_text(text)
        git("add", "-A")
        git("commit", "-m", subject)
        git("push", "origin", "main")

    def origin_tags():
        return sh("git", "tag", "--list", cwd=origin)[1].split()

    work.mkdir(parents=True)
    sh("git", "init", "--bare", "--initial-branch=main", origin)
    git("init", "--initial-branch=main")
    git("remote", "add", "origin", origin)
    copy_scripts(work)

    for arguments in ([], ["-n", "sideways"]):
        result = sh(release_script, *arguments, cwd=work)
        evidence.check(
            name, "release.sh %s prints the usage" % (" ".join(arguments) or "with no arguments"),
            result[0] == 2 and "usage: scripts/release.sh" in result[2], "exit 2, usage on stderr", shown(result),
        )

    if not sh("git", "config", "--get", "user.signingkey", cwd=work)[1]:
        evidence.blocked(name, "release.sh picks, signs, and pushes the next tag", "git has no user.signingkey. Set up commit signing and run again.")
        return

    commit("feat: first version", "CHANGELOG.md", CHANGELOG.replace("### Added\n\n- New thing.\n\n", ""))
    git("tag", "-s", "v1.2.3", "-m", "1.2.3")
    git("push", "origin", "refs/tags/v1.2.3")

    result = sh(release_script, "-n", "patch", cwd=work)
    evidence.check(
        name, "with nothing new since the last tag it stops", result[0] == 1 and "no commits since v1.2.3" in result[2],
        "exit 1, an error naming v1.2.3", shown(result),
    )

    commit("fix: a bug", "app.txt", "fix\n")
    fix = git("log", "-1", "--oneline")
    for bump, tag in (("patch", "v1.2.4"), ("minor", "v1.3.0"), ("major", "v2.0.0")):
        result = sh(release_script, "-n", bump, cwd=work)
        evidence.check(
            name, "-n %s prints %s and the commits since v1.2.3" % (bump, tag),
            result[:2] == (0, "%s\n%s" % (tag, fix)), "exit 0, %s, then %s" % (tag, fix), shown(result),
        )
    evidence.check(name, "-n creates no tag", origin_tags() == ["v1.2.3"], ["v1.2.3"], origin_tags())

    result = sh(release_script, "patch", cwd=work)
    evidence.check(
        name, "without a changelog entry for the version it stops before tagging",
        result[0] == 1 and "## [1.2.4]" in result[2] and origin_tags() == ["v1.2.3"],
        "exit 1, an error naming ## [1.2.4], no new tag", shown(result) + "\ntags on origin: %s" % origin_tags(),
    )

    changelog = work / "CHANGELOG.md"
    changelog.write_text(changelog.read_text().replace("## [Unreleased]\n", "## [Unreleased]\n\n- Fixed a bug.\n", 1))
    sh(work / "scripts/cut-changelog.sh", "1.2.4")
    commit("docs: changelog for 1.2.4")
    commit("fix: another bug", "app.txt", "more\n")
    result = sh(release_script, "patch", cwd=work)
    evidence.check(
        name, "with a commit after the changelog entry it stops before tagging",
        result[0] == 1 and "commits after the changelog entry" in result[2] and origin_tags() == ["v1.2.3"],
        "exit 1, an error about commits after the entry, no new tag", shown(result) + "\ntags on origin: %s" % origin_tags(),
    )

    commit("docs: add the second fix to 1.2.4", "CHANGELOG.md", changelog.read_text().replace("- Fixed a bug.\n", "- Fixed a bug.\n- Fixed another bug.\n"))
    result = sh(release_script, "patch", cwd=work)
    evidence.check(
        name, "with the changelog entry as the newest commit it pushes the tag",
        result[:2] == (0, "v1.2.4") and origin_tags() == ["v1.2.3", "v1.2.4"],
        "exit 0, v1.2.4, and v1.2.4 on origin", shown(result) + "\ntags on origin: %s" % origin_tags(),
    )
    signature = sh("git", "tag", "-v", "v1.2.4", cwd=work)
    evidence.check(name, "the pushed tag carries a valid signature", signature[0] == 0, "git tag -v exits 0", shown(signature))
    points_at = (git("rev-parse", "v1.2.4^{commit}"), git("rev-parse", "origin/main"))
    evidence.check(name, "the tag points at the newest commit on origin/main", points_at[0] == points_at[1], points_at[1], points_at[0])


def desktop_permit(evidence, directory):
    directory.mkdir(parents=True)
    marker = directory / "ran"
    environment = {key: value for key, value in os.environ.items() if key != harness.DESKTOP_PERMIT}
    result = subprocess.run(
        [SCRIPTS / "verify/with-desktop", "--lock", directory / "lock", "touch", marker],
        env=environment, capture_output=True, text=True,
    )
    evidence.check(
        "desktop-permit", "without WIELD_TAKE_DESKTOP=1 nothing runs, whichever lock file is named",
        result.returncode == 2 and not marker.exists() and "does not run here" in result.stderr,
        "exit 2, the command not run, and the reason on stderr",
        "exit %d, command ran=%s: %s" % (result.returncode, marker.exists(), result.stderr.strip()),
    )


def desktop_lock(evidence, directory):
    name = "desktop-lock"
    directory.mkdir(parents=True)
    lock, log = directory / "lock", directory / "log"
    with_desktop = [
        "env", "%s=1" % harness.DESKTOP_PERMIT, str(SCRIPTS / "verify/with-desktop"), "--lock", str(lock),
    ]

    step = 'echo "start $0" >> "$1"; sleep 0.5; echo "end $0" >> "$1"'
    runs = [
        subprocess.Popen(with_desktop + ["sh", "-c", step, label, str(log)], stderr=subprocess.DEVNULL)
        for label in "abc"
    ]
    statuses = [run.wait() for run in runs]
    lines = log.read_text().splitlines()
    turns = list(zip(lines[0::2], lines[1::2]))
    evidence.check(
        name, "three runs started together hold the lock one at a time",
        statuses == [0, 0, 0]
        and sorted(turns) == [("start %s" % label, "end %s" % label) for label in "abc"],
        "each start followed by its own end, three times, all exit 0",
        "exits %s, order: %s" % (statuses, ", ".join(lines)),
    )

    holder = subprocess.Popen(with_desktop + ["sleep", "30"], start_new_session=True)
    try:
        harness.wait_for("the holder to take the lock", lambda: "sleep in" in lock.read_text())
        result = sh(*with_desktop, "--wait", "0.5", "true")
        evidence.check(
            name, "a run that waits too long exits 2 and names the holder",
            result[0] == 2 and "sleep in %s (pid %d" % (harness.ROOT, holder.pid) in result[2],
            "exit 2, stderr naming sleep in %s (pid %d" % (harness.ROOT, holder.pid), shown(result),
        )
    finally:
        os.killpg(holder.pid, signal.SIGKILL)
        holder.wait()
    result = sh(*with_desktop, "--wait", "0", "true")
    evidence.check(name, "a killed holder leaves the lock free", result[0] == 0, "exit 0 with no wait", shown(result))

    result = sh(*with_desktop, "sh", "-c", "exit 7")
    evidence.check(name, "the command's exit status is passed on", result[0] == 7, "exit 7", shown(result))

    driver = "exec scripts/verify/with-desktop "
    evidence.check(
        name, "scripts/e2e.sh starts its driver through with-desktop",
        driver in (SCRIPTS / "e2e.sh").read_text(), "a line starting %s" % driver.strip(),
        [line for line in (SCRIPTS / "e2e.sh").read_text().splitlines() if line.startswith("exec")],
    )


def attempt(evidence, name, body):
    try:
        body()
    except Exception as error:
        evidence.check(name, "the checks ran to the end", False, "no error", "%s: %s" % (type(error).__name__, error))


def main():
    evidence = harness.Evidence("scripts", NOT_COVERED)
    attempt(evidence, "syntax", lambda: syntax(evidence))
    attempt(evidence, "release-notes", lambda: release_notes(evidence))
    with tempfile.TemporaryDirectory(prefix="wield-verify-scripts.") as temporary:
        directory = pathlib.Path(temporary)
        attempt(evidence, "cut-changelog", lambda: cut_changelog(evidence, directory / "cut"))
        attempt(evidence, "release", lambda: release(evidence, directory / "release"))
        attempt(evidence, "desktop-permit", lambda: desktop_permit(evidence, directory / "desktop-permit"))
        attempt(evidence, "desktop-lock", lambda: desktop_lock(evidence, directory / "desktop-lock"))
    return evidence.write()


if __name__ == "__main__":
    sys.exit(main())
