import importlib.util
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time
import unittest

spec = importlib.util.spec_from_file_location("startup_diagnostics", Path(__file__).with_name("startup-diagnostics.py"))
diagnostics = importlib.util.module_from_spec(spec)
spec.loader.exec_module(diagnostics)


class StartupDiagnosticsTests(unittest.TestCase):
    def testClockBoundaryCannotHideAnInstalledEventFromTheOwnedProcess(self):
        records = [
            {"processID": 54, "timestamp": "2026-10-15 20:12:45.500", "eventMessage": "installed plugin old"},
            {"processID": 55, "timestamp": "2026-10-15 20:12:44.893", "eventMessage": "installed plugin teleprompter"},
        ]

        def query(command, **kwargs):
            available = records
            if "--start" in command:
                lower = command[command.index("--start") + 1]
                available = [item for item in available if item["timestamp"] >= lower]
            return subprocess.CompletedProcess(command, 0, json.dumps(available), "")

        result = diagnostics.process_logs({55}, runner=query)
        self.assertEqual([item["eventMessage"] for item in result], ["installed plugin teleprompter"])
        self.assertIn("Pop[55:", diagnostics.render_logs(result))

    def testOtherProcessCannotSatisfyTheCurrentInstallAssertion(self):
        def query(command, **kwargs):
            return subprocess.CompletedProcess(command, 0, json.dumps([
                {"processID": 54, "eventMessage": "installed plugin teleprompter"}]), "")
        self.assertEqual(diagnostics.process_logs({55}, runner=query), [])

    def testFailedReadCannotReturnApparentlySuccessfulPartialLogs(self):
        def query(command, **kwargs):
            return subprocess.CompletedProcess(command, 7, json.dumps([
                {"processID": 55, "eventMessage": "installed plugin teleprompter"}]), "log store unavailable")
        with self.assertRaises(RuntimeError):
            diagnostics.process_logs({55}, runner=query)

    def testUnknownLogSchemaAndMissingProcessIdentityFailClosed(self):
        for payload in ("not JSON", "{}", '[{"eventMessage":"installed plugin teleprompter"}]'):
            with self.subTest(payload=payload), self.assertRaises(ValueError):
                diagnostics.process_logs({55}, runner=lambda command, **kwargs:
                                         subprocess.CompletedProcess(command, 0, payload, ""))
        with self.assertRaises(ValueError):
            diagnostics.process_logs(set())

    def invoke_exit_hook(self, root, status, broken_output=False):
        output = root / "out"
        if broken_output:
            output.write_text("输出是文件")
        else:
            output.mkdir()
            (output / "startup-hangs.txt").write_text("hang 1 2.040\n")
        scripts = Path(__file__).resolve().parent
        fixture = root / "fixture/scripts"
        fixture.mkdir(parents=True)
        (fixture / "startup-diagnostics.py").write_text('''import json, pathlib, sys
output = pathlib.Path(sys.argv[sys.argv.index('--output') + 1])
(output / 'metadata.json').write_text(json.dumps({'commands': {'source': sys.argv}}))
''')
        environment = dict(os.environ, ROOT=str(fixture.parent), DIAGNOSTICS=str(output),
                           SCRIPTS=str(scripts), APP=str(root / "Pop.app"),
                           DIAGNOSTIC_START="2026-10-15 00:00:00", ORIGINAL_STATUS=str(status))
        result = subprocess.run(["bash", "-c", '''set -euo pipefail
source "$SCRIPTS/startup-diagnostics.sh"
trap preserve_startup_diagnostics EXIT
exit "$ORIGINAL_STATUS"
'''], env=environment, capture_output=True, text=True, timeout=10)
        return result, output

    def test_exit_hook_preserves_failure_and_success_with_raw_hangs(self):
        for status in (0, 1, 7):
            with self.subTest(status=status), tempfile.TemporaryDirectory(prefix="startup ' ") as temporary:
                result, output = self.invoke_exit_hook(Path(temporary), status)
                self.assertEqual(result.returncode, status, result.stderr)
                self.assertEqual((output / "exit-status.txt").read_text().strip(), str(status))
                self.assertEqual((output / "startup-hangs.txt").read_text(), "hang 1 2.040\n")
                metadata = json.loads((output / "metadata.json").read_text())
                self.assertIn("source", metadata["commands"])

    def test_exit_hook_storage_failure_never_changes_original_gate(self):
        for status in (0, 1, 9):
            with self.subTest(status=status), tempfile.TemporaryDirectory() as temporary:
                result, _ = self.invoke_exit_hook(Path(temporary), status, broken_output=True)
                self.assertEqual(result.returncode, status)
                self.assertIn("启动诊断归档未完整生成", result.stderr)

    @staticmethod
    def write_timeline(hang, pid, entries=()):
        trace = Path(str(hang) + ".jsonl")
        trace.write_text("".join(json.dumps(dict({"pid": pid}, **entry)) + "\n" for entry in [
            {"kind": "launch", "uptimeNS": 1}, *entries]))
        return trace

    def test_original_and_diagnostic_clocks_are_never_merged(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            original = root / "startup-hangs.txt"
            original.write_text("stall 42.0\nhang 42.0 2.049\n")
            # 即使 shell 还没看到首个 PID 就退出，仍可按应用自报的值查原进程的系统日志。
            self.write_timeline(original, 33577, [
                {"kind": "begin", "phase": "plugins.loadInstalled", "uptimeNS": 2},
                {"kind": "end", "phase": "plugins.loadInstalled", "startNS": 2, "uptimeNS": 400_000_000},
                {"kind": "begin", "phase": "controller.start", "uptimeNS": 800_000_000},
                {"kind": "begin", "phase": "settings.orderFront", "uptimeNS": 900_000_000},
                {"kind": "end", "phase": "settings.orderFront", "startNS": 900_000_000, "uptimeNS": 1_300_000_000},
                {"kind": "end", "phase": "controller.start", "startNS": 800_000_000, "uptimeNS": 2_250_000_000},
                {"kind": "event", "phase": "settings.first.NSWindowDidUpdateNotification", "uptimeNS": 2_300_000_000},
                {"kind": "hang", "startNS": 1_000_000_000, "uptimeNS": 3_049_000_000, "startWall": 42, "waited": 2.049},
            ])
            diagnostic = root / "diagnostic-hangs.txt"
            diagnostic.write_text("hang 42.0 0.569\n")
            self.write_timeline(diagnostic, 34314, [
                {"kind": "hang", "startNS": 1_000_000_000, "uptimeNS": 1_569_000_000, "startWall": 42, "waited": 0.569},
            ])
            pids_file = root / "launch-pids.txt"
            pids_file.write_text("34314\n")
            evidence = diagnostics.collect_timelines(root, pids_file)
            self.assertEqual(diagnostics.read_pids(evidence), {33577, 34314})
            self.assertEqual(pids_file.read_text(), "34314\n")
            report = json.loads((root / "timeline-report.json").read_text())
            self.assertEqual(report["startup"]["issues"], [])
            self.assertEqual(report["startup"]["pid"], 33577)
            self.assertEqual(report["startup"]["events"][0]["uptimeNS"], 2_300_000_000)
            hang = report["startup"]["hangs"][0]
            self.assertEqual(hang["waited"], 2.049)
            self.assertEqual([(item["phase"], item["overlapMS"]) for item in hang["overlaps"]],
                             [("controller.start", 1250), ("settings.orderFront", 300)])
            self.assertEqual(hang["overlaps"][1]["elapsedMS"], 400)
            self.assertEqual(report["diagnostic"]["pid"], 34314)
            self.assertEqual(report["diagnostic"]["hangs"][0]["overlaps"], [])
            self.assertEqual(original.read_text(), "stall 42.0\nhang 42.0 2.049\n")

    def test_pid_conflicts_reject_attribution_and_truncation_is_reported(self):
        with tempfile.TemporaryDirectory() as temporary:
            hang = Path(temporary) / "startup-hangs.txt"
            hang.write_text("hang 1 2.040\n")
            self.write_timeline(hang, 10, [
                {"kind": "hang", "startNS": 2, "uptimeNS": 3},
                {"kind": "event", "phase": "other-process", "pid": 9, "uptimeNS": 3}])
            report = diagnostics.timeline_report(hang)
            self.assertTrue(report["issues"])
            self.assertEqual(report["hangs"], [])
            trace = self.write_timeline(hang, 10, [{"kind": "begin", "uptimeNS": 3, "phase": "pending"}])
            with trace.open("a") as stream:
                stream.write('{"kind":"hang"')
            report = diagnostics.timeline_report(hang)
            self.assertEqual(report["unfinished"][0]["phase"], "pending")
            self.assertEqual(len(report["issues"]), 3)
            self.assertTrue(trace.read_text().endswith('{"kind":"hang"'))
            Path(str(hang) + ".pid").write_text("7\n")
            report = diagnostics.timeline_report(hang)
            self.assertEqual(report["observed_pid"], 7)
            self.assertIn("PID", report["issues"][0])
            self.assertEqual(report["hangs"], [])

    def test_unfinished_stall_and_mismatched_duration_cannot_look_complete(self):
        with tempfile.TemporaryDirectory() as temporary:
            hang = Path(temporary) / "startup-hangs.txt"
            hang.write_text("hang 10.25 2.000\nstall 17.34\n")
            self.write_timeline(hang, 12, [
                {"kind": "hang", "startNS": 1, "uptimeNS": 2, "startWall": 10.25, "waited": 0.55},
                {"kind": "stall", "startNS": 3, "uptimeNS": 4}])
            report = diagnostics.timeline_report(hang)
            self.assertEqual(len(report["issues"]), 2)
            self.assertEqual(report["unanswered_stalls"][0]["startNS"], 3)

    def test_sampler_requires_self_report_and_matching_unique_live_pid(self):
        with tempfile.TemporaryDirectory() as temporary:
            hang = Path(temporary) / "diagnostic-hangs.txt"
            hang.write_text("stall 1\n")
            with self.assertRaises(OSError):
                diagnostics.observed_pid(hang, ["/bin/echo", "123"])
            self.write_timeline(hang, 123)
            for candidate in ("122", "123\n122"):
                with self.assertRaises(ValueError):
                    diagnostics.observed_pid(hang, ["/bin/echo", candidate])
            out = Path(temporary) / "out"
            result = diagnostics.watch(hang, out, duration=0.2, sample_tool="/missing",
                                       pid_command=["/bin/echo", "122"])
            self.assertEqual(result, [])
            self.assertIn("pid_error", json.loads((out / "observer.json").read_text()))
            self.assertFalse((out / "pid.txt").exists())

    def test_sampler_skips_finished_stalls_and_reports_actual_main_thread_evidence(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            hang = root / "diagnostic-hangs.txt"
            hang.write_text("stall 1\nhang 1 0.569\n")
            self.write_timeline(hang, 123)
            out = root / "out"
            self.assertEqual(diagnostics.watch(hang, out, duration=0.2, sample_tool="/missing",
                                               pid_command=["/bin/echo", "123"]), [])
            self.assertEqual(json.loads((out / "observer.json").read_text())["skipped"][0]["stall"], "1")
            raw = out / "sample.txt"
            success = {"exit_code": 0}
            self.assertEqual(diagnostics.sample_status(success, raw, "123"), "empty")
            raw.write_text("Process: Pop [123]\nCall graph:\n  100 Thread_1 com.apple.main-thread (serial)\n")
            self.assertEqual(diagnostics.sample_status(success, raw, "123"), "unconfirmed-main-thread")
            with raw.open("a") as stream:
                stream.write("  + 100 start (in dyld) + 1\n")
            self.assertEqual(diagnostics.sample_status(success, raw, "123"), "main-thread-frames")
            self.assertEqual(diagnostics.sample_status(success, raw, "999"), "unconfirmed-process")
            self.assertEqual(diagnostics.sample_status({"timed_out": True}, raw, "123"), "timeout")
            self.assertEqual(diagnostics.sample_status({"exit_code": 7}, raw, "123"), "tool-error")

    def test_first_hang_gate_still_fails_at_two_seconds_even_if_reproduction_succeeds(self):
        script = Path(__file__).with_name("launch-smoke.sh").read_text()
        check = script[script.index("check_hangs() {"):script.index("if ! record_launch_pid;")]
        with tempfile.TemporaryDirectory() as temporary:
            hang = Path(temporary) / "startup-hangs.txt"
            for duration, expected in (("1.999", 0), ("2.000", 1), ("2.049", 1)):
                hang.write_text(f"stall 1\nhang 1 {duration}\n")
                result = subprocess.run(["bash", "-c", """
set -euo pipefail
HANG_LOG=$1
dump_logs() { :; }
diagnose_startup_failure() { echo 'independent'; }
""" + check + 'check_hangs "启动"', "check", str(hang)], capture_output=True, text=True, timeout=5)
                self.assertEqual(result.returncode, expected, result.stderr)
                self.assertEqual(result.stdout.count("independent"), expected)

    def test_duplicate_and_malformed_stalls_cannot_escape_or_exceed_sample_budget(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            hang = root / "hang.txt"
            hang.write_text("stall ../escape\nstall 1\nstall 1\nstall 2\nstall 3\nstall 4\nhang 5 2.040\n")
            self.write_timeline(hang, 123)
            tool = root / "sample"
            tool.write_text(f"#!{sys.executable}\nimport pathlib,sys\npathlib.Path(sys.argv[-1]).write_text('raw sample')\n")
            tool.chmod(0o755)
            output = root / "out"
            results = diagnostics.watch(hang, output, duration=1, sample_tool=str(tool),
                                        pid_command=["/bin/echo", "123"])
            self.assertEqual([item["stall"] for item in results], ["1", "2", "3"])
            self.assertEqual(len(list(output.glob("*.log"))), 3)
            self.assertEqual((output / "1.txt").read_text(), "raw sample")
            self.assertFalse((root / "escape.txt").exists())
            self.assertEqual(json.loads((output / "samples.json").read_text()), results)

    def test_no_stall_produces_no_sample(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            hang = root / "hang.txt"
            hang.write_text("hang 1 0.300\n")
            self.write_timeline(hang, 123)
            results = diagnostics.watch(hang, root / "out", duration=0.1, sample_tool="/missing-tool",
                                        pid_command=["/bin/echo", "123"])
            self.assertEqual(results, [])

    def test_tool_timeout_preserves_partial_output_and_bounds_work(self):
        with tempfile.TemporaryDirectory() as temporary:
            path = Path(temporary) / "sample.log"
            started = time.monotonic()
            result = diagnostics.capture([sys.executable, "-u", "-c",
                                          "import time; print('attached'); time.sleep(30)"], path, timeout=0.3)
            self.assertTrue(result["timed_out"])
            self.assertIn("attached", path.read_text())
            self.assertLess(time.monotonic() - started, 5)

    def test_nonzero_and_missing_tool_are_recorded_without_deleting_raw_output(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            result = diagnostics.capture([sys.executable, "-c", "print('permission denied'); exit(7)"], root / "denied.log")
            self.assertEqual(result["exit_code"], 7)
            self.assertIn("permission denied", (root / "denied.log").read_text())
            result = diagnostics.capture(["/missing-startup-sampler"], root / "missing.log")
            self.assertIn("error", result)


if __name__ == "__main__":
    unittest.main()
