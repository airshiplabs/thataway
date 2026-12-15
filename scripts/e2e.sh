#!/bin/sh
# Usage: scripts/e2e.sh
# Builds build/Wield.app, then drives it with real keyboard and mouse input against
# Tests/EndToEnd/fixture.html in a Chromium-based browser, then in Safari. Takes over the
# pointer for about 30 seconds. Writes build/e2e/report.md, trace.jsonl, prompt.txt and screenshots.
# Exits 0 when every check passes, 1 when a check fails, 2 when the run cannot start.
# Needs WIELD_TAKE_DESKTOP=1; .github/workflows/desktop-checks.yml runs it on a GitHub Mac.
# Waits while a run in any checkout is driving the pointer. See scripts/verify/with-desktop.
# Set WIELD_APP to test another build, for example one from an older commit.
# Set WIELD_E2E_BROWSER to the path of a Chromium-based browser binary.
set -eu

root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"
[ -n "${WIELD_APP:-}" ] || scripts/bundle.sh
swift build --product WieldE2E
exec scripts/verify/with-desktop "$(swift build --product WieldE2E --show-bin-path)/WieldE2E"
