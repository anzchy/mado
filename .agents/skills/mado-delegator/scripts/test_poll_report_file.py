"""#1005 WI-5: the agy-auditor's report is watched on the file alone.

herdr lists a pane running `agy -p` as agent `agy` with status `idle` for the whole run and drops it when agy exits
(i1005 investigation), so the status-based report poll would end a live run with `missing-handoff`. `--poll
report-file` runs poll-report.py with an eighth argument `file-only`: `done` once the report is fresh and carries
exactly one `Report-Task: <task>` line, `missing-handoff` once the runner's `<report>.exit` is fresh without such a
report, `timeout` otherwise. No herdr call at all.
"""

import importlib.util
import json
import os
import random
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
LISTEN = HERE / "listen-notify.py"
POLL = HERE / "poll-report.py"
spec = importlib.util.spec_from_file_location("listen_notify_i1005", LISTEN)
listen_notify = importlib.util.module_from_spec(spec)
spec.loader.exec_module(listen_notify)
spec = importlib.util.spec_from_file_location("poll_report_i1005", POLL)
poll_report = importlib.util.module_from_spec(spec)
spec.loader.exec_module(poll_report)

CREATED = 1_800_000_000.0
THREAD = "11111111-2222-4333-8444-555555555555"


def write(path, text, mtime=None):
    path = Path(path)
    path.write_text(text)
    if mtime is not None:
        os.utime(path, (mtime, mtime))


def exit_file(report):
    return Path(str(report) + ".exit")


class FakeClock:
    """A monotonic clock that only sleep() advances."""

    def __init__(self):
        self.now = 0.0
        self.sleeps = []

    def monotonic(self):
        return self.now

    def sleep(self, seconds):
        self.sleeps.append(seconds)
        self.now += seconds


def watch(report, marker, interval=1, max_minutes=1, created=CREATED, sleep=None, monotonic=None):
    clock = FakeClock()
    return poll_report.watch_file(report, created, marker, interval, max_minutes,
                                  sleep=sleep or clock.sleep, monotonic=monotonic or clock.monotonic), clock


class WatchFileTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        self.report = self.root / "i1005-r1-agy1.md"

    def test_done_on_the_third_tick(self):
        calls = []

        def sleep(seconds):
            calls.append(seconds)
            if len(calls) == 2:
                write(self.report, "Report-Task: i1005-r1-agy1\n", CREATED + 1)

        ticks = iter([0, 0, 1, 2, 3])
        outcome = poll_report.watch_file(self.report, CREATED, "i1005-r1-agy1", 1, 1,
                                         sleep=sleep, monotonic=lambda: next(ticks))
        self.assertEqual(outcome, "done")
        self.assertEqual(len(calls), 2)

    def test_ready_report_beats_a_fresh_exit_file(self):
        write(self.report, "Report-Task: i1005-r1-agy1\n", CREATED + 1)
        write(exit_file(self.report), "0\n", CREATED + 1)
        outcome, clock = watch(self.report, "i1005-r1-agy1")
        self.assertEqual(outcome, "done")
        self.assertEqual(clock.sleeps, [])

    def test_fresh_exit_without_a_ready_report_is_missing_handoff_at_the_mtime_boundary(self):
        for label, mtime, expected in (("equal", CREATED, "missing-handoff"), ("after", CREATED + 1, "missing-handoff"),
                                       ("before", CREATED - 0.001, "timeout")):
            with self.subTest(label):
                write(exit_file(self.report), "3\n", mtime)
                outcome, clock = watch(self.report, "i1005-r1-agy1", interval=1, max_minutes=0.05)
                self.assertEqual(outcome, expected)
                if expected == "missing-handoff":
                    self.assertEqual(clock.sleeps, [])
        write(self.report, "Report-Task: i1005-r1-agy1\n", CREATED - 5)
        write(exit_file(self.report), "0\n", CREATED + 1)
        self.assertEqual(watch(self.report, "i1005-r1-agy1")[0], "missing-handoff", "a stale report is not ready")

    def test_timeout_is_bounded_by_max_minutes(self):
        rng = random.Random(1005)
        for _ in range(50):
            interval, minutes = rng.uniform(0.5, 30), rng.uniform(0.01, 2)
            outcome, clock = watch(self.report, "i1005-r1-agy1", interval=interval, max_minutes=minutes)
            label = f"interval={interval} minutes={minutes}"
            self.assertEqual(outcome, "timeout", label)
            self.assertTrue(all(s > 0 for s in clock.sleeps), label)
            self.assertLessEqual(sum(clock.sleeps), minutes * 60 + 1e-6, label)
            self.assertGreaterEqual(sum(clock.sleeps), minutes * 60 - interval - 1e-6, label)

    def _generated(self):
        rng = random.Random(1005)
        pool = ["Report-Task: m", "Report-Task: m0", "Report-Task: m ", "Report-Task:m", " Report-Task: m",
                "Report-Task: x", "VERDICT prose", "COUNT C0 H0 M0 L0 BLOCKING C0 H0"]
        for i in range(200):
            lines = [rng.choice(pool) for _ in range(rng.randint(0, 4))]
            yield i, "\n".join(lines) + "\n", CREATED + rng.choice([0, 0.001, 1, -0.001, -1])

    def test_done_agrees_with_report_evidence(self):
        for i, text, mtime in self._generated():
            report = self.root / f"g{i}.md"
            write(report, text, mtime)
            expected = "done" if poll_report.report_evidence(report, CREATED, "m") == "ready" else "timeout"
            outcome, _ = watch(report, "m", interval=1, max_minutes=1 / 60)
            self.assertEqual(outcome, expected, repr(text) + f" mtime={mtime}")

    def test_a_stale_exit_file_changes_nothing(self):
        for i, text, mtime in self._generated():
            report = self.root / f"s{i}.md"
            write(report, text, mtime)
            without, _ = watch(report, "m", interval=1, max_minutes=1 / 60)
            write(exit_file(report), "0\n", CREATED - 5)
            with_stale, _ = watch(report, "m", interval=1, max_minutes=1 / 60)
            self.assertEqual(without, with_stale, repr(text))


class FileOnlyProcessTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        self.report = self.root / "i1005-r1-agy1.md"
        self.marker = self.root / "HERDR_CALLED"
        self.bin = self.root / "bin"
        self.bin.mkdir()
        self.created = time.time() - 10
        self.config = self.root / "config.json"
        self.config.write_text(json.dumps({"created_at": self.created}))
        self.herdr(idle=False)

    def herdr(self, idle):
        herdr = self.bin / "herdr"
        body = f"#!/bin/sh\ntouch '{self.marker}'\n"
        if idle:
            body += ("printf '%s\\n' '{\"id\":\"cli:agent:get\",\"result\":{\"type\":\"agent_info\","
                     "\"agent\":{\"name\":\"agy-auditor\",\"agent_status\":\"idle\"}}}'\n")
        else:
            body += "exit 1\n"
        herdr.write_text(body)
        herdr.chmod(0o755)

    def run_poll(self, *extra, minutes="1", interval="1"):
        env = dict(os.environ, PATH=str(self.bin) + os.pathsep + os.environ["PATH"])
        args = [sys.executable, str(POLL), "agy-auditor", str(self.report), str(self.config), "i1005-r1-agy1",
                interval, minutes, "1", *extra]
        return subprocess.run(args, capture_output=True, text=True, env=env, timeout=120)

    def test_file_only_process_never_invokes_herdr(self):
        write(self.report, "Report-Task: i1005-r1-agy1\n")
        done = self.run_poll("file-only")
        self.assertEqual((done.returncode, done.stdout), (0, "agy-auditor done\n"), done.stderr)
        self.report.unlink()
        write(exit_file(self.report), "3\n")
        missing = self.run_poll("file-only")
        self.assertEqual((missing.returncode, missing.stdout), (0, "agy-auditor missing-handoff\n"), missing.stderr)
        self.assertFalse(self.marker.exists(), "file-only mode called herdr")

    def test_file_only_process_does_not_call_herdr_on_ticks_before_the_report(self):
        writer = threading.Timer(1.5, lambda: write(self.report, "Report-Task: i1005-r1-agy1\n"))
        writer.start()
        self.addCleanup(writer.cancel)
        done = self.run_poll("file-only")
        self.assertEqual((done.returncode, done.stdout), (0, "agy-auditor done\n"), done.stderr)
        self.assertFalse(self.marker.exists(), "file-only mode called herdr while waiting")

    def test_seven_arguments_keep_status_mode_and_a_bad_eighth_is_a_usage_error(self):
        write(self.report, "Report-Task: i1005-r1-agy1\n")
        for extra in (["fileonly"], ["FILE-ONLY"], [""], ["file-only", "x"]):
            with self.subTest(extra=extra):
                bad = self.run_poll(*extra)
                self.assertNotEqual(bad.returncode, 0)
                self.assertIn("usage", bad.stderr.lower())
                self.assertFalse(self.marker.exists())
        self.herdr(idle=True)
        status = self.run_poll()
        self.assertEqual((status.returncode, status.stdout), (0, "agy-auditor done\n"), status.stderr)
        self.assertTrue(self.marker.exists(), "seven arguments still use herdr agent status")


