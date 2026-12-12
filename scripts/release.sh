#!/bin/sh
# Usage: scripts/release.sh [-n] <major|minor|patch>
# Signs a tag for the next version on origin/main and pushes it. The Release
# workflow builds and publishes the app from that tag.
# Stops unless the newest commit on origin/main is the one that added the
# version's entry to CHANGELOG.md. scripts/cut-changelog.sh writes that entry.
# With -n, prints the next tag and the commits it would release, and stops.
set -eu

dry_run=0
if [ "${1:-}" = "-n" ]; then
    dry_run=1
    shift
fi

bump=${1:-}
case "$bump" in
    major | minor | patch) ;;
    *)
        echo "usage: scripts/release.sh [-n] <major|minor|patch>" >&2
        exit 2
        ;;
esac

git fetch --quiet origin main --tags

last=$(git tag --list 'v*' --sort=-v:refname |
    grep -E '^v[0-9]+\.[0-9]+\.[0-9]+$' | head -n 1)
version=${last#v}
IFS=. read -r major minor patch <<EOF
${version:-0.0.0}
EOF

case "$bump" in
    major) next="$((major + 1)).0.0" ;;
    minor) next="${major}.$((minor + 1)).0" ;;
    patch) next="${major}.${minor}.$((patch + 1))" ;;
esac
tag="v${next}"

if [ -n "$last" ]; then
    commits=$(git log --oneline "${last}..origin/main")
else
    commits=$(git log --oneline origin/main)
fi
if [ -z "$commits" ]; then
    echo "error: origin/main has no commits since ${last}." >&2
    exit 1
fi

if [ "$dry_run" -eq 1 ]; then
    echo "$tag"
    echo "$commits"
    exit 0
fi

git show origin/main:CHANGELOG.md |
    "$(dirname "$0")/release-notes.sh" "$next" >/dev/null
changelog_commit=$(git log -1 --format=%H origin/main -- CHANGELOG.md)
if [ "$changelog_commit" != "$(git rev-parse origin/main)" ]; then
    echo "error: origin/main has commits after the changelog entry for ${next}." >&2
    exit 1
fi

git tag -s "$tag" -m "Wield ${next}" origin/main
if ! git tag -v "$tag" >/dev/null 2>&1; then
    git tag -d "$tag" >/dev/null
    echo "error: ${tag} has no valid signature. The tag was deleted." >&2
    exit 1
fi
git push origin "refs/tags/${tag}"
echo "$tag"
