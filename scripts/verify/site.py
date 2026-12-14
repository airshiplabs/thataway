#!/usr/bin/env python3
"""Usage: site.py

Serves site/ on a free local port, drives it in headless Chrome, and writes an
evidence folder under build/verify/evidence/. Set WIELD_CHROME to use another
Chrome binary.

Exit status: 0 when every check passed, 1 when any failed, 2 when none failed
but some could not run."""

import base64
import fcntl
import http.server
import json
import os
import re
import select
import shutil
import struct
import subprocess
import sys
import tempfile
import threading
import time
import urllib.error
import urllib.request

import harness

SITE = harness.ROOT / "site"
CHROME = os.environ.get("WIELD_CHROME", "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome")
HEADLINE = "Wield any AI, in any app."
BACKGROUND = {"light": "rgb(251, 247, 241)", "dark": "rgb(21, 18, 16)"}
VIEWPORTS = {
    "desktop": {"width": 1280, "height": 800, "mobile": False},
    "phone": {"width": 390, "height": 844, "mobile": True},
}
NOT_COVERED = [
    "Safari and Firefox",
    "The deployed site on Vercel: DNS, response headers, caching",
    "Real phones and touch input",
    "Screen readers",
    "How other sites render the social card",
]


class Chrome:
    """Headless Chrome driven over --remote-debugging-pipe.

    Chrome reads requests on file descriptor 3 and writes replies on 4, one
    JSON message per NUL-terminated record."""

    def __init__(self, profile):
        to_chrome, ours_out = os.pipe()
        ours_in, from_chrome = os.pipe()
        reads = fcntl.fcntl(to_chrome, fcntl.F_DUPFD, 10)
        writes = fcntl.fcntl(from_chrome, fcntl.F_DUPFD, 10)
        self.process = subprocess.Popen(
            [
                "/bin/bash", "-c", 'exec "$@" 3<&%d 4>&%d' % (reads, writes), "chrome", CHROME,
                "--headless=new", "--remote-debugging-pipe", "--user-data-dir=%s" % profile,
                "--no-first-run", "--no-default-browser-check", "--disable-extensions", "--mute-audio",
            ],
            pass_fds=(reads, writes), stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
        )
        for descriptor in (to_chrome, from_chrome, reads, writes):
            os.close(descriptor)
        self.requests, self.replies = ours_out, ours_in
        self.buffer = b""
        self.last_id = 0
        self.session = None
        self.events = []
        target = self.call("Target.createTarget", url="about:blank")["targetId"]
        self.session = self.call("Target.attachToTarget", targetId=target, flatten=True)["sessionId"]
        for domain in ("Page", "Runtime", "Network", "Log"):
            self.call(domain + ".enable")

    def read(self, timeout):
        while b"\0" not in self.buffer:
            ready, _, _ = select.select([self.replies], [], [], timeout)
            if not ready:
                return None
            chunk = os.read(self.replies, 1 << 16)
            if not chunk:
                raise harness.Failure("Chrome closed its debugging pipe")
            self.buffer += chunk
        record, self.buffer = self.buffer.split(b"\0", 1)
        return json.loads(record)

    def call(self, method, **parameters):
        self.last_id += 1
        message = {"id": self.last_id, "method": method, "params": parameters}
        if self.session:
            message["sessionId"] = self.session
        os.write(self.requests, json.dumps(message).encode() + b"\0")
        while True:
            reply = self.read(30)
            if reply is None:
                raise harness.Failure("Chrome did not answer %s" % method)
            if reply.get("id") != self.last_id:
                self.events.append(reply)
                continue
            if "error" in reply:
                raise harness.Failure("%s: %s" % (method, reply["error"]["message"]))
            return reply["result"]

    def listen(self, seconds):
        deadline = time.monotonic() + seconds
        while time.monotonic() < deadline:
            event = self.read(deadline - time.monotonic())
            if event is not None:
                self.events.append(event)

    def wait_for_event(self, method):
        deadline = time.monotonic() + 30
        while not any(event.get("method") == method for event in self.events):
            if time.monotonic() > deadline:
                raise harness.Failure("Chrome never sent %s" % method)
            self.listen(0.05)

    def evaluate(self, expression):
        result = self.call("Runtime.evaluate", expression=expression, returnByValue=True, awaitPromise=True)
        if "exceptionDetails" in result:
            raise harness.Failure("%s threw %s" % (expression[:60], result["exceptionDetails"].get("text")))
        return result["result"].get("value")

    def open(self, url, viewport, scheme, motion="no-preference"):
        self.call("Emulation.setDeviceMetricsOverride", deviceScaleFactor=1, **viewport)
        self.call("Emulation.setEmulatedMedia", features=[
            {"name": "prefers-color-scheme", "value": scheme},
            {"name": "prefers-reduced-motion", "value": motion},
        ])
        self.events = []
        self.call("Page.navigate", url=url)
        self.wait_for_event("Page.loadEventFired")
        self.listen(0.6)

    def click(self, x, y):
        for kind in ("mousePressed", "mouseReleased"):
            self.call("Input.dispatchMouseEvent", type=kind, x=x, y=y, button="left", clickCount=1)

    def screenshot(self, path, full_page):
        if full_page:
            clip = self.evaluate("({x: 0, y: 0, width: innerWidth, height: document.documentElement.scrollHeight})")
            clip["scale"] = 1
        else:
            clip = self.evaluate("({x: scrollX, y: scrollY, width: innerWidth, height: innerHeight})")
            clip["scale"] = 2
        picture = self.call("Page.captureScreenshot", format="png", captureBeyondViewport=True, clip=clip)
        path.write_bytes(base64.b64decode(picture["data"]))

    def version(self):
        return self.call("Browser.getVersion")["product"]

    def close(self):
        try:
            self.session = None
            self.call("Browser.close")
        except (harness.Failure, OSError):
            pass
        try:
            self.process.wait(10)
        except subprocess.TimeoutExpired:
            self.process.kill()


