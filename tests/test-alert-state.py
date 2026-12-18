#!/usr/bin/env python3
"""
test-alert-state.py
Runs the real alerting scripts (check-sensor-health.sh, check-soil-moisture.sh,
send-slack-alert.sh) against a mock InfluxDB and a mock Slack webhook, several
runs in a row, and checks which runs alert.

What an alerting script says on one run is easy to get right. What it says on
the run after, and the one after a recovery, is where the bugs were: an outage
that was silent because the same sensor had failed earlier that day, a
reminder that kept being pushed back, a hung webhook that stopped the timer.

The mock servers are the ones the run-soil-sensor skill uses
(.claude/skills/run-soil-sensor/driver.py). Python 3 standard library only.

Usage: ./tests/test-alert-state.py [-v]
Exit codes: 0 all checks pass, 1 otherwise

ALERT_SCRIPTS_ROOT=<dir> runs the scripts from another checkout (used to show
that these checks fail against the scripts as they were before a fix).
"""

import copy
import importlib.util
import os
import shutil
import socket
import subprocess
import sys
import tempfile
import threading
import time
from pathlib import Path

REPO = Path(__file__).resolve().parent.parent
SCRIPTS_ROOT = Path(os.environ.get("ALERT_SCRIPTS_ROOT", REPO))
HEALTH = SCRIPTS_ROOT / "rpi-setup" / "scripts" / "check-sensor-health.sh"
MOISTURE = SCRIPTS_ROOT / "rpi-setup" / "scripts" / "check-soil-moisture.sh"
SLACK = SCRIPTS_ROOT / "scripts" / "send-slack-alert.sh"

_spec = importlib.util.spec_from_file_location(
    "driver", REPO / ".claude" / "skills" / "run-soil-sensor" / "driver.py")
driver = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(driver)

VERBOSE = "-v" in sys.argv[1:]
PASSED = 0
FAILED = 0


def check(name: str, ok: bool, detail: str = "") -> None:
    global PASSED, FAILED
    if ok:
        PASSED += 1
        if VERBOSE:
            print(f"  ✓ {name}")
    else:
        FAILED += 1
        print(f"  ✗ {name}" + (f"\n      {detail}" if detail else ""))


class Bench:
    """One mock server and one empty state directory."""

    def __init__(self, scenario: str = "healthy"):
        self.srv, self.base, self.state = driver.start_mock(scenario)
        self.work = Path(tempfile.mkdtemp(prefix="alert-state-"))
        self.env = driver.script_env(self.base, self.work)
        self.env["SLACK_SCRIPT"] = str(SLACK)
        self.state_dir = Path(self.env["MONITOR_STATE_DIR"])
        # send-slack-alert.sh sleeps 5s then 10s between attempts. A stub
        # sleep keeps the failed-delivery cases fast without touching it.
        stub = self.work / "bin"
        stub.mkdir()
        (stub / "sleep").write_text("#!/bin/sh\nexit 0\n")
        (stub / "sleep").chmod(0o755)
        self.env["PATH"] = f"{stub}:{self.env['PATH']}"
        self.last = None

    def close(self) -> None:
        self.srv.shutdown()
        shutil.rmtree(self.work, ignore_errors=True)

    def scenario(self, name: str, **overrides) -> None:
        """Switch what the mock database reports. Overrides patch one device:
        soil={'sensor-2': (30.0, 2)} means 30% moisture, read 2 minutes ago."""
        spec = copy.deepcopy(driver.SCENARIOS[name])
        for kind, devices in overrides.items():
            spec.setdefault(kind, {}).update(devices)
        self.state.spec = spec

    def run(self, script: Path, *args: str, env: dict | None = None) -> list[dict]:
        """Run a check with --notify. Returns the Slack posts this run made."""
        before = len(self.state.slack)
        self.last = subprocess.run(
            [str(script), "--notify", *args], env=env or self.env,
            cwd=str(REPO), capture_output=True, text=True, timeout=120, check=False)
        if VERBOSE:
            print(f"    $ {script.name} {' '.join(args)} -> exit {self.last.returncode}")
        with self.state.lock:
            return list(self.state.slack[before:])

    def broken_slack_env(self) -> dict:
        env = dict(self.env)
        env["SLACK_WEBHOOK_URL"] = f"{self.base}/no-such-path"   # mock answers 404
        return env

    def stamp(self, name: str, seconds_ago: int) -> None:
        (self.state_dir / name).write_text(f"{int(time.time()) - seconds_ago}\n")

    def read(self, name: str) -> str:
        path = self.state_dir / name
        return path.read_text().strip() if path.exists() else ""

    def files(self) -> list[str]:
        return sorted(p.name for p in self.state_dir.glob("*")) if self.state_dir.exists() else []