def parse(poll, task="i1005-r1-agy1", marker=None, handoff="/abs/i1005-r1-agy1.md", event="i1005-r1-agy1-e",
          interval="1", minutes="5", grace="180", state_root="/abs/state"):
    args = listen_notify._build_parser().parse_args([
        "start", "--event", event, "--task", task, "--thread", THREAD, "--agent", "agy-auditor",
        "--handoff", handoff, "--handoff-marker", task if marker is None else marker, "--poll", poll,
        "--interval", interval, "--max-minutes", minutes, "--idle-grace-seconds", grace, "--state-root", state_root,
    ])
    return listen_notify._config_from_args(args)


class ReportFileConfigTests(unittest.TestCase):
    def test_report_file_config_is_report_mode_plus_file_only(self):
        rng = random.Random(1005)
        for i in range(10):
            kwargs = {"task": f"i{i}-r{rng.randint(1, 9)}-agy{rng.randint(1, 2)}", "event": f"ev-{i}",
                      "interval": str(rng.randint(1, 300)), "minutes": str(rng.randint(1, 600)),
                      "grace": str(rng.randint(1, 600))}
            report, file_only = parse("report", **kwargs), parse("report-file", **kwargs)
            for config in (report, file_only):
                del config["created_at"]
            self.assertEqual(file_only["poll"], report["poll"] + ["file-only"], kwargs)
            self.assertEqual({k: v for k, v in file_only.items() if k != "poll"},
                             {k: v for k, v in report.items() if k != "poll"}, kwargs)
            self.assertEqual(file_only["poll_deadline_seconds"], int(kwargs["minutes"]) * 60 + int(kwargs["interval"]) + 10)
            full = dict(file_only, created_at=CREATED)
            listen_notify._validate_config(full)
            legacy = dict(full)
            del legacy["poll_deadline_seconds"]
            self.assertEqual(listen_notify._poll_deadline_seconds(legacy),
                             float(kwargs["minutes"]) * 60 + float(kwargs["interval"]) + 10, kwargs)

    def test_report_file_guards_match_report_mode(self):
        with self.assertRaisesRegex(ValueError, "equal to --task"):
            parse("report-file", marker="other")
        with self.assertRaisesRegex(ValueError, "non-empty"):
            parse("report-file", task=" ", marker=" ")
        config = dict(parse("report-file"), created_at=CREATED)
        moved = dict(config, poll=list(config["poll"]))
        moved["poll"][2] = "/abs/other.md"
        with self.assertRaisesRegex(ValueError, "report path"):
            listen_notify._validate_config(moved)
        renamed = dict(config, poll=list(config["poll"]))
        renamed["poll"][1] = "gpt-auditor"
        with self.assertRaisesRegex(ValueError, "agent"):
            listen_notify._validate_config(renamed)

    def test_changing_an_events_poll_mode_is_an_identity_error(self):
        with tempfile.TemporaryDirectory() as tmp:
            event_dir = Path(tmp) / "events" / "i1005-r1-agy1-e"
            event_dir.mkdir(parents=True)
            report = parse("report", state_root=str(Path(tmp) / "events"))
            file_only = parse("report-file", state_root=str(Path(tmp) / "events"))
            listen_notify.register_event(event_dir, report)
            before = (event_dir / "config.json").read_bytes()
            with self.assertRaises(listen_notify.EventIdentityError):
                listen_notify.register_event(event_dir, file_only)
            self.assertEqual((event_dir / "config.json").read_bytes(), before)


class ReportFileWorkerTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        self.bin = self.root / "bin"
        self.bin.mkdir()
        self.marker = self.root / "HERDR_CALLED"
        (self.bin / "herdr").write_text(f"#!/bin/sh\ntouch '{self.marker}'\nexit 1\n")
        (self.bin / "herdr").chmod(0o755)
        self.captured = self.root / "message.txt"
        (self.bin / "codex").write_text("#!/usr/bin/env python3\nimport os, sys\n"
                                        "open(os.environ['CAPTURED_MESSAGE'], 'w').write(sys.argv[-1])\n"
                                        "print('scratch queued')\n")
        (self.bin / "codex").chmod(0o755)

    def start(self, name, prepare):
        state = self.root / "events"
        event_dir = state / name
        event_dir.mkdir(parents=True)
        report = self.root / f"{name}.md"
        config = parse("report-file", task=name, event=name, handoff=str(report), minutes="1", interval="1",
                       state_root=str(state))
        prepare(report, config["created_at"])
        (event_dir / "config.json").write_text(json.dumps(config))
        env = dict(os.environ, CAPTURED_MESSAGE=str(self.captured), PATH=str(self.bin) + os.pathsep + os.environ["PATH"])
        done = subprocess.run([sys.executable, str(LISTEN), "run", "--event-dir", str(event_dir)],
                              capture_output=True, text=True, env=env, timeout=120)
        self.assertEqual(done.returncode, 0, done.stderr)
        return event_dir, json.loads((event_dir / "poll-result.json").read_text())

    def test_worker_reports_done_without_herdr_even_when_the_report_comes_later(self):
        def later(report, created):
            threading.Timer(1.5, lambda: write(report, "Report-Task: i1005-r1-agy1\n")).start()
        _, result = self.start("i1005-r1-agy1", later)
        self.assertEqual((result["outcome"], result["handoff_evidence"]), ("done", "ready"))
        self.assertIn("i1005-r1-agy1", self.captured.read_text())
        self.assertFalse(self.marker.exists(), "the report-file worker called herdr")

    def test_worker_reports_missing_handoff_from_a_fresh_exit_file(self):
        _, result = self.start("i1005-r1-agy2", lambda report, created: write(exit_file(report), "4\n", created + 1))
        self.assertEqual((result["outcome"], result["handoff_evidence"]), ("missing-handoff", "missing"))
        self.assertFalse(self.marker.exists())


class ExistingListenerSuiteTests(unittest.TestCase):
    def test_the_existing_listener_suite_is_unchanged_and_green(self):
        base = subprocess.run(["git", "merge-base", "HEAD", "origin/main"], cwd=HERE, capture_output=True, text=True)
        if base.returncode == 0:
            diff = subprocess.run(["git", "diff", "--quiet", base.stdout.strip(), "--", "test_listen_notify.py"], cwd=HERE)
            self.assertEqual(diff.returncode, 0, "test_listen_notify.py changed")
        suite = subprocess.run([sys.executable, "-m", "unittest", "test_listen_notify"], cwd=HERE,
                               capture_output=True, text=True, timeout=600)
        self.assertEqual(suite.returncode, 0, suite.stderr[-3000:])



