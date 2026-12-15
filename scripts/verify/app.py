#!/usr/bin/env python3
"""Usage: app.py [scenario ...]

Drives the hooked Wield through the end-to-end scenarios and writes the
evidence to build/verify/evidence/<time>-<commit>-app/. With no arguments it runs every
scenario. An unknown name prints the list of scenarios.

Build first with scripts/verify/build.sh. Runs headless: the windows stay
beneath the wallpaper and input goes straight to Wield, so the pointer, the
keyboard, and the screen are left alone. With WIELD_TAKE_DESKTOP=1 it uses
real pointer and keyboard events and takes all three for about a minute, as
.github/workflows/desktop-checks.yml does on a GitHub Mac.

Exit status: 0 when every check passed, 1 when any failed, 2 when none failed
but some could not run."""

import base64
import datetime
import json
import re
import shutil
import statistics
import sys
import threading
import time
import traceback
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import harness

FIXTURE = "WieldFixture"
WIELD = "Wield"
FIXTURE_WINDOW = "Wield Fixture"
GAP = 8
README_TARGETS_MS = {"hotkey-to-overlay": 50, "click-to-input": 100}
NOT_COVERED = [
    "Speech input (needs a microphone and a voice).",
    "The controls inside the Settings window.",
    "Clicking the menu-bar icon and its menu.",
    "Clicking the connection menu in the chat panel; scenarios switch connections through the test hook.",
    "A second display, full-screen apps, and apps other than the fixture.",
    "Real model providers and agent commands; the stubs stand in for them.",
    "The Developer ID signature and notarization of a release.",
]


HEADLESS_NOT_COVERED = [
    "Real pointer and key events, and macOS delivering the global shortcuts. The Desktop checks workflow covers them.",
    "That the app underneath keeps focus when the panel opens. The Desktop checks workflow covers it.",
    "Screenshots of the pointed-at content. A headless run never records the screen. The Desktop checks workflow covers them.",
]


class Interference(Exception):
    pass


def contains(frame, point):
    return (
        frame["x"] <= point[0] <= frame["x"] + frame["width"]
        and frame["y"] <= point[1] <= frame["y"] + frame["height"]
    )


def close(first, second, tolerance=3):
    return all(abs(first[side] - second[side]) <= tolerance for side in ("x", "y", "width", "height"))


def adjacent(panel, anchor, tolerance=3):
    below = abs(panel["y"] - (anchor["y"] + anchor["height"] + GAP)) <= tolerance
    above = abs(panel["y"] + panel["height"] - (anchor["y"] - GAP)) <= tolerance
    return abs(panel["x"] - anchor["x"]) <= tolerance and (below or above)


def union(frames):
    left = min(frame["x"] for frame in frames)
    top = min(frame["y"] for frame in frames)
    right = max(frame["x"] + frame["width"] for frame in frames)
    bottom = max(frame["y"] + frame["height"] for frame in frames)
    return {"x": left, "y": top, "width": right - left, "height": bottom - top}


def show(frame):
    if not frame:
        return "none"
    return "x=%g y=%g w=%g h=%g" % (frame["x"], frame["y"], frame["width"], frame["height"])


def is_yellow(rgb):
    return len(rgb) == 3 and rgb[0] > 200 and rgb[1] > 180 and rgb[2] < 120


def is_magenta(rgb):
    return len(rgb) == 3 and rgb[0] > 180 and rgb[1] < 110 and rgb[2] > 180


def pointed_block(text):
    return "<pointed_content>\n%s\n</pointed_content>" % text


def user_text(message):
    content = message["content"]
    if isinstance(content, str):
        return content
    return next(part["text"] for part in content if part["type"] == "text")


def image_url(message):
    if isinstance(message["content"], str):
        return None
    return next((part["image_url"]["url"] for part in message["content"] if part["type"] == "image_url"), None)