def title(posts: list[dict]) -> str:
    return posts[0]["attachments"][0]["title"] if posts else ""


def text(posts: list[dict]) -> str:
    return posts[0]["attachments"][0]["text"] if posts else ""


# ── check-sensor-health.sh ───────────────────────────────────────────────────

def health_outage_then_same_outage_again() -> None:
    print("health: an outage alerts once, and alerts again if it comes back")
    b = Bench("stale")          # sensor-3 and sensor-9 silent
    try:
        posts = b.run(HEALTH)
        check("first failed check does not alert", posts == [], title(posts))
        check("first failed check still exits 1", b.last.returncode == 1)

        posts = b.run(HEALTH)
        check("second failed check alerts", len(posts) == 1 and "Sensor Not Logging" in title(posts),
              title(posts))
        check("the alert names both sensors", "sensor-3" in text(posts) and "sensor-9" in text(posts))

        posts = b.run(HEALTH)
        check("third run is quiet", posts == [], title(posts))

        b.scenario("healthy")
        posts = b.run(HEALTH)
        check("recovery is announced", len(posts) == 1 and "Recovered" in title(posts), title(posts))
        check("recovery says everything is logging", "All 9 sensors are logging" in text(posts), text(posts))
        check("recovery clears the state", b.files() == [], str(b.files()))

        # The bug: this second outage of the same sensors, the same day, was
        # suppressed for 24 hours.
        b.scenario("stale")
        b.run(HEALTH)
        posts = b.run(HEALTH)
        check("the same sensors failing again alert again", len(posts) == 1
              and "Sensor Not Logging" in title(posts), title(posts))
    finally:
        b.close()


def health_single_blip_is_not_an_outage() -> None:
    print("health: one missed check is not an outage")
    b = Bench("stale")
    try:
        b.run(HEALTH)
        b.scenario("healthy")
        posts = b.run(HEALTH)
        check("no alert and no recovery notice", posts == [], title(posts))
        check("no state left behind", b.files() == [], str(b.files()))
    finally:
        b.close()


def health_another_sensor_fails_later() -> None:
    print("health: a sensor that fails later alerts without waiting for the reminder")
    b = Bench("stale")
    try:
        b.run(HEALTH)
        b.run(HEALTH)
        b.scenario("stale", soil={"sensor-5": (70.0, 90)})
        posts = b.run(HEALTH)
        check("its first failed check does not alert", posts == [], title(posts))
        posts = b.run(HEALTH)
        check("its second failed check alerts", len(posts) == 1, title(posts))
        body = text(posts)
        check("the alert lists all three", all(s in body for s in ("sensor-3", "sensor-5", "sensor-9")), body)
        new_lines = [line for line in body.splitlines() if "(new)" in line]
        check("only the new one is marked new", len(new_lines) == 1 and "sensor-5" in new_lines[0], str(new_lines))

        # sensor-9 comes back while the other two stay down.
        b.scenario("stale", soil={"sensor-5": (70.0, 90)}, climate={"sensor-9": (44.0, 2)})
        posts = b.run(HEALTH)
        check("a partial recovery is announced once", len(posts) == 1 and "Recovered" in title(posts), title(posts))
        check("and says what is still down", "Still not logging: 2 of 9" in text(posts), text(posts))
    finally:
        b.close()


def health_reminder() -> None:
    print("health: a long outage is repeated once per reminder period")
    b = Bench("stale")
    try:
        b.run(HEALTH)
        b.run(HEALTH)
        b.stamp("down-sensor-3.state", 90000)       # alerted 25 hours ago
        posts = b.run(HEALTH)
        check("reminder is sent", len(posts) == 1 and "Still Not Logging" in title(posts), title(posts))
        check("reminder lists everything that is down", "sensor-9" in text(posts), text(posts))
        posts = b.run(HEALTH)
        check("and not again on the next run", posts == [], title(posts))
    finally:
        b.close()


