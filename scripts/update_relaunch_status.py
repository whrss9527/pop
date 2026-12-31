"""只认可本次辅助进程启动的新实例。输出固定阶段和数字，不转发原始系统日志。"""
import pathlib
import re
import sys


def status(helper, app_lines, version):
    started = re.search(r"^helper_started old_pid=([1-9][0-9]*) helper_pid=([1-9][0-9]*)$", helper, re.M)
    if not started:
        return "helper_pending"
    old, helper_pid = started.groups()
    stages = helper.splitlines()
    if f"old_pid_timeout old_pid={old}" in stages:
        return "old_pid_timeout"
    if f"old_pid_exited old_pid={old}" not in stages:
        return "old_pid_pending"
    opened = re.search(r"^open_finished status=([0-9]+)$", helper, re.M)
    if not opened:
        return "open_pending"
    if opened[1] != "0":
        return "open_failed status=" + opened[1]

    receipt = re.compile(r"Pop 已启动，版本 (\S+) relaunch_helper_pid=" + helper_pid + r" new_pid=([1-9][0-9]*)$")
    for line in app_lines:
        match = receipt.search(line.rstrip())
        if not match:
            continue
        if match[2] in (old, helper_pid):
            return "invalid_new_pid"
        if match[1] != version:
            return "unexpected_version"
        return "started pid=" + match[2]
    # open 接受请求不表示程序已进入启动回调。也可能缺少系统日志，不推断失败根因。
    return "open_succeeded_start_unconfirmed"


if __name__ == "__main__":
    try:
        helper = pathlib.Path(sys.argv[1]).read_text(encoding="utf-8", errors="replace")
    except FileNotFoundError:
        helper = ""
    print(status(helper, sys.stdin.read().splitlines(), sys.argv[2]))