class Run:
    def __init__(self, evidence, session):
        self.e = evidence
        self.session = session
        self.headless = session["headless"]
        self.focus_kept = "while Wield stays in the background" if self.headless else "while %s keeps focus" % FIXTURE
        self.focus_rule = (
            "neither app ever active" if self.headless else "%s frontmost and active the whole time" % FIXTURE
        )
        self.directory = Path(session["directory"])
        self.wield = harness.Wield(session["socket"])
        self.fixture = json.loads((self.directory / "fixture.json").read_text())
        self.screen_recording = self.wield.state()["screenRecording"]
        self.resigned_before = 0

    def fixture_now(self):
        return harness.read_json(self.directory / "fixture.json") or self.fixture

    def in_front(self, state):
        fixture = self.fixture_now()
        if self.headless:
            return not state["active"] and not fixture["active"]
        return (
            state.get("frontmostApp") == FIXTURE
            and fixture["active"]
            and fixture["timesResignedActive"] == self.resigned_before
        )

    def front(self, state):
        fixture = self.fixture_now()
        if self.headless:
            return "Wield active=%s, %s active=%s" % (state["active"], FIXTURE, fixture["active"])
        return "frontmost app %s, %s active=%s, lost focus %d times" % (
            state.get("frontmostApp"), FIXTURE, fixture["active"],
            fixture["timesResignedActive"] - self.resigned_before,
        )

    def frame(self, element):
        return self.fixture[element]["frame"]

    def text(self, element):
        return self.fixture[element]["text"]

    def point(self, element):
        point = self.fixture[element]["point"]
        return point["x"], point["y"]

    def expect(self, scenario, check, predicate, expected, observe, timeout=5.0):
        met, state = self.wield.wait(predicate, timeout)
        try:
            observed = observe(state)
        except (KeyError, IndexError, TypeError) as missing:
            observed = "state has no %s" % missing
        self.e.check(scenario, check, met, expected, observed)
        return state

    def move(self, x, y):
        self.wield.move(x, y)
        self.pointer_must_be_at(x, y)

    def click(self, x, y):
        self.wield.click(x, y)
        self.pointer_must_be_at(x, y)

    def pointer_must_be_at(self, x, y):
        pointer = self.wield.state()["pointer"]
        if abs(pointer["x"] - x) > 2 or abs(pointer["y"] - y) > 2:
            raise Interference(
                "the pointer is at %g, %g right after the run put it at %g, %g; "
                "a person or another program moved it" % (pointer["x"], pointer["y"], x, y)
            )

    def shot(self, name):
        if not self.screen_recording and not self.headless:
            return
        state = self.wield.state()
        frames = [state["settingsFrame"]] if state.get("settingsFrame") else [self.fixture["window"]]
        if state["panel"]["open"]:
            frames.append(state["panel"]["frame"])
        self.wield.screenshot(self.e.picture_path(name), union(frames))

    def settle(self):
        state = self.wield.state()
        if state["pointMode"]["active"]:
            self.wield.key("escape")
        if state["panel"]["open"]:
            self.wield.key("escape")
        self.wield.wait(lambda s: not s["pointMode"]["active"] and not s["panel"]["open"])
        if harness.STUB_API in state["connections"]:
            self.wield.select_connection(harness.STUB_API)
            if not self.headless and (state.get("frontmostApp") != FIXTURE or not self.fixture_now()["active"]):
                harness.run("open", harness.FIXTURE_APP)
                self.wield.wait(lambda s: s.get("frontmostApp") == FIXTURE and self.fixture_now()["active"])
        self.resigned_before = self.fixture_now()["timesResignedActive"]

    def requests(self):
        return sorted((self.directory / "requests").glob("*.json"))

    def commands(self):
        return sorted((self.directory / "command").glob("*.stdin.txt"))

    def point_at(self, scenario, element):
        x, y = self.point(element)
        self.move(x, y)
        self.wield.shortcut("point")
        self.expect(
            scenario, "the point-mode shortcut shows the overlay",
            lambda s: s["pointMode"]["active"], "overlay active", lambda s: s["pointMode"],
        )
        self.move(x + 1, y)

    def pick(self, scenario, element):
        x, y = self.point(element)
        self.click(x + 1, y)
        return self.expect(
            scenario, "a click closes the overlay and opens the chat panel",
            lambda s: s["panel"]["open"] and not s["pointMode"]["active"],
            "panel open, overlay gone",
            lambda s: "panel open=%s, overlay active=%s" % (s["panel"]["open"], s["pointMode"]["active"]),
        )

    def ask(self, scenario, question):
        """Types a question and presses Return. Returns the request the stub
        model received, the final state, and how many distinct lengths the
        reply had while it arrived."""
        before = self.wield.state()["panel"]["messages"]
        requests_before = len(self.requests())
        self.wield.type(question)
        typed = self.expect(
            scenario, 'typing "%s" fills the panel %s' % (question, self.focus_kept),
            lambda s: s["panel"]["draft"] == question and self.in_front(s),
            'draft "%s", %s' % (question, self.focus_rule),
            lambda s: 'draft "%s", panel key=%s, first responder %s, %s' % (
                s["panel"]["draft"], s["panel"]["key"], s["panel"]["firstResponder"], self.front(s)),
        )
        if typed["panel"].get("draft") != question:
            self.shot("typing-lost")
        self.wield.key("return")
        lengths = set()
        deadline = time.monotonic() + 8
        while True:
            state = self.wield.state()
            panel = state["panel"]
            messages = panel.get("messages", [])
            if messages and messages[-1]["role"] == "assistant":
                lengths.add(len(messages[-1]["text"]))
            if (len(messages) == len(before) + 2 and not panel["streaming"]) or time.monotonic() > deadline:
                break
            time.sleep(0.02)
        requests = self.requests()
        request = json.loads(requests[-1].read_text()) if len(requests) > requests_before else None
        return request, state, len(lengths - {0})

    def image_samples(self, scenario, request, name):
        """Saves the image the stub model received and returns its size and
        sample colours, or None when there is no image to check."""
        if self.headless:
            return None
        if not self.screen_recording:
            self.e.blocked(
                scenario, "the request carries a screenshot",
                "Screen Recording is off for Wield. Turn it on in System Settings > "
                "Privacy & Security > Screen & System Audio Recording, then run again.",
            )
            return None
        url = image_url(request["body"]["messages"][1])
        if not self.e.check(
            scenario, "the request carries a PNG screenshot", bool(url) and url.startswith("data:image/png;base64,"),
            "a data:image/png URL in the first user message", (url or "none")[:40],
        ):
            return None
        path = self.e.directory / "requests" / ("%03d-%s.png" % (request["number"], name))
        path.parent.mkdir(exist_ok=True)
        path.write_bytes(base64.b64decode(url.split(",", 1)[1]))
        return json.loads(harness.run(harness.FIXTURE_BINARY, "pixel", path).stdout)

    def collect(self):
        for name in ("requests", "command"):
            source = self.directory / name
            if source.exists():
                shutil.copytree(source, self.e.directory / name, dirs_exist_ok=True)
        pid = self.session["pids"]["WieldVerify"]
        log = harness.run(
            "/usr/bin/log", "show", "--start", self.session["started"], "--info", "--style", "compact",
            "--predicate", 'subsystem == "com.airshiplabs.wield" AND processID == %d' % pid,
        ).stdout
        (self.e.directory / ("wield-%d.log" % pid)).write_text(log)
        return log


