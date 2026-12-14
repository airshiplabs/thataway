"""Shared code for scripts/verify: paths, the control client for the hooked
app, session start and stop, and the evidence report."""

import datetime
import hashlib
import json
import os
import platform
import shlex
import shutil
import signal
import socket
import subprocess
import sys
import tempfile
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SCRIPTS = Path(__file__).resolve().parent
VERIFY = ROOT / "build" / "verify"
WIELD_APP = VERIFY / "Wield.app"
WIELD_BINARY = WIELD_APP / "Contents" / "MacOS" / "WieldVerify"
FIXTURE_APP = VERIFY / "WieldFixture.app"
FIXTURE_BINARY = FIXTURE_APP / "Contents" / "MacOS" / "WieldFixture"
SESSION_FILE = VERIFY / "session.json"
EVIDENCE = VERIFY / "evidence"

DEFAULTS_DOMAIN = "com.airshiplabs.wield.verify"
KEYCHAIN_SERVICE = DEFAULTS_DOMAIN
APP_KEYCHAIN_SERVICE = "com.airshiplabs.wield"
STUB_API_ID = "A0000000-0000-4000-8000-000000000001"
MACHINE_LOCK = Path("/tmp/wield-verify.lock")
STUB_API_KEY = "wield-verify-key"

CARBON_MODIFIERS = {"command": 256, "shift": 512, "option": 2048, "control": 4096}
MODIFIER_SYMBOLS = {"control": "⌃", "option": "⌥", "shift": "⇧", "command": "⌘"}
MODIFIER_ALIASES = {"ctrl": "control", "opt": "option", "alt": "option", "cmd": "command"}
KEY_CODES = {
    "a": 0, "s": 1, "d": 2, "z": 6, "x": 7, "c": 8, "v": 9, "w": 13,
    "return": 36, "comma": 43, "tab": 48, "space": 49, "delete": 51, "escape": 53,
    "f18": 79, "f19": 80,
}
FUNCTION_KEYS = {"f18", "f19"}
SHORTCUTS = {"point": "control+option+f18", "ask": "control+option+f19"}
SHORTCUT_DEFAULTS_KEYS = {"point": "HotKey", "ask": "AskHotKey"}

STUB_API = "Stub API"
STUB_API_ERROR = "Stub API error"
STUB_COMMAND = "Stub command"
STUB_COMMAND_FAILURE = "Stub command failure"


class Failure(Exception):
    pass


def parse_combo(combo):
    *modifiers, key = combo.lower().split("+")
    modifiers = [MODIFIER_ALIASES.get(name, name) for name in modifiers]
    if key not in KEY_CODES:
        raise Failure('unknown key "%s"; known keys: %s' % (key, ", ".join(sorted(KEY_CODES))))
    for name in modifiers:
        if name not in CARBON_MODIFIERS:
            raise Failure('unknown modifier "%s"' % name)
    return modifiers, key


class Wield:
    def __init__(self, socket_path):
        self.socket_path = socket_path

    def send(self, command, **arguments):
        request = dict(arguments, command=command)
        connection = socket.socket(socket.AF_UNIX)
        connection.settimeout(30)
        try:
            connection.connect(self.socket_path)
            connection.sendall(json.dumps(request).encode() + b"\n")
            reply = b""
            while not reply.endswith(b"\n"):
                chunk = connection.recv(65536)
                if not chunk:
                    break
                reply += chunk
        except OSError as error:
            raise Failure("the hooked Wield did not answer \"%s\": %s" % (command, error))
        finally:
            connection.close()
        if not reply:
            raise Failure("the hooked Wield closed the connection during \"%s\"; it may have quit" % command)
        answer = json.loads(reply)
        if not answer.pop("ok"):
            raise Failure("%s: %s" % (command, answer["error"]))
        return answer

    def state(self):
        return self.send("state")

    def key(self, combo):
        modifiers, key = parse_combo(combo)
        if key in FUNCTION_KEYS:
            modifiers = modifiers + ["function"]
        self.send("key", code=KEY_CODES[key], modifiers=modifiers)

    def shortcut(self, name):
        self.key(SHORTCUTS[name])

    def type(self, text):
        self.send("type", text=text)

    def move(self, x, y):
        self.send("move", x=x, y=y)

    def click(self, x, y):
        self.send("click", x=x, y=y)

    def drag(self, x1, y1, x2, y2):
        self.send("drag", x1=x1, y1=y1, x2=x2, y2=y2)

    def scroll(self, delta_y):
        self.send("scroll", deltaY=delta_y)

    def screenshot(self, path, crop=None):
        self.send("screenshot", path=str(path), **(crop or {}))

    def select_connection(self, name):
        self.send("select-connection", name=name)

    def write_api_key(self, connection, key):
        self.send("write-api-key", name=connection, key=key)

    def wait(self, predicate, timeout=5.0):
        deadline = time.monotonic() + timeout
        while True:
            state = self.state()
            try:
                met = bool(predicate(state))
            except (KeyError, IndexError, TypeError):
                met = False
            if met or time.monotonic() > deadline:
                return met, state
            time.sleep(0.05)