class QuietHandler(http.server.SimpleHTTPRequestHandler):
    def __init__(self, *arguments, **options):
        super().__init__(*arguments, directory=str(SITE), **options)

    def log_message(self, *arguments):
        pass


def serve():
    server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), QuietHandler)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    return server


def files_on_disk(evidence, html):
    name = "files"
    local = sorted({
        reference for reference in re.findall(r'(?:href|src)="([^"#][^"]*)"', html)
        if not re.match(r"[a-z]+:", reference)
    })
    missing = [reference for reference in local if not (SITE / reference).is_file()]
    evidence.check(name, "every local file index.html links to exists in site/", not missing, local, missing or "all exist")
    for script in sorted(SITE.glob("assets/*.js")):
        imports = re.findall(r"""from\s+['"](\.[^'"]+)['"]""", script.read_text())
        missing = [target for target in imports if not (script.parent / target).is_file()]
        evidence.check(
            name, "every module %s imports exists" % script.name, not missing, imports or "no imports", missing or "all exist",
        )
    card = re.search(r'property="og:image" content="https://getwield\.ai/([^"]+)"', html)
    picture = (SITE / card.group(1)).read_bytes() if card and (SITE / card.group(1)).is_file() else b""
    is_png = picture[:8] == b"\x89PNG\r\n\x1a\n"
    evidence.check(
        name, "the social card image is a PNG in site/", is_png, "a PNG at the og:image path",
        "%s, %dx%d" % ((card.group(1),) + struct.unpack(">II", picture[16:24])) if is_png else "missing or not a PNG",
    )
    fragments = sorted(set(re.findall(r'href="https://github\.com/airshiplabs/wield#([^"]+)"', html)))
    headings = {
        re.sub(r"[^a-z0-9 -]", "", heading.lower()).replace(" ", "-")
        for heading in re.findall(r"^#+ (.+)$", (harness.ROOT / "README.md").read_text(), re.M)
    }
    absent = [fragment for fragment in fragments if fragment not in headings]
    evidence.check(
        name, "every README section the site links to is a heading in README.md",
        not absent, fragments, absent or "all are headings",
    )


def external_links(evidence, html):
    name = "links"
    for url in sorted({link.split("#")[0] for link in re.findall(r'href="(https://[^"]+)"', html)}):
        check = "%s answers 200" % url
        request = urllib.request.Request(url, headers={"User-Agent": "wield-verify"})
        try:
            with urllib.request.urlopen(request, timeout=15) as answer:
                evidence.check(name, check, answer.status == 200, 200, answer.status)
        except urllib.error.HTTPError as error:
            evidence.check(name, check, False, 200, error.code)
        except OSError as error:
            evidence.blocked(name, check, "no answer (%s). Check the network and run again." % error)