class Watch:
    """Samples, for as long as it is open, what of Wield and the fixture a
    person at this Mac could see or lose focus to."""

    def __init__(self, run):
        self.run = run
        self.seen = set()
        self.samples = 0
        self.done = threading.Event()
        self.thread = threading.Thread(target=self.sample, daemon=True)

    def __enter__(self):
        self.thread.start()
        return self

    def __exit__(self, *_):
        self.done.set()
        self.thread.join()

    def sample(self):
        while not self.done.wait(0.05):
            try:
                state = self.run.wield.state()
            except harness.Failure:
                continue
            self.samples += 1
            self.seen.update("%s window in view" % name for name in state["windowsInView"])
            if state["active"]:
                self.seen.add("Wield active")
            if self.run.fixture_now()["active"]:
                self.seen.add("%s active" % FIXTURE)


def cdhash(app):
    signature = harness.run("codesign", "-dvvv", app, check=False).stderr
    found = re.search(r"^CDHash=(\w+)", signature, re.MULTILINE)
    return found.group(1) if found else "unsigned"


def watch(read, wanted, seconds):
    deadline = time.monotonic() + seconds
    while time.monotonic() < deadline:
        value = read()
        if wanted(value):
            return value
        time.sleep(0.1)
    return None


def app_in_the_way(run):
    """Returns the name of an app other than the fixture and Wield that is in
    front, or None. Takes one picture first: Wield's first screen capture is
    when macOS shows its screen recording alert, if one is due."""
    ours = (FIXTURE, WIELD)

    def front():
        return run.wield.state().get("frontmostApp")

    if watch(front, lambda name: name in ours, 5.0) is None:
        return front()
    if run.screen_recording:
        run.wield.screenshot(run.directory / "first-capture.png")
    return watch(front, lambda name: name not in ours, 1.5)


def launch(run):
    state = run.wield.state()
    running = harness.process_name(run.session["pids"]["WieldVerify"])
    shared, built = cdhash(harness.SHARED_APP), cdhash(harness.WIELD_APP)
    run.e.check(
        "launch", "Wield runs this checkout's build from the path every checkout shares",
        running.startswith(str(harness.SHARED_APP)) and shared == built != "unsigned",
        "a process under %s with CDHash %s" % (harness.SHARED_APP, built),
        "%s with CDHash %s" % (running, shared),
    )
    expected = [harness.STUB_API, harness.STUB_API_ERROR, harness.STUB_COMMAND, harness.STUB_COMMAND_FAILURE]
    run.e.check("launch", "the profile's connections loaded", state["connections"] == expected, expected, state["connections"])
    run.e.check(
        "launch", "Settings stays closed when a connection exists and Accessibility is on",
        not state["settingsVisible"], "Settings not visible", "Settings visible=%s" % state["settingsVisible"],
    )
    run.e.check(
        "launch", "both shortcuts registered",
        (state["pointShortcut"], state["askShortcut"], state.get("shortcutError")) == ("⌃⌥F18", "⌃⌥F19", None),
        "⌃⌥F18 and ⌃⌥F19, no error",
        "%s and %s, error: %s" % (state["pointShortcut"], state["askShortcut"], state.get("shortcutError")),
    )
    in_verify, in_app = (harness.keychain_has_stub_key(s) for s in (harness.KEYCHAIN_SERVICE, harness.APP_KEYCHAIN_SERVICE))
    run.e.check(
        "launch", "the stub API key is in the verify Keychain service and not in the app's",
        in_verify and not in_app,
        "an item under %s, none under %s" % (harness.KEYCHAIN_SERVICE, harness.APP_KEYCHAIN_SERVICE),
        "under %s: %s, under %s: %s" % (harness.KEYCHAIN_SERVICE, in_verify, harness.APP_KEYCHAIN_SERVICE, in_app),
    )
    second = harness.run("env", harness.DESKTOP_PERMIT + "=1", harness.SCRIPTS / "with-desktop", "--wait", "0", "true", check=False)
    run.e.check(
        "launch", "another run cannot take the desktop while this session is up",
        second.returncode == 2 and "app.py in %s" % harness.ROOT in second.stderr,
        "exit 2 and a message naming app.py in this checkout",
        "exit %d: %s" % (second.returncode, second.stderr.strip()),
    )
    stub = run.session["pids"][harness.DESKTOP_HOLDER]
    open_files = harness.run("lsof", "-a", "-p", stub, "-Fn", check=False).stdout
    run.e.check(
        "launch", "the stub model holds the desktop lock, so a session outlives session.py up",
        "n%s" % harness.DESKTOP_LOCK in open_files or "n/private%s" % harness.DESKTOP_LOCK in open_files,
        "%s open in process %d" % (harness.DESKTOP_LOCK, stub),
        [line[1:] for line in open_files.splitlines() if "wield" in line],
    )
    run.expect(
        "launch", "both apps start in the background" if run.headless else "the fixture is the frontmost app",
        run.in_front, run.focus_rule, run.front,
    )