def run(*command, check=True):
    result = subprocess.run([str(part) for part in command], capture_output=True, text=True)
    if check and result.returncode != 0:
        raise Failure("%s exited %d: %s" % (command[0], result.returncode, result.stderr.strip()))
    return result


def wait_for(description, ready, timeout=15.0):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        value = ready()
        if value:
            return value
        time.sleep(0.1)
    raise Failure("timed out after %ds waiting for %s" % (timeout, description))


def read_json(path):
    try:
        return json.loads(Path(path).read_text())
    except (OSError, ValueError):
        return None


def connections(directory, stub_port):
    command = "%s %s" % (shlex.quote(str(SCRIPTS / "stub-command.sh")), shlex.quote(str(directory / "command")))
    base_url = "http://127.0.0.1:%d/v1" % stub_port

    def api(model):
        return {"api": {"baseURL": base_url, "model": model, "acceptsImages": True}}

    return {
        "connections": [
            {"id": STUB_API_ID, "name": STUB_API, "kind": api("stub-ok")},
            {"id": "A0000000-0000-4000-8000-000000000002", "name": STUB_API_ERROR, "kind": api("stub-500")},
            {
                "id": "A0000000-0000-4000-8000-000000000003",
                "name": STUB_COMMAND,
                "kind": {"command": {"command": command + " 0", "format": "text"}},
            },
            {
                "id": "A0000000-0000-4000-8000-000000000004",
                "name": STUB_COMMAND_FAILURE,
                "kind": {"command": {"command": command + " 3", "format": "text"}},
            },
        ],
    }


def seed_shortcuts():
    run("defaults", "delete", DEFAULTS_DOMAIN, check=False)
    for name, combo in SHORTCUTS.items():
        modifiers, key = parse_combo(combo)
        key_combo = {
            "keyCode": KEY_CODES[key],
            "carbonModifiers": sum(CARBON_MODIFIERS[modifier] for modifier in modifiers),
            "display": "".join(MODIFIER_SYMBOLS[modifier] for modifier in modifiers) + key.upper(),
        }
        encoded = json.dumps(key_combo, ensure_ascii=False).encode().hex()
        run("defaults", "write", DEFAULTS_DOMAIN, SHORTCUT_DEFAULTS_KEYS[name], "-data", encoded)


def keychain_has_stub_key(service):
    found = run("security", "find-generic-password", "-s", service, "-a", STUB_API_ID, check=False)
    return found.returncode == 0


def session_is_live(session_file):
    session = read_json(Path(session_file))
    if not session:
        return False
    return "scripts/verify/" in process_name(session.get("harness", 0)) or any(
        name in process_name(pid) for name, pid in session["pids"].items()
    )


def claim_machine(session_file=SESSION_FILE):
    """Lets one session run per machine. Sessions share the pointer, the
    verify shortcuts, and the verify defaults domain, so a second one would
    break the first. Raises Failure while another session is live."""
    for _ in range(2):
        try:
            with open(MACHINE_LOCK, "x") as lock:
                lock.write(str(session_file))
            return
        except FileExistsError:
            owner = MACHINE_LOCK.read_text().strip()
            if owner != str(session_file) and session_is_live(owner):
                raise Failure(
                    "another verify session is up (%s). Stop it with "
                    "scripts/verify/session.py down in that checkout." % owner
                )
            MACHINE_LOCK.unlink()
    raise Failure("could not take %s" % MACHINE_LOCK)


