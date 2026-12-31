"""运行真实的重启脚本，检查顺序、取消退出和参数传递。"""
import pathlib
import re
import subprocess
import tempfile
import unittest

from update_relaunch_status import status as relaunch_status

SCRIPT = pathlib.Path(__file__).with_name('update-relaunch.sh')


class RelaunchTests(unittest.TestCase):
    def invoke(self, pid, wait, status=0):
        with tempfile.TemporaryDirectory(prefix='pop relaunch ') as folder:
            root = pathlib.Path(folder)
            args = root / 'arguments'
            opener = root / "fake 'open"
            opener.write_text('#!/bin/sh\nprintf "%s\\n" "$@" > "$ARGUMENTS"\nprintf "%s" "$@" >&2\nexit "$STATUS"\n')
            opener.chmod(0o700)
            import os
            env = dict(os.environ, ARGUMENTS=str(args), STATUS=str(status))
            app = str(root / "Pop's app.app")
            result = subprocess.run(['/bin/sh', str(SCRIPT), str(pid), app, str(opener), str(wait),
                                     '--env', 'POP_PLUGIN_DATA_DIR=/tmp/data with spaces'],
                                    env=env, capture_output=True, text=True, timeout=5)
            return result, args.read_text().splitlines() if args.exists() else None, app

    def test_exited_parent_opens_new_instance_and_preserves_arguments(self):
        parent = subprocess.Popen(['true'])
        parent.wait()
        result, args, app = self.invoke(parent.pid, 5)
        self.assertEqual(result.returncode, 0, result.stderr)
        helper = re.search(r'helper_pid=([0-9]+)', result.stdout)[1]
        self.assertEqual(args, ['-n', '--env', 'POP_UPDATE_RELAUNCH_HELPER_PID=' + helper,
                                '--env', 'POP_PLUGIN_DATA_DIR=/tmp/data with spaces', app])
        self.assertNotIn('POP_PLUGIN_DATA_DIR', result.stderr)
        self.assertEqual(relaunch_status(result.stdout, [], '9.9.9'), 'open_succeeded_start_unconfirmed')
        receipt = f'Pop[2000000000:1] Pop 已启动，版本 9.9.9 relaunch_helper_pid={helper} new_pid=2000000000'
        self.assertEqual(relaunch_status(result.stdout, [receipt], '9.9.9'), 'started pid=2000000000')
        self.assertLess(result.stdout.index('old_pid_exited'), result.stdout.index('open_finished status=0'))
        self.assertNotIn('POP_PLUGIN_DATA_DIR', result.stdout)

    def test_running_parent_timeout_never_opens(self):
        parent = subprocess.Popen(['sleep', '10'])
        try:
            result, args, _ = self.invoke(parent.pid, 1)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn('old_pid_timeout', result.stdout)
            self.assertEqual(relaunch_status(result.stdout, [], '9.9.9'), 'old_pid_timeout')
            self.assertIsNone(args)
        finally:
            parent.terminate()
            parent.wait()

    def test_open_failure_preserves_exit_status(self):
        parent = subprocess.Popen(['true'])
        parent.wait()
        result, _, _ = self.invoke(parent.pid, 5, status=7)
        self.assertEqual(result.returncode, 7)
        self.assertIn('open_finished status=7', result.stdout)
        self.assertEqual(relaunch_status(result.stdout, [], '9.9.9'), 'open_failed status=7')

    def test_parent_must_exit_before_open(self):
        parent = subprocess.Popen(['sleep', '0.3'])
        # 回收父进程，避免 Linux 僵尸 PID 使 kill -0 一直成功。
        import threading
        reaper = threading.Thread(target=parent.wait)
        reaper.start()
        result, args, _ = self.invoke(parent.pid, 10)
        reaper.join()
        self.assertEqual(result.returncode, 0, result.stdout)
        self.assertIsNotNone(args)
        self.assertIn('old_pid_exited', result.stdout)


class RelaunchStatusTests(unittest.TestCase):
    start = "helper_started old_pid=43729 helper_pid=43730\n"
    exited = start + "old_pid_exited old_pid=43729\n"
    opened = exited + "open_finished status=0\n"

    def test_partial_helper_logs_do_not_confirm_startup(self):
        receipt = "Pop 已启动，版本 9.9.9 relaunch_helper_pid=43730 new_pid=43731"
        for log, stage in [("", "helper_pending"), (self.start, "old_pid_pending"), (self.exited, "open_pending")]:
            self.assertEqual(relaunch_status(log, [receipt], "9.9.9"), stage)

    def test_previous_fixture_and_plugin_logs_are_not_receipts(self):
        lines = [
            "Pop[43429:1] Pop 已启动，版本 9.9.9",
            "Pop[43429:1] Pop 已启动，版本 9.9.9 relaunch_helper_pid=437300 new_pid=43429",
            "Pop[43729:2] Pop 更新：插件回归 version=9.9.9 zip_loaded=false pending=1",
        ]
        self.assertEqual(relaunch_status(self.opened, lines, "9.9.9"), "open_succeeded_start_unconfirmed")

    def test_receipt_rejects_old_pid_and_unexpected_version(self):
        for version, pid, stage in [("9.9.9", 43729, "invalid_new_pid"), ("9.9.9", 43730, "invalid_new_pid"),
                                    ("0.0.0-ci", 43731, "unexpected_version")]:
            receipt = f"Pop 已启动，版本 {version} relaunch_helper_pid=43730 new_pid={pid}"
            self.assertEqual(relaunch_status(self.opened, [receipt], "9.9.9"), stage)


if __name__ == '__main__':
    unittest.main()