def point_and_ask(run):
    name = "point_and_ask"
    label = run.text("label")
    run.point_at(name, "label")
    hovered = run.expect(
        name, "hovering the label outlines it and names the app and text",
        lambda s: close(s["pointMode"]["outline"], run.frame("label"))
        and s["pointMode"]["chip"].startswith(FIXTURE) and label[:40] in s["pointMode"]["chip"],
        'outline %s, chip "%s  %s…"' % (show(run.frame("label")), FIXTURE, label[:40]),
        lambda s: 'outline %s, chip "%s"' % (show(s["pointMode"].get("outline")), s["pointMode"].get("chip")),
    )
    run.shot("overlay-on-label")

    picked = run.pick(name, "label")
    outline = hovered["pointMode"].get("outline") or run.frame("label")
    run.e.check(
        name, "the panel opens next to the label", adjacent(picked["panel"]["frame"], outline),
        "left edges aligned, %d points above or below %s" % (GAP, show(outline)), show(picked["panel"]["frame"]),
    )
    run.e.check(
        name, "the panel header names the app and the text",
        picked["panel"].get("chipTitle") == FIXTURE and label[:40] in picked["panel"].get("chipSnippet", ""),
        '%s, "%s…"' % (FIXTURE, label[:40]),
        '%s, "%s"' % (picked["panel"].get("chipTitle"), picked["panel"].get("chipSnippet")),
    )
    run.expect(
        name, "opening the panel does not activate Wield" if run.headless
        else "opening the panel does not take focus from %s" % FIXTURE,
        run.in_front, run.focus_rule, run.front,
    )
    run.shot("panel-open")

    question = "What does this say?"
    request, state, pieces = run.ask(name, question)
    if not run.e.check(name, "the stub model received a request", request is not None, "one new request", "none"):
        return
    body = request["body"]
    system = body["messages"][0]["content"]
    reply = 'Stub reply %d. You asked: "%s"' % (request["number"], question)
    run.e.check(
        name, "the request goes to the chat completions path with the model, streaming on",
        (request["path"], body["model"], body["stream"]) == ("/v1/chat/completions", "stub-ok", True),
        "/v1/chat/completions, stub-ok, stream true", "%s, %s, stream %s" % (request["path"], body["model"], body["stream"]),
    )
    run.e.check(
        name, "the API key from the Keychain is sent as a bearer token",
        request["headers"].get("Authorization") == "Bearer " + harness.STUB_API_KEY,
        "Bearer " + harness.STUB_API_KEY, request["headers"].get("Authorization"),
    )
    context = ["App: " + FIXTURE, "Window: " + FIXTURE_WINDOW, pointed_block(label)]
    run.e.check(
        name, "the system prompt carries the app, the window title, and the label's text",
        system.startswith("You are Wield") and all(line in system for line in context),
        " / ".join(context), system,
    )
    run.e.check(
        name, "the question is the user message", user_text(body["messages"][1]) == question,
        question, user_text(body["messages"][1]),
    )
    samples = run.image_samples(name, request, "label")
    if samples:
        frame = run.frame("label")
        ratio, wanted = samples["width"] / samples["height"], frame["width"] / frame["height"]
        run.e.check(
            name, "the screenshot shows the label: its shape and its yellow background",
            abs(ratio - wanted) / wanted < 0.1 and is_yellow(samples["bottomLeft"]) and is_yellow(samples["bottomRight"]),
            "width/height near %.1f, yellow bottom corners" % wanted,
            "%dx%d (%.1f), bottom corners rgb %s and %s" % (
                samples["width"], samples["height"], ratio, samples["bottomLeft"], samples["bottomRight"]),
        )
        run.e.check(
            name, "the system prompt says a screenshot is attached",
            "A screenshot of what they pointed at is attached." in system, "the sentence is present", system[-80:],
        )
    messages = state["panel"]["messages"]
    run.e.check(
        name, "the panel shows the question and the model's reply",
        [message["text"] for message in messages] == [question, reply], [question, reply],
        [message["text"] for message in messages],
    )
    run.e.check(
        name, "the reply streams in, piece by piece", pieces >= 2,
        "the reply text seen at 2 or more lengths while arriving", "%d lengths seen" % pieces,
    )
    run.e.check(
        name, "the panel shows the connection and model", state["selectedConnection"] == "Stub API · stub-ok",
        "Stub API · stub-ok", state["selectedConnection"],
    )
    run.shot("reply")

    follow_up = "And the quarter before?"
    request, state, _ = run.ask(name, follow_up)
    if run.e.check(name, "a second question sends a second request", request is not None, "one new request", "none"):
        sent = [(message["role"], user_text(message)) for message in request["body"]["messages"][1:]]
        wanted = [("user", question), ("assistant", reply), ("user", follow_up)]
        run.e.check(name, "the second request carries the whole conversation", sent == wanted, wanted, sent)
        run.e.check(
            name, "the panel shows four messages", len(state["panel"]["messages"]) == 4,
            4, len(state["panel"]["messages"]),
        )
    run.shot("second-turn")

    run.wield.key("escape")
    run.expect(
        name, "Esc closes the panel %s" % run.focus_kept,
        lambda s: not s["panel"]["open"] and run.in_front(s),
        "panel closed, %s" % run.focus_rule,
        lambda s: "panel open=%s, %s" % (s["panel"]["open"], run.front(s)),
    )


