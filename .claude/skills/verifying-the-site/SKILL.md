---
name: verifying-the-site
description: Verifies the website in site/ in a real browser. Runs the headless Chrome checks for desktop and phone sizes in light and dark, link and anchor checks, header navigation, and reduced motion, then covers what those checks cannot with the browser tools. Use when anything under site/ changes, when the user asks whether the site works or looks right, or when make verify-site fails.
---

# Verifying the site

1. Run `make verify-site`. It serves `site/` on a free local port, drives it
   in headless Chrome, and writes
   `build/verify/evidence/<UTC time>-<commit>-site/`. About 20 seconds.
2. Open `report.md`, then every picture in `screens/`: the first screen and
   the whole page at desktop and phone widths, in light and dark. Look for
   clipped or overlapping text, low contrast, and broken spacing. The checks
   do not judge those.
3. For a change the standing checks do not exercise (a new section, a new
   control, a new animation), do both:
   - Add a check to `scripts/verify/site.py`. `render` runs once per size and
     colour scheme; `navigation` and `motion` run once. Use
     `chrome.evaluate(js)` to read the page and `chrome.click(x, y)` to click.
   - Open the page with the browser tools: start the `site` entry in
     `.claude/launch.json` (port 4173), then click, scroll, and resize as a
     visitor would, and read the console. If another worktree has port 4173,
     run `python3 -u -m http.server 0 --bind 127.0.0.1 --directory site`, which
     prints a free port, and open that address instead.
4. Report the verdict line, the checks you added, and the pictures that show
   the change. Name what was not verified.

## What the standing checks prove

- Every file `index.html` links to exists, and every request answers 200.
- No console errors, warnings, or uncaught exceptions.
- The headline is on the first screen; the page is no wider than the screen;
  every link and button is on screen.
- Light and dark colours apply.
- Every in-page link has a target, and clicking each header link scrolls to
  its section.
- The hero drawing moves, and holds still under reduced motion.
- Each external link answers 200 (BLOCKED when offline), and each README
  section the site links to exists.

## Not covered

Safari and Firefox, the deployed site on Vercel (DNS, headers, caching), real
phones, screen readers, and how other sites render the social card. After a
deploy, load https://getwield.ai in the browser tools and compare it with the
local pictures.

## When it fails

| Symptom | Cause | Fix |
| --- | --- | --- |
| "no Chrome at …" | Chrome is not installed there | Install Google Chrome or set `WIELD_CHROME` to a Chrome or Chromium binary |
| A link check is BLOCKED | No network | Rerun online, or report the link checks as not run |
| "Chrome did not answer" | Chrome hung | Rerun. The run uses its own temporary profile and leaves the user's Chrome alone |