def health_system_down() -> None:
    print("health: database down")
    b = Bench("influx-down")
    try:
        posts = b.run(HEALTH)
        check("first failed check does not alert", posts == [] and b.last.returncode == 2, title(posts))
        posts = b.run(HEALTH)
        check("second failed check sends a critical alert", len(posts) == 1
              and "System Down" in title(posts), title(posts))
        posts = b.run(HEALTH)
        check("third run is quiet", posts == [], title(posts))
        b.scenario("healthy")
        posts = b.run(HEALTH)
        check("recovery is announced", len(posts) == 1 and "System Recovered" in title(posts), title(posts))
        check("state is cleared", b.files() == [], str(b.files()))
    finally:
        b.close()


def health_slack_failure_is_retried() -> None:
    print("health: an alert Slack did not accept is sent on the next run")
    b = Bench("stale")
    try:
        b.run(HEALTH)
        posts = b.run(HEALTH, env=b.broken_slack_env())
        check("nothing was delivered", posts == [], title(posts))
        check("the sensors are not marked as alerted",
              not any(f.startswith("down-") for f in b.files()), str(b.files()))
        posts = b.run(HEALTH)
        check("the next run delivers it", len(posts) == 1 and "Sensor Not Logging" in title(posts), title(posts))
    finally:
        b.close()


def health_options() -> None:
    print("health: --confirm-checks 1 and --dry-run")
    b = Bench("stale")
    try:
        posts = b.run(HEALTH, "--confirm-checks", "1")
        check("--confirm-checks 1 alerts on the first failure", len(posts) == 1, title(posts))
    finally:
        b.close()
    b = Bench("stale")
    try:
        b.run(HEALTH, "--dry-run")
        posts = b.run(HEALTH, "--dry-run")
        check("a dry run posts nothing", posts == [], title(posts))
        check("a dry run writes no state", b.files() == [], str(b.files()))
    finally:
        b.close()


# ── check-soil-moisture.sh ───────────────────────────────────────────────────

def moisture_reminders_are_per_plant() -> None:
    print("moisture: one plant's alert does not move another plant's reminder")
    b = Bench("dry")            # sensor-4 and sensor-7 are dry
    try:
        posts = b.run(MOISTURE)
        check("both dry plants alert", len(posts) == 1 and "sensor-4" in text(posts)
              and "sensor-7" in text(posts), text(posts))
        check("the query averages the window", any("mean()" in q for q in b.state.queries))

        # 20 hours later a third plant dries out.
        b.stamp("dry-sensor-4.state", 20 * 3600)
        b.stamp("dry-sensor-7.state", 20 * 3600)
        before = b.read("dry-sensor-4.state")
        b.scenario("dry", soil={"sensor-2": (31.0, 2)})
        posts = b.run(MOISTURE)
        body = text(posts)
        check("the new plant alerts", len(posts) == 1 and "sensor-2" in body, body)
        check("the alert names only the new plant", "sensor-4" not in body and "sensor-7" not in body, body)
        # The bug: every dry plant was re-stamped here, so sensor-4's 24 hour
        # reminder restarted each time any other plant alerted.
        check("the other plants' reminder clocks are untouched", b.read("dry-sensor-4.state") == before,
              f"{before} -> {b.read('dry-sensor-4.state')}")

        # 5 more hours: sensor-4 and sensor-7 reach 25 hours, sensor-2 is at 5.
        b.stamp("dry-sensor-4.state", 25 * 3600)
        b.stamp("dry-sensor-7.state", 25 * 3600)
        b.stamp("dry-sensor-2.state", 5 * 3600)
        before = b.read("dry-sensor-2.state")
        posts = b.run(MOISTURE)
        body = text(posts)
        check("the reminder names the two that are due", len(posts) == 1 and "sensor-4" in body
              and "sensor-7" in body and "sensor-2" not in body, body)
        check("and leaves the third plant's clock alone", b.read("dry-sensor-2.state") == before)
    finally:
        b.close()


def moisture_recovery_rearms() -> None:
    print("moisture: watering re-arms the alert")
    b = Bench("dry")
    try:
        b.run(MOISTURE)
        b.scenario("recovered")
        posts = b.run(MOISTURE)
        check("recovery is announced", len(posts) == 1 and "Recovered" in title(posts), title(posts))
        check("state is cleared", b.files() == [], str(b.files()))
        b.scenario("dry")
        posts = b.run(MOISTURE)
        check("drying out again alerts straight away", len(posts) == 1 and "Low" in title(posts), title(posts))
    finally:
        b.close()