def paragraph_and_widen(run):
    name = "paragraph_and_widen"
    first, second = run.point("paragraph1"), run.point("paragraph2")
    paragraph = run.text("paragraph2")

    def only_second(state):
        outline = state["pointMode"]["outline"]
        return contains(outline, second) and not contains(outline, first) and state["pointMode"]["widenedLevels"] == 0

    def both(state):
        outline = state["pointMode"]["outline"]
        return contains(outline, second) and contains(outline, first) and state["pointMode"]["widenedLevels"] == 1

    def observed(state):
        return 'outline %s, widened %d, chip "%s"' % (
            show(state["pointMode"].get("outline")), state["pointMode"]["widenedLevels"], state["pointMode"].get("chip"))

    run.point_at(name, "paragraph2")
    run.expect(
        name, "hovering the second paragraph outlines that paragraph only",
        lambda s: only_second(s) and paragraph[:40] in s["pointMode"]["chip"],
        'outline around %s only, chip with "%s…"' % (show(run.frame("paragraph2")), paragraph[:40]), observed,
    )
    run.shot("overlay-on-paragraph")
    run.wield.scroll(30)
    run.expect(name, "scrolling up widens the outline to the whole text", both, "outline around both paragraphs, widened 1", observed)
    run.shot("overlay-widened")
    run.wield.scroll(-30)
    run.expect(name, "scrolling down narrows it back", only_second, "outline around the second paragraph only, widened 0", observed)

    run.pick(name, "paragraph2")
    request, _, _ = run.ask(name, "Summarise this paragraph.")
    if run.e.check(name, "the stub model received a request", request is not None, "one new request", "none"):
        system = request["body"]["messages"][0]["content"]
        run.e.check(
            name, "the prompt holds the second paragraph and not the first",
            pointed_block(paragraph) in system and run.text("paragraph1") not in system,
            pointed_block(paragraph), system,
        )
    run.shot("paragraph-reply")