class ReportFileStartedBaselineTests(unittest.TestCase):
    """#1005 review M1: agy can fail (or finish) before the listener is registered; the attempt's .started is the baseline."""

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        self.report = self.root / "i1005-r1-agy1.md"
        self.started = Path(str(self.report) + ".started")

    def config(self, mode="report-file"):
        before = time.time()
        config = parse(mode, handoff=str(self.report), state_root=str(self.root / "events"))
        return config, before

    def test_created_at_is_the_started_time_of_this_attempt(self):
        write(self.started, "Report-Task: i1005-r1-agy1\npid: 1\nstarted: x\n", 1_700_000_000)
        config, _ = self.config()
        self.assertEqual(config["created_at"], 1_700_000_000)
        listen_notify._validate_config(config)

    def test_a_fast_failure_before_registration_is_missing_handoff_not_timeout(self):
        write(self.started, "Report-Task: i1005-r1-agy1\n", 1_700_000_000)
        write(exit_file(self.report), "1\n", 1_700_000_002)
        config, _ = self.config()
        outcome, _ = watch(self.report, "i1005-r1-agy1", created=config["created_at"], max_minutes=0.05)
        self.assertEqual(outcome, "missing-handoff")

    def test_a_report_written_before_registration_is_done_and_ready(self):
        write(self.started, "Report-Task: i1005-r1-agy1\n", 1_700_000_000)
        write(self.report, "Report-Task: i1005-r1-agy1\n", 1_700_000_005)
        config, _ = self.config()
        self.assertEqual(watch(self.report, "i1005-r1-agy1", created=config["created_at"])[0], "done")
        self.assertEqual(poll_report.report_evidence(self.report, config["created_at"], "i1005-r1-agy1"), "ready")

    def test_a_started_file_of_another_attempt_or_mode_does_not_move_the_baseline(self):
        for label, text, mode in (("other attempt", "Report-Task: i1005-r1-agy2\n", "report-file"),
                                  ("prefix", "Report-Task: i1005-r1-agy10\n", "report-file"),
                                  ("duplicate", "Report-Task: i1005-r1-agy1\nReport-Task: i1005-r1-agy1\n", "report-file"),
                                  ("report mode", "Report-Task: i1005-r1-agy1\n", "report")):
            with self.subTest(label):
                write(self.started, text, 1_700_000_000)
                config, before = self.config(mode)
                self.assertGreaterEqual(config["created_at"], before)

    def test_no_started_file_keeps_the_registration_time(self):
        config, before = self.config()
        self.assertGreaterEqual(config["created_at"], before)



class LetteredPaneIdTests(unittest.TestCase):
    """i1005-fix1: herdr pane IDs run p1..p9 then pA, pB, ... (w1:pB opus-imple-2, w1:pF agy-auditor)."""

    def destination_config(self, pane):
        config = dict(parse("report-file"), created_at=CREATED, schema=2)
        config.pop("thread", None)
        config["destination"] = {"kind": "claude-pane", "pane": pane, "terminal_id": "term_6600a2e0eab6d4",
                                 "cwd": "/Users/example/picsee-wt/opus-imple-2"}
        return config

    def test_lettered_and_numbered_pane_ids_are_explicit_pane_ids(self):
        for pane in ("w1:p1", "w1:p9", "w1:pB", "w1:pF", "w2:pZ", "w1:p1a", "w12:pAb3"):
            listen_notify._validate_config(self.destination_config(pane))

    def test_malformed_pane_ids_are_still_refused(self):
        for pane in ("w1:p", "p7", "wA:p1", "w1:p-1", "w1:p_1", "w1:pB ", " w1:pB", "w1:pB\n", "w1:pB;x", "W1:pB", ""):
            with self.assertRaisesRegex(ValueError, "explicit herdr pane ID", msg=repr(pane)):
                listen_notify._validate_config(self.destination_config(pane))

if __name__ == "__main__":
    # The agy-listen-py receipt lane runs this file directly; the summary line is the count the receipt parses.
    outcome = unittest.main(exit=False).result
    print(f"Tests run: {outcome.testsRun}, Failures: {len(outcome.failures)}, Errors: {len(outcome.errors)}, "
          f"Skipped: {len(outcome.skipped)}")
    sys.exit(0 if outcome.wasSuccessful() else 1)
