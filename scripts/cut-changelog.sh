#!/bin/sh
# Usage: scripts/cut-changelog.sh <version>
# Moves the entries under "## [Unreleased]" in CHANGELOG.md to a new
# "## [<version>] - <today>" section and leaves Unreleased empty.
# Exits 1 when Unreleased has no entries.
set -eu

version=${1:?usage: scripts/cut-changelog.sh <version>}
root=$(cd "$(dirname "$0")/.." && pwd)
changelog="${root}/CHANGELOG.md"

"${root}/scripts/release-notes.sh" Unreleased < "$changelog" >/dev/null

cut="${changelog}.cut"
awk -v heading="## [${version}] - $(date +%Y-%m-%d)" '
    { print }
    $0 == "## [Unreleased]" { print ""; print heading }
' "$changelog" > "$cut"
mv "$cut" "$changelog"