def drag_region(run):
    name = "drag_region"
    canvas = run.frame("canvas")
    region = {"x": canvas["x"] + 40, "y": canvas["y"] + 30, "width": canvas["width"] - 80, "height": canvas["height"] - 60}
    run.move(*run.point("canvas"))
    run.wield.shortcut("point")
    run.expect(
        name, "the point-mode shortcut shows the overlay",
        lambda s: s["pointMode"]["active"], "overlay active", lambda s: s["pointMode"],
    )
    run.wield.drag(region["x"], region["y"], region["x"] + region["width"], region["y"] + region["height"])
    state = run.expect(
        name, "dragging a rectangle opens the panel for the selected area",
        lambda s: s["panel"]["open"] and s["panel"]["chipSnippet"] == "Selected area" and s["panel"]["chipTitle"] == FIXTURE,
        '%s, "Selected area"' % FIXTURE,
        lambda s: 'panel open=%s, %s, "%s"' % (s["panel"]["open"], s["panel"].get("chipTitle"), s["panel"].get("chipSnippet")),
    )
    if not state["panel"]["open"]:
        return
    run.e.check(
        name, "the panel opens next to the dragged rectangle", adjacent(state["panel"]["frame"], region),
        "left edges aligned, %d points above or below %s" % (GAP, show(region)), show(state["panel"]["frame"]),
    )
    if not run.screen_recording:
        run.e.check(
            name, "with Screen Recording off the panel says so",
            "Screen Recording is off" in state["panel"].get("error", ""), "the notice", state["panel"].get("error"),
        )
    request, _, _ = run.ask(name, "What colour is this?")
    if not run.e.check(name, "the stub model received a request", request is not None, "one new request", "none"):
        return
    system = request["body"]["messages"][0]["content"]
    run.e.check(
        name, "the prompt describes a screen region and carries no pointed text",
        "Element: screen region" in system and "\n<pointed_content>\n" not in system,
        '"Element: screen region", no <pointed_content> block', system,
    )
    samples = run.image_samples(name, request, "region")
    if samples:
        ratio, wanted = samples["width"] / samples["height"], region["width"] / region["height"]
        corners = [samples[corner] for corner in ("center", "topLeft", "topRight", "bottomLeft", "bottomRight")]
        run.e.check(
            name, "the screenshot is the dragged rectangle: its shape, and magenta to every corner",
            abs(ratio - wanted) / wanted < 0.05 and all(is_magenta(rgb) for rgb in corners),
            "width/height near %.2f, centre and four corners magenta" % wanted,
            "%dx%d (%.2f), rgb %s" % (samples["width"], samples["height"], ratio, corners),
        )
    run.shot("region-reply")


def command_connection(run):
    name = "command_connection"
    button = run.text("button")
    run.wield.select_connection(harness.STUB_COMMAND)
    run.point_at(name, "button")
    run.expect(
        name, "hovering the button names it", lambda s: button in s["pointMode"]["chip"],
        'chip with "%s"' % button, lambda s: s["pointMode"].get("chip"),
    )
    run.pick(name, "button")

    question = "Explain this button."
    commands_before = len(run.commands())
    _, state, pieces = run.ask(name, question)
    commands = run.commands()
    if not run.e.check(name, "the command ran", len(commands) == commands_before + 1, "one new run", len(commands) - commands_before):
        return
    number = commands[-1].name.split(".")[0]
    stdin = commands[-1].read_text()
    wanted = [
        "You are Wield", "App: " + FIXTURE, "Window: " + FIXTURE_WINDOW, pointed_block(button),
        "<conversation>\nUser: %s\n</conversation>" % question, "Reply to the last user message.",
    ]
    run.e.check(
        name, "the command's stdin holds the instructions, the pointed text, and the conversation",
        all(part in stdin for part in wanted), " / ".join(wanted), stdin,
    )
    reply = "Command stub reply %s: prompt received." % number
    texts = [message["text"] for message in state["panel"]["messages"]]
    run.e.check(name, "the panel shows the command's stdout", texts == [question, reply], [question, reply], texts)
    run.e.check(
        name, "the command's output streams in, piece by piece", pieces >= 2,
        "the reply text seen at 2 or more lengths while arriving", "%d lengths seen" % pieces,
    )
    image_path = (run.directory / "command" / (number + ".image-path.txt")).read_text()
    if run.screen_recording:
        copy = run.directory / "command" / (number + ".image.png")
        samples = json.loads(harness.run(harness.FIXTURE_BINARY, "pixel", copy).stdout) if copy.exists() else {}
        run.e.check(
            name, "$WIELD_IMAGE pointed at a PNG and the prompt names the same file",
            samples.get("width", 0) > 0 and ("saved at " + image_path) in stdin,
            "a readable PNG at $WIELD_IMAGE, and that path in the prompt",
            "$WIELD_IMAGE=%s, PNG %sx%s" % (image_path, samples.get("width"), samples.get("height")),
        )
        deleted, _ = harness.Wield.wait(run.wield, lambda _: not Path(image_path).exists(), 3)
        run.e.check(
            name, "Wield deletes the screenshot file when the command ends", deleted,
            "%s is gone" % image_path, "exists=%s" % Path(image_path).exists(),
        )
    elif not run.headless:
        run.e.blocked(name, "$WIELD_IMAGE points at a PNG", "Screen Recording is off for Wield.")
    run.shot("command-reply")

    run.wield.select_connection(harness.STUB_COMMAND_FAILURE)
    run.wield.type("Fail now.")
    run.wield.key("return")
    failure = "Command exited with status 3: stub command failed on purpose"
    run.expect(
        name, "a command that exits with an error shows its status and stderr",
        lambda s: s["panel"]["error"] == failure and not s["panel"]["streaming"], failure,
        lambda s: s["panel"].get("error"), timeout=8,
    )
    run.shot("command-failure")

    run.wield.select_connection(harness.STUB_API_ERROR)
    run.wield.type("Fail again.")
    run.wield.key("return")
    failure = 'HTTP 500: {"error":{"message":"stub failure on purpose"}}'
    run.expect(
        name, "an API error shows the HTTP status and body",
        lambda s: s["panel"]["error"] == failure and not s["panel"]["streaming"], failure,
        lambda s: s["panel"].get("error"), timeout=8,
    )
    run.shot("api-failure")