def page_events(chrome, origin):
    responses, failures, problems = [], [], []
    for event in chrome.events:
        method, detail = event.get("method"), event.get("params", {})
        if method == "Network.responseReceived":
            response = detail["response"]
            responses.append("%d %s" % (response["status"], response["url"].replace(origin, "")))
        elif method == "Network.loadingFailed":
            failures.append(detail.get("errorText", "failed"))
        elif method == "Runtime.exceptionThrown":
            thrown = detail["exceptionDetails"]
            problems.append(thrown.get("exception", {}).get("description") or thrown.get("text"))
        elif method == "Runtime.consoleAPICalled" and detail["type"] in ("error", "warning", "assert"):
            problems.append("console.%s: %s" % (detail["type"], " ".join(str(a.get("value")) for a in detail["args"])))
        elif method == "Log.entryAdded" and detail["entry"]["level"] in ("error", "warning"):
            problems.append("%s: %s" % (detail["entry"]["level"], detail["entry"]["text"]))
    return responses, failures, problems


CANVAS_INK = """(() => {
  const canvas = document.querySelector('.hero__canvas');
  const pixels = canvas.getContext('2d').getImageData(0, 0, canvas.width, canvas.height).data;
  let inked = 0, sum = 0;
  for (let i = 3; i < pixels.length; i += 4) { if (pixels[i]) inked++; sum = (sum * 31 + pixels[i] + pixels[i - 1]) >>> 0; }
  return {inked, sum, lines: window.wieldHero ? window.wieldHero.lineCount : 0};
})()"""

OFF_SCREEN = """[...document.querySelectorAll('a, button')].map(element => {
  const box = element.getBoundingClientRect();
  return {text: element.textContent.trim().slice(0, 30), left: Math.round(box.left), right: Math.round(box.right), width: box.width};
}).filter(box => box.width > 0 && (box.left < 0 || box.right > innerWidth))"""


def render(evidence, chrome, origin, device, scheme):
    name = "%s-%s" % (device, scheme)
    viewport = VIEWPORTS[device]
    chrome.open(origin + "/", viewport, scheme)
    responses, failures, problems = page_events(chrome, origin)
    evidence.check(
        name, "every request the page makes answers 200",
        bool(responses) and not failures and all(line.startswith("200 ") for line in responses),
        "200 for every request", "\n".join(responses + failures),
    )
    evidence.check(name, "no console errors, warnings, or uncaught exceptions", not problems, "none", problems or "none")
    headline = chrome.evaluate("""(() => {
      const box = document.querySelector('h1').getBoundingClientRect();
      return {text: document.querySelector('h1').textContent.trim(), top: box.top, bottom: box.bottom, width: box.width};
    })()""")
    evidence.check(
        name, "the headline is on the first screen",
        headline["text"] == HEADLINE and headline["width"] > 0 and 0 <= headline["top"] and headline["bottom"] <= viewport["height"],
        '"%s" inside the first %d px' % (HEADLINE, viewport["height"]),
        '"%s" from y=%d to y=%d' % (headline["text"], headline["top"], headline["bottom"]),
    )
    colours = chrome.evaluate(
        "({dark: matchMedia('(prefers-color-scheme: dark)').matches, background: getComputedStyle(document.body).backgroundColor})"
    )
    evidence.check(
        name, "the %s colours apply" % scheme,
        colours["dark"] == (scheme == "dark") and colours["background"] == BACKGROUND[scheme],
        "page background %s" % BACKGROUND[scheme], colours["background"],
    )
    width = chrome.evaluate("({page: document.documentElement.scrollWidth, window: innerWidth})")
    off_screen = chrome.evaluate(OFF_SCREEN)
    evidence.check(
        name, "the page is no wider than the screen and every link and button fits in it",
        width["page"] <= width["window"] and not off_screen,
        "page width at most %d px, nothing off screen" % viewport["width"],
        "page width %d px, off screen: %s" % (width["page"], off_screen or "nothing"),
    )
    ink = chrome.evaluate(CANVAS_INK)
    evidence.check(
        name, "the hero drawing has lines in it", ink["inked"] > 0 and ink["lines"] > 0,
        "painted pixels and at least one line", "%d painted pixels, %d lines" % (ink["inked"], ink["lines"]),
    )
    chrome.screenshot(evidence.picture_path(name + "-first-screen"), full_page=False)
    chrome.screenshot(evidence.picture_path(name + "-whole-page"), full_page=True)


def settled_scroll(chrome):
    last = None
    for _ in range(60):
        chrome.listen(0.1)
        now = chrome.evaluate("scrollY")
        if now == last:
            return now
        last = now
    return last