def release_machine():
    if MACHINE_LOCK.exists() and MACHINE_LOCK.read_text().strip() == str(SESSION_FILE):
        MACHINE_LOCK.unlink()


def save_session(session):
    VERIFY.mkdir(parents=True, exist_ok=True)
    SESSION_FILE.write_text(json.dumps(session, indent=2))


def load_session():
    session = read_json(SESSION_FILE)
    if session is None:
        raise Failure("no session is up; run scripts/verify/session.py up")
    return session


def up(empty_profile=False):
    for app in (WIELD_APP, FIXTURE_APP):
        if not app.exists():
            raise Failure("%s is missing; run scripts/verify/build.sh" % app.relative_to(ROOT))
    if SESSION_FILE.exists():
        raise Failure("a session is already up; run scripts/verify/session.py down")

    claim_machine()
    directory = Path(tempfile.mkdtemp(prefix="wield-verify.", dir="/tmp"))
    session = {
        "harness": os.getpid(),
        "directory": str(directory),
        "socket": str(directory / "control.sock"),
        "started": datetime.datetime.now().strftime("%Y-%m-%d %H:%M:%S"),
        "pids": {},
    }
    save_session(session)
    try:
        with open(directory / "stub-model.log", "w") as log:
            stub = subprocess.Popen(
                [sys.executable, str(SCRIPTS / "stub-model.py"), str(directory)],
                stdout=log, stderr=subprocess.STDOUT, start_new_session=True,
            )
        session["pids"]["stub-model.py"] = stub.pid
        save_session(session)
        session["stubPort"] = wait_for("the stub model", lambda: read_json(directory / "stub.json"))["port"]

        (directory / "profile").mkdir()
        if not empty_profile:
            (directory / "profile" / "connections.json").write_text(
                json.dumps(connections(directory, session["stubPort"]), indent=2)
            )
        seed_shortcuts()

        fixture_file = directory / "fixture.json"
        run("open", "-n", FIXTURE_APP, "--args", fixture_file)
        session["pids"]["WieldFixture"] = wait_for("the fixture window", lambda: read_json(fixture_file))["pid"]
        save_session(session)

        run(
            "open", "-n", "-g", WIELD_APP,
            "--env", "WIELD_VERIFY_DIR=%s" % directory,
            "--stdout", directory / "wield.out", "--stderr", directory / "wield.err",
        )
        wield = Wield(session["socket"])

        def answering():
            try:
                return wield.state()
            except Failure:
                return None

        session["pids"]["WieldVerify"] = wait_for("the hooked Wield", answering)["pid"]
        save_session(session)
        if not empty_profile:
            wield.write_api_key(STUB_API, STUB_API_KEY)
            run("open", FIXTURE_APP)
    except Exception:
        down()
        raise
    return session


def process_name(pid):
    return run("ps", "-p", pid, "-o", "command=", check=False).stdout.strip()


def down():
    session = read_json(SESSION_FILE)
    if session is None:
        return
    try:
        wield = Wield(session["socket"])
        if STUB_API in wield.state()["connections"]:
            wield.write_api_key(STUB_API, "")
    except Failure:
        pass
    for name, pid in session["pids"].items():
        if name in process_name(pid):
            os.kill(pid, signal.SIGTERM)
    run("defaults", "delete", DEFAULTS_DOMAIN, check=False)
    shutil.rmtree(session["directory"], ignore_errors=True)
    SESSION_FILE.unlink()
    release_machine()


def git(*arguments):
    return run("git", "-C", ROOT, *arguments).stdout.strip()