def ask_without_pointing(run):
    name = "ask_without_pointing"
    x, y = run.frame("canvas")["x"] + 40, run.point("canvas")[1]
    run.move(x, y)
    run.wield.shortcut("ask")
    state = run.expect(
        name, "the ask shortcut opens a panel with no pointed target",
        lambda s: s["panel"]["open"] and "chipTitle" not in s["panel"] and not s["pointMode"]["active"],
        "panel open, no app in the header, no overlay",
        lambda s: "panel open=%s, header app=%s, overlay active=%s" % (
            s["panel"]["open"], s["panel"].get("chipTitle"), s["pointMode"]["active"]),
    )
    if not state["panel"]["open"]:
        return
    pointer = {"x": x, "y": y, "width": 1, "height": 1}
    run.e.check(
        name, "the panel opens at the pointer", adjacent(state["panel"]["frame"], pointer),
        "left edge at the pointer, %d points above or below %s" % (GAP, show(pointer)), show(state["panel"]["frame"]),
    )
    question = "What is the capital of France?"
    request, state, _ = run.ask(name, question)
    if run.e.check(name, "the stub model received a request", request is not None, "one new request", "none"):
        messages = request["body"]["messages"]
        run.e.check(
            name, "the request has the instructions only: no pointed context and no image",
            "The user pointed at" not in messages[0]["content"] and messages[1]["content"] == question,
            'no "The user pointed at", user content is the plain question',
            "system: %s / user: %s" % (messages[0]["content"][-60:], str(messages[1]["content"])[:80]),
        )
    run.shot("ask-without-pointing")


def cancel(run):
    name = "cancel"

    def active(state):
        return state["pointMode"]["active"]

    def observed(state):
        return "overlay active=%s, panel open=%s" % (state["pointMode"]["active"], state["panel"]["open"])

    run.move(*run.point("label"))
    run.wield.shortcut("point")
    run.expect(name, "the shortcut turns point mode on", active, "overlay active", observed)
    run.wield.shortcut("point")
    run.expect(name, "the same shortcut turns it off", lambda s: not active(s), "overlay gone", observed)
    run.wield.shortcut("point")
    run.expect(name, "and on again", active, "overlay active", observed)
    run.wield.key("escape")
    run.expect(
        name, "Esc cancels point mode without opening a panel",
        lambda s: not active(s) and not s["panel"]["open"], "overlay gone, no panel", observed,
    )


def first_run(run):
    state = run.expect(
        "first_run", "with no connections Wield opens Settings on launch",
        lambda s: s["settingsVisible"] and s["connections"] == [],
        "Settings visible, no connections",
        lambda s: "Settings visible=%s, connections %s" % (s["settingsVisible"], s["connections"]),
    )
    if state["settingsVisible"]:
        run.shot("first-run-settings")


def shipped_build(evidence):
    name = "shipped_build"
    app = harness.ROOT / "build" / "Wield.app"
    binary = app / "Contents" / "MacOS" / "Wield"
    built = harness.run(harness.ROOT / "scripts" / "bundle.sh", check=False)
    if not evidence.check(
        name, "scripts/bundle.sh builds the app without the test hooks", built.returncode == 0,
        "exit 0", "exit %d: %s" % (built.returncode, built.stderr.strip()[-400:]),
    ):
        return
    signed = harness.run("codesign", "--verify", "--strict", app, check=False)
    evidence.check(name, "the shipped app's signature verifies", signed.returncode == 0, "exit 0", signed.stderr.strip() or "exit 0")

    markers = ["WIELD_VERIFY_DIR", harness.DEFAULTS_DOMAIN, "select-connection"]

    def hook_strings(path):
        strings = harness.run("strings", "-a", path).stdout
        return [marker for marker in markers if marker in strings]

    evidence.check(
        name, "the hooked binary contains the hook strings, so the next check can fail",
        hook_strings(harness.WIELD_BINARY) == markers, markers, hook_strings(harness.WIELD_BINARY),
    )
    evidence.check(
        name, "the shipped binary contains no test hooks", hook_strings(binary) == [], [], hook_strings(binary),
    )


SCENARIOS = [
    ("launch", "stub", launch),
    ("point_and_ask", "stub", point_and_ask),
    ("paragraph_and_widen", "stub", paragraph_and_widen),
    ("drag_region", "stub", drag_region),
    ("command_connection", "stub", command_connection),
    ("ask_without_pointing", "stub", ask_without_pointing),
    ("cancel", "stub", cancel),
    ("first_run", "empty", first_run),
    ("shipped_build", None, shipped_build),
]


def attempt(evidence, name, body, settle):
    try:
        settle()
        body()
    except Interference as interference:
        evidence.check(name, "nothing else moved the pointer during the scenario", False, "the pointer stays where the run put it", interference)
    except harness.Failure as failure:
        evidence.check(name, "the scenario ran to its end", False, "no error", failure)
    except Exception:
        evidence.check(name, "the scenario ran to its end", False, "no error", traceback.format_exc())