def navigation(evidence, chrome, origin):
    name = "navigation"
    chrome.open(origin + "/", VIEWPORTS["desktop"], "light")
    dangling = chrome.evaluate("""[...document.querySelectorAll('a[href^="#"]')]
      .map(link => link.getAttribute('href'))
      .filter(href => !document.getElementById(href.slice(1)))""")
    evidence.check(name, "every in-page link points at an element on the page", not dangling, "no dangling links", dangling or "none")
    links = chrome.evaluate("""[...document.querySelectorAll('.nav__links a')].map(link => {
      const box = link.getBoundingClientRect();
      return {href: link.getAttribute('href'), text: link.textContent.trim(), x: box.left + box.width / 2, y: box.top + box.height / 2};
    })""")
    evidence.check(name, "the header has section links", len(links) >= 1, "at least one", [link["href"] for link in links])
    for link in links:
        chrome.click(link["x"], link["y"])
        settled_scroll(chrome)
        landed = chrome.evaluate("""(() => {
          const target = document.getElementById(location.hash.slice(1));
          return {hash: location.hash, top: target ? Math.round(target.getBoundingClientRect().top) : null, height: innerHeight};
        })()""")
        evidence.check(
            name, 'clicking "%s" in the header scrolls to that section' % link["text"],
            landed["hash"] == link["href"] and landed["top"] is not None and 0 <= landed["top"] < landed["height"] / 2,
            "address ends in %s, section top in the upper half of the screen" % link["href"],
            "address ends in %s, section top at y=%s" % (landed["hash"], landed["top"]),
        )
    chrome.screenshot(evidence.picture_path("after-last-header-link"), full_page=False)


def motion(evidence, chrome, origin):
    name = "motion"

    def two_frames():
        """Chrome moves a canvas from the GPU to memory on its first
        getImageData call, and the same drawing then reads back with slightly
        different pixel values, so the first reading is thrown away."""
        chrome.evaluate(CANVAS_INK)
        first = chrome.evaluate(CANVAS_INK)
        chrome.listen(0.5)
        return first, chrome.evaluate(CANVAS_INK)

    chrome.open(origin + "/", VIEWPORTS["desktop"], "light")
    first, second = two_frames()
    evidence.check(
        name, "the hero drawing moves", first["sum"] != second["sum"],
        "two frames 0.5 s apart differ", "checksums %d and %d" % (first["sum"], second["sum"]),
    )
    chrome.open(origin + "/", VIEWPORTS["desktop"], "light", "reduce")
    finished = "document.querySelector('.hero__canvas').dataset.drawn === 'still'"
    deadline = time.monotonic() + 15
    while not chrome.evaluate(finished) and time.monotonic() < deadline:
        chrome.listen(0.1)
    first, second = two_frames()
    running = chrome.evaluate(
        "document.getAnimations().filter(animation => animation.playState === 'running').length + (window.wieldHero.running ? 1 : 0)"
    )
    evidence.check(
        name, "with reduced motion the hero finishes one still drawing and nothing animates",
        chrome.evaluate(finished) and first["sum"] == second["sum"] and first["inked"] > 0 and running == 0,
        "a finished still drawing, two identical frames 0.5 s apart, 0 running animations",
        "finished=%s, checksums %d and %d, %d painted pixels, %d running animations" % (
            chrome.evaluate(finished), first["sum"], second["sum"], first["inked"], running),
    )
    chrome.screenshot(evidence.picture_path("reduced-motion-first-screen"), full_page=False)


def attempt(evidence, name, body):
    try:
        body()
    except Exception as error:
        evidence.check(name, "the checks ran to the end", False, "no error", "%s: %s" % (type(error).__name__, error))


def main():
    evidence = harness.Evidence("site", NOT_COVERED)
    html = (SITE / "index.html").read_text()
    files_on_disk(evidence, html)
    external_links(evidence, html)
    if not os.path.exists(CHROME):
        evidence.blocked("browser", "the page renders in Chrome", "no Chrome at %s. Install Google Chrome or set WIELD_CHROME." % CHROME)
        return evidence.write()
    server = serve()
    origin = "http://127.0.0.1:%d" % server.server_address[1]
    profile = tempfile.mkdtemp(prefix="wield-verify-chrome.")
    chrome = Chrome(profile)
    try:
        evidence.facts.append(("Browser", chrome.version()))
        for device in VIEWPORTS:
            for scheme in BACKGROUND:
                attempt(evidence, "%s-%s" % (device, scheme), lambda: render(evidence, chrome, origin, device, scheme))
        attempt(evidence, "navigation", lambda: navigation(evidence, chrome, origin))
        attempt(evidence, "motion", lambda: motion(evidence, chrome, origin))
    finally:
        chrome.close()
        server.shutdown()
        shutil.rmtree(profile, ignore_errors=True)
    return evidence.write()


if __name__ == "__main__":
    sys.exit(main())
