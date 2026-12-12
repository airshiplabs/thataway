#!/bin/sh
# Usage: scripts/release-notes.sh <version> < CHANGELOG.md
# Prints the body of the "## [<version>]" section of the changelog on stdin.
# Use "Unreleased" as the version for the unreleased section.
# Exits 1 when the section is missing or empty.
set -eu

version=${1:?usage: scripts/release-notes.sh <version> < CHANGELOG.md}

notes=$(awk -v heading="## [${version}]" '
    index($0, "## [") == 1 { in_section = (index($0, heading) == 1); next }
    in_section && (started || NF) { started = 1; print }
')

if [ -z "$notes" ]; then
    echo "error: the changelog has no entries under ## [${version}]." >&2
    exit 1
fi
echo "$notes"