def timings(evidence, log):
    rows = []
    for step, target in README_TARGETS_MS.items():
        values = [float(value) for value in re.findall(r"%s ([\d.]+) ms" % step, log)]
        if values:
            rows.append([step, len(values), "%.1f" % statistics.median(values), "%.1f" % max(values), "under %d" % target])
    if rows:
        evidence.tables.append((
            "Timings (reported, not checked: machine load changes them)",
            ["Step", "Samples", "Median ms", "Slowest ms", "README target ms"], rows,
        ))


def with_session(evidence, profile, scenarios):
    try:
        session, desktop = harness.up(empty_profile=profile == "empty")
    except harness.DesktopUnavailable as unavailable:
        evidence.blocked("setup", "the %s session started" % profile, str(unavailable))
        return
    except harness.Failure as failure:
        evidence.check("setup", "the %s session started" % profile, False, "stub model, fixture, and Wield running", failure)
        return
    took = utc_time()
    with desktop:
        drive(evidence, profile, scenarios, session)
    evidence.facts.append((
        "Desktop, %s session" % profile,
        "waited %s s, held %s to %s UTC" % (session["waitedForDesktop"], took, utc_time()),
    ))


def utc_time():
    return datetime.datetime.now(datetime.timezone.utc).strftime("%H:%M:%S")


def drive(evidence, profile, scenarios, session):
    try:
        run = Run(evidence, session)
        state = run.wield.state()
        if not evidence.check(
            "setup", "Accessibility is on for the hooked Wield", state["accessibility"], "on",
            "off. Turn on Wield in System Settings > Privacy & Security > Accessibility, then run again.",
        ):
            return
        intruder = None if run.headless else app_in_the_way(run)
        if intruder:
            evidence.blocked(
                "setup", "the fixture or Wield is in front before any key is typed",
                "%s is in front. Nothing was typed. macOS shows an alert the first time Wield records the "
                "screen from a path, and again every 30 days; it closes when Wield quits, which this run has "
                "now done. If that was the alert, run again. Any other dialog is the user's to answer."
                % intruder,
            )
            return
        with Watch(run) as watch:
            for name, _, body in scenarios:
                attempt(evidence, name, lambda: body(run), run.settle)
        if run.headless:
            evidence.check(
                "teardown", "no window came into view and neither app became active during the %s scenarios" % profile,
                watch.samples > 0 and not watch.seen, "nothing in view, neither app active",
                sorted(watch.seen) or "nothing in %d samples" % watch.samples,
            )
        pid = session["pids"]["WieldVerify"]
        evidence.check(
            "teardown", "Wield is still running after the %s scenarios" % profile,
            "WieldVerify" in harness.process_name(pid), "process %d alive" % pid, harness.process_name(pid) or "gone",
        )
        attempt(evidence, "teardown", lambda: timings(evidence, run.collect()), run.settle)
    finally:
        harness.down()
    left = [
        thing for thing, present in (
            ("the stub key in the Keychain", harness.keychain_has_stub_key(harness.KEYCHAIN_SERVICE)),
            ("the session file", harness.SESSION_FILE.exists()),
            ("the shared copy of the app", harness.SHARED_APP.exists()),
            ("the verify defaults", harness.run("defaults", "read", harness.DEFAULTS_DOMAIN, check=False).returncode == 0),
        ) if present
    ] + [
        "process %d (%s)" % (pid, name) for name, pid in session["pids"].items() if name in harness.process_name(pid)
    ]
    evidence.check(
        "teardown", "stopping the %s session leaves nothing behind" % profile,
        not left, "no Keychain item, session file, app copy, defaults, or process", left or "nothing left",
    )


def main(names):
    known = [name for name, _, _ in SCENARIOS]
    unknown = [name for name in names if name not in known]
    if unknown:
        sys.exit("error: unknown scenario %s\nscenarios: %s" % (", ".join(unknown), ", ".join(known)))
    selected = [scenario for scenario in SCENARIOS if not names or scenario[0] in names]

    headless = harness.headless()
    evidence = harness.Evidence("app", NOT_COVERED + (HEADLESS_NOT_COVERED if headless else []))
    evidence.facts.append(("Input", "headless, sent straight to Wield" if headless else "real pointer and key events"))
    if harness.WIELD_APP.exists():
        evidence.facts.append(("Hooked app CDHash", cdhash(harness.WIELD_APP)))
    for profile in ("stub", "empty"):
        group = [scenario for scenario in selected if scenario[1] == profile]
        if group:
            with_session(evidence, profile, group)
    for name, _, body in [scenario for scenario in selected if scenario[1] is None]:
        attempt(evidence, name, lambda: body(evidence), lambda: None)
    sys.exit(evidence.write())


if __name__ == "__main__":
    main(sys.argv[1:])