def moisture_decimal_threshold() -> None:
    print("moisture: a threshold with a decimal point")
    b = Bench("healthy")
    try:
        # The bug: bash integer arithmetic on "44.5" failed for every plant,
        # each was skipped, and the check exited 0 having checked nothing.
        b.scenario("healthy", soil={"sensor-2": (44.2, 2)})
        posts = b.run(MOISTURE, "--threshold", "44.5", "--hysteresis", "2.5")
        body = text(posts)
        check("the check runs without a shell error",
              "arithmetic" not in b.last.stderr and "syntax error" not in b.last.stderr, b.last.stderr[-300:])
        check("the plant below 44.5 alerts", len(posts) == 1 and "sensor-2" in body and "44.5" in body, body)
        check("exit code says a plant is dry", b.last.returncode == 1, str(b.last.returncode))
        b.scenario("healthy", soil={"sensor-2": (46.9, 2)})
        posts = b.run(MOISTURE, "--threshold", "44.5", "--hysteresis", "2.5")
        check("46.9 is below the re-arm point of 47: still armed, no recovery notice",
              posts == [] and "dry-sensor-2.state" in b.files(), str(b.files()))
        b.scenario("healthy", soil={"sensor-2": (47.0, 2)})
        posts = b.run(MOISTURE, "--threshold", "44.5", "--hysteresis", "2.5")
        check("47.0 re-arms", len(posts) == 1 and "Recovered" in title(posts) and b.files() == [], title(posts))
    finally:
        b.close()


def moisture_slack_failure_is_retried() -> None:
    print("moisture: an alert Slack did not accept is sent on the next run")
    b = Bench("dry")
    try:
        posts = b.run(MOISTURE, env=b.broken_slack_env())
        check("nothing delivered, nothing stamped", posts == [] and b.files() == [], str(b.files()))
        posts = b.run(MOISTURE)
        check("the next run delivers it", len(posts) == 1, title(posts))
    finally:
        b.close()


# ── send-slack-alert.sh ──────────────────────────────────────────────────────

def slack_endpoint_that_never_answers() -> None:
    print("slack: a webhook that accepts the connection and never answers")
    listener = socket.socket()
    listener.bind(("127.0.0.1", 0))
    listener.listen(8)
    held = []
    stop = threading.Event()

    def accept_and_hold() -> None:
        listener.settimeout(0.2)
        while not stop.is_set():
            try:
                held.append(listener.accept()[0])
            except OSError:
                continue

    threading.Thread(target=accept_and_hold, daemon=True).start()
    b = Bench("healthy")
    try:
        env = dict(b.env)
        env["SLACK_WEBHOOK_URL"] = f"http://127.0.0.1:{listener.getsockname()[1]}/hook"
        env["SLACK_MAX_TIME"] = "1"
        started = time.time()
        try:
            p = subprocess.run([str(SLACK), "--no-rate-limit", "--message", "x"], env=env,
                               capture_output=True, text=True, timeout=30, check=False)
            rc = p.returncode
        except subprocess.TimeoutExpired:
            rc = None
        took = time.time() - started
        check("gives up instead of hanging", rc == 3, f"exit {rc} after {took:.0f}s")
        check("within the configured limit", took < 15, f"{took:.0f}s")
        check("all three attempts were made", len(held) == 3, f"{len(held)} connection(s)")
    finally:
        stop.set()
        for conn in held:
            conn.close()
        listener.close()
        b.close()


def main() -> int:
    for case in (
        health_outage_then_same_outage_again,
        health_single_blip_is_not_an_outage,
        health_another_sensor_fails_later,
        health_reminder,
        health_system_down,
        health_slack_failure_is_retried,
        health_options,
        moisture_reminders_are_per_plant,
        moisture_recovery_rearms,
        moisture_decimal_threshold,
        moisture_slack_failure_is_retried,
        slack_endpoint_that_never_answers,
    ):
        case()
    print(f"\nPassed: {PASSED}   Failed: {FAILED}")
    return 1 if FAILED else 0


if __name__ == "__main__":
    sys.exit(main())