class Evidence:
    """Collects checks and writes report.md and report.json.

    Exit status: 0 when every check passed, 1 when any failed, 2 when none
    failed but some were blocked."""

    def __init__(self, name, not_covered=()):
        self.name = name
        self.not_covered = list(not_covered)
        self.checks = []
        self.tables = []
        self.pictures = 0
        self.commit = git("rev-parse", "--short", "HEAD")
        self.when = datetime.datetime.now(datetime.timezone.utc)
        stamp = self.when.strftime("%Y%m%dT%H%M%SZ")
        self.directory = EVIDENCE / ("%s-%s-%s" % (stamp, self.commit, name))
        self.directory.mkdir(parents=True)
        self.facts = [
            ("Commit", self.commit),
            ("Working tree", self.working_tree()),
            ("macOS", platform.mac_ver()[0]),
            ("When", self.when.strftime("%Y-%m-%d %H:%M:%S UTC")),
        ]

    @staticmethod
    def working_tree():
        changed = [line for line in git("status", "--porcelain").splitlines() if line]
        if not changed:
            return "clean"
        digest = hashlib.sha256(git("diff", "HEAD").encode()).hexdigest()[:12]
        return "%d uncommitted paths, sha256 of git diff HEAD %s" % (len(changed), digest)

    def picture_path(self, name):
        self.pictures += 1
        path = self.directory / "screens" / ("%02d-%s.png" % (self.pictures, name))
        path.parent.mkdir(exist_ok=True)
        return path

    def record(self, scenario, check, result, expected, observed):
        self.checks.append({
            "scenario": scenario, "check": check, "result": result,
            "expected": str(expected), "observed": str(observed),
        })
        print("%-7s %s: %s" % (result, scenario, check), flush=True)
        if result != "PASS":
            print("        expected: %s\n        observed: %s" % (expected, observed), flush=True)
        return result == "PASS"

    def check(self, scenario, check, passed, expected, observed):
        return self.record(scenario, check, "PASS" if passed else "FAIL", expected, observed)

    def blocked(self, scenario, check, reason):
        self.record(scenario, check, "BLOCKED", "the check runs", reason)

    def count(self, result):
        return sum(1 for check in self.checks if check["result"] == result)

    def verdict(self):
        if self.count("FAIL"):
            return "FAIL", 1
        if self.count("BLOCKED"):
            return "INCOMPLETE", 2
        return "PASS", 0

    def write(self):
        verdict, status = self.verdict()
        counts = "%d passed, %d failed, %d blocked" % (self.count("PASS"), self.count("FAIL"), self.count("BLOCKED"))

        def cell(text):
            return text.replace("|", "\\|").replace("\n", "<br>")

        lines = ["# Wield evidence: %s" % self.name, "", "**%s** (%s)" % (verdict, counts), "", "| | |", "| --- | --- |"]
        lines += ["| %s | %s |" % (label, cell(value)) for label, value in self.facts]
        lines += ["", "## Checks", "", "| # | Scenario | Check | Result | Expected | Observed |", "| --- | --- | --- | --- | --- | --- |"]
        for number, check in enumerate(self.checks, 1):
            lines.append("| %d | %s | %s | %s | %s | %s |" % (
                number, check["scenario"], cell(check["check"]), check["result"],
                cell(check["expected"]), cell(check["observed"]),
            ))
        for title, header, rows in self.tables:
            lines += ["", "## %s" % title, "", "| %s |" % " | ".join(header), "| %s |" % " | ".join("---" for _ in header)]
            lines += ["| %s |" % " | ".join(cell(str(value)) for value in row) for row in rows]
        files = sorted(
            str(path.relative_to(self.directory)) for path in self.directory.rglob("*")
            if path.is_file() and path.name not in ("report.md", "report.json")
        )
        if files:
            lines += ["", "## Files", ""] + ["- `%s`" % name for name in files]
        if self.not_covered:
            lines += ["", "## Not covered by this run", ""] + ["- %s" % item for item in self.not_covered]
        (self.directory / "report.md").write_text("\n".join(lines) + "\n")
        (self.directory / "report.json").write_text(json.dumps({
            "name": self.name, "verdict": verdict, "facts": dict(self.facts),
            "checks": self.checks, "notCovered": self.not_covered,
        }, indent=2))
        print("\n%s: %s (%s)\n%s" % (self.name, verdict, counts, self.directory / "report.md"), flush=True)
        return status
