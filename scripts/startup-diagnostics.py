#!/usr/bin/env python3
"""保留启动原始证据；采样仅用于失败后的独立诊断启动，不参与首次门禁计时。"""
import argparse
import json
import os
from pathlib import Path
import re
import shutil
import signal
import subprocess
import time


def process_logs(pids, predicate='process == "Pop"', runner=subprocess.run):
    if not pids or any(type(pid) is not int or pid <= 0 for pid in pids):
        raise ValueError("启动日志需要明确的本次进程PID")
    # 系统日志的墙钟可能早于shell的date；回看日志后按实际PID过滤，旧进程不能使断言通过。
    result = runner(["log", "show", "--last", "10m", "--style", "json", "--predicate", predicate],
                    capture_output=True, text=True, timeout=15)
    if result.returncode != 0:
        raise RuntimeError("系统日志读取失败：" + result.stderr)
    records = json.loads(result.stdout)
    if not isinstance(records, list) or any(not isinstance(item, dict) for item in records):
        raise ValueError("系统日志JSON格式无效")
    if records and not any(type(item.get("processID")) is int for item in records):
        raise ValueError("系统日志缺少processID，不能确认本次进程")
    return [item for item in records if type(item.get("processID")) is int and item["processID"] in pids]


def render_logs(records):
    return "\n".join(f'{item.get("timestamp", "")} Pop[{item["processID"]}:{item.get("threadID", 0)}] '
                     f'[{item.get("subsystem", "")}:{item.get("category", "")}] {item.get("eventMessage", "")}'
                     for item in records)


def read_pids(path):
    pids = [int(value) for value in path.read_text().split()]
    if not pids or any(pid <= 0 for pid in pids):
        raise ValueError("本次启动PID记录为空或无效")
    return set(pids)


def capture(command, destination, timeout=15, cwd=None):
    result = {"command": command}
    with destination.open("w") as output:
        try:
            process = subprocess.run(command, stdout=output, stderr=subprocess.STDOUT,
                                     timeout=timeout, cwd=cwd)
            result["exit_code"] = process.returncode
        except subprocess.TimeoutExpired:
            result["timed_out"] = True
        except OSError as error:
            result["error"] = str(error)
    return result


def launch_pid(entry):
    if (not isinstance(entry, dict) or entry.get("kind") != "launch"
            or type(entry.get("pid")) is not int or entry["pid"] <= 0):
        raise ValueError("缺少进程自报的启动PID")
    return entry["pid"]


def timeline_report(hang_log):
    """只按同一进程的单调时钟算重叠。耗时和门槛判定仍以原 HangLog 为准。"""
    result = {"issues": [], "hangs": [], "events": []}
    trace = Path(str(hang_log) + ".jsonl")
    pid_file = Path(str(hang_log) + ".pid")
    try:
        raw = trace.read_text().splitlines()
        if not raw:
            raise ValueError("时间线为空")
        pid = launch_pid(json.loads(raw[0]))
        result["pid"] = pid
        if pid_file.exists():
            result["observed_pid"] = int(pid_file.read_text())
            if pid != result["observed_pid"]:
                raise ValueError("自报PID与外部观测不一致")
        entries = []
        for number, line in enumerate(raw, 1):
            try:
                item = json.loads(line)
            except json.JSONDecodeError:
                result["issues"].append(f"第{number}行JSON不完整")
                continue
            if (not isinstance(item, dict) or type(item.get("pid")) is not int or item["pid"] != pid
                    or (number > 1 and item.get("kind") == "launch")):
                raise ValueError("同一时间线出现多个进程或启动标记")
            end, start = item.get("uptimeNS"), item.get("startNS")
            kind = item.get("kind")
            if (type(end) is not int or end < 0 or kind not in ("launch", "begin", "end", "event", "stall", "hang")
                    or (kind in ("begin", "end", "event") and not isinstance(item.get("phase"), str))
                    or (kind in ("end", "stall", "hang") and (type(start) is not int or not 0 <= start <= end))):
                result["issues"].append(f"第{number}行时间或阶段无效")
                continue
            entries.append(item)

        spans, pending = [], {}
        for entry in entries:
            kind, end = entry["kind"], entry["uptimeNS"]
            if kind == "begin":
                pending[entry["phase"], end] = entry
            elif kind == "end":
                start = entry["startNS"]
                if pending.pop((entry["phase"], start), None) is None:
                    result["issues"].append("缺少阶段开始记录：" + entry["phase"])
                    continue
                spans.append(entry)
            elif kind == "event":
                result["events"].append(entry)
        if pending:
            result["issues"].append("存在未结束的阶段")
            result["unfinished"] = list(pending.values())
        for hang in (entry for entry in entries if entry["kind"] == "hang"):
            overlaps = []
            for span in spans:
                start, end = span["startNS"], span["uptimeNS"]
                overlap = min(end, hang["uptimeNS"]) - max(start, hang["startNS"])
                if overlap > 0:
                    overlaps.append({"phase": span["phase"], "startNS": start, "endNS": end,
                                     "elapsedMS": (end - start) / 1e6, "overlapMS": overlap / 1e6})
            result["hangs"].append(dict(hang, overlaps=sorted(overlaps, key=lambda s: s["startNS"])))
        original = [line for line in hang_log.read_text().splitlines() if line.startswith("hang ")]
        if len(original) != len(result["hangs"]):
            result["issues"].append("时间线与原始HangLog数量不符")
        for raw_hang, hang in zip(original, result["hangs"]):
            parts = raw_hang.split()
            # HangLog 只保留毫秒，不能用未舍入的时间线数值重新判定门槛。
            if (len(parts) < 3 or type(hang.get("startWall")) not in (int, float)
                    or type(hang.get("waited")) not in (int, float)
                    or not abs(float(parts[1]) - hang["startWall"]) <= 0.00051
                    or not abs(float(parts[2]) - hang["waited"]) <= 0.00051):
                result["issues"].append("时间线与原始HangLog起点或时长不符")
        answered = {entry["startNS"] for entry in result["hangs"]}
        pending = [item for item in entries if item["kind"] == "stall" and item["startNS"] not in answered]
        if pending:
            result["unanswered_stalls"] = pending
            result["issues"].append("停顿尚未结束或缺少对应hang记录")
    except (OSError, ValueError) as error:
        result["issues"].append(str(error))
    return result


def collect_timelines(output, pids_file):
    # 不把这些补采的 PID 写回门禁使用的清单。进程可能在 shell 首次检查前已经退出。
    runs = {}
    pids = set()
    if pids_file and pids_file.is_file() and pids_file.read_text().strip():
        pids = read_pids(pids_file)
    for role in ("startup", "install", "diagnostic"):
        hang_log = output / (role + "-hangs.txt")
        if not hang_log.exists():
            continue
        run = timeline_report(hang_log)
        if "pid" in run:
            for other in runs.values():
                if other.get("pid") == run["pid"]:
                    for affected in (other, run):
                        affected["issues"].append("不同启动出现相同PID，系统日志无法仅按PID区分")
            pids.add(run["pid"])
        runs[role] = run
    (output / "timeline-report.json").write_text(json.dumps(runs, indent=2, ensure_ascii=False) + "\n")
    if pids:
        evidence = output / "evidence-pids.txt"
        evidence.write_text("".join(f"{pid}\n" for pid in sorted(pids)))
        return evidence
    return None


def collect(app, output, start, pids_file=None):
    output.mkdir(parents=True, exist_ok=True)
    root = Path(__file__).resolve().parents[1]
    commands = {
        "source": ["git", "rev-parse", "HEAD"],
        "system": ["sw_vers"],
        "architecture": ["uname", "-m"],
        "signature": ["codesign", "--display", "--verbose=4", str(app)],
        "bundle": ["plutil", "-p", str(app / "Contents/Info.plist")],
    }
    # 时间线缺失或写盘失败时也必须继续收集签名和系统日志。
    timeline_error = None
    try:
        evidence_pids = collect_timelines(output, pids_file)
    except (OSError, ValueError) as error:
        timeline_error = str(error)
        evidence_pids = pids_file if pids_file and pids_file.is_file() and pids_file.stat().st_size else None
    scoped = evidence_pids is not None
    if scoped:
        commands["unified-log"] = ["python3", str(Path(__file__).resolve()), "logs", "--pids-file", str(evidence_pids),
                                   "--raw-json", str(output / "unified-log.json")]
    else:
        # 进程在捕获PID前已崩溃时仅保留未归属诊断；这些日志从不用于成功断言。
        commands["unified-log"] = ["log", "show", "--last", "10m", "--style", "compact", "--predicate", 'process == "Pop"']
    results = {name: capture(command, output / (name + ".txt"), cwd=root)
               for name, command in commands.items()}
    reports = Path.home() / "Library/Logs/DiagnosticReports"
    for report in reports.glob("Pop*"):
        if report.is_file():
            shutil.copyfile(report, output / report.name)
    metadata = {"commands": results, "primary_wall_start": start, "timeline_error": timeline_error,
                "log_scope": "owned-pids" if scoped else "unscoped-no-captured-pids",
                "pid_scope": str(evidence_pids) if scoped else None, "actions": {key: os.environ.get(key) for key in
                ("GITHUB_SHA", "GITHUB_RUN_ID", "GITHUB_RUN_ATTEMPT", "RUNNER_OS", "RUNNER_ARCH")}}
    (output / "metadata.json").write_text(json.dumps(metadata, indent=2) + "\n")


def observed_pid(hang_log, pid_command):
    # 先由带独立日志路径的进程自报，再与唯一活跃的 Pop 进程核对。
    with Path(str(hang_log) + ".jsonl").open() as stream:
        expected = str(launch_pid(json.loads(stream.readline())))
    result = subprocess.run(pid_command or ["pgrep", "-x", "Pop"],
                            capture_output=True, text=True, timeout=1)
    if result.returncode or result.stdout.strip() != expected:
        raise ValueError("诊断进程与自报PID不一致或存在多个Pop")
    return expected


def sample_status(result, raw, pid):
    if result.get("timed_out"):
        return "timeout"
    if result.get("exit_code") != 0:
        return "tool-error"
    if not raw.is_file() or not raw.stat().st_size:
        return "empty"
    text = raw.read_text(errors="replace")
    # 进程名、主线程标题、栈帧三者缺一不能声称拿到了主线程栈。
    if not re.search(rf"(?m)^Process:\s+Pop\s+\[{pid}\]", text):
        return "unconfirmed-process"
    if not re.search(r"(?m)^\s*\d+\s+Thread[^\n]*com\.apple\.main-thread[^\n]*\n\s*\+\s+\d+\s+\S", text):
        return "unconfirmed-main-thread"
    return "main-thread-frames"


def watch(hang_log, output, duration=12, sample_tool="/usr/bin/sample", pid_command=None):
    """只针对独立诊断启动中仍在持续的 stall，串行采样最多三次。"""
    output.mkdir(parents=True, exist_ok=True)
    stopped = False

    def stop(signum, frame):
        nonlocal stopped
        stopped = True

    previous = {sig: signal.signal(sig, stop) for sig in (signal.SIGTERM, signal.SIGINT)}
    deadline = time.monotonic() + duration
    seen, results, pid = set(), [], None
    observer = {"role": "diagnostic", "skipped": []}
    try:
        while not stopped and time.monotonic() < deadline:
            if pid is None:
                try:
                    pid = observed_pid(hang_log, pid_command)
                except (ValueError, OSError, subprocess.TimeoutExpired) as error:
                    observer["pid_error"] = str(error)
                    time.sleep(0.05)
                    continue
                observer.pop("pid_error", None)
                observer["pid"] = int(pid)
                (output / "pid.txt").write_text(pid + "\n")
                Path(str(hang_log) + ".pid").write_text(pid + "\n")
            lines = hang_log.read_text(errors="replace").splitlines() if hang_log.exists() else []
            completed = {line.split()[1] for line in lines if line.startswith("hang ") and len(line.split()) >= 3}
            for line in lines:
                parts = line.split()
                if (len(parts) < 2 or parts[0] != "stall" or
                        not re.fullmatch(r"[0-9]+(?:\.[0-9]+)?", parts[1]) or parts[1] in seen):
                    continue
                stamp = parts[1]
                seen.add(stamp)
                if stamp in completed:
                    observer["skipped"].append({"stall": stamp, "reason": "already-finished"})
                    continue
                if len(results) >= 3 or stopped or time.monotonic() >= deadline:
                    continue
                try:
                    if observed_pid(hang_log, pid_command) != pid:
                        raise ValueError("诊断进程已经更换")
                except (ValueError, OSError, subprocess.TimeoutExpired) as error:
                    observer["skipped"].append({"stall": stamp, "reason": str(error)})
                    continue
                # 核验 PID 需要另起进程，期间停顿可能已经结束。
                if any(line.startswith(f"hang {stamp} ") for line in hang_log.read_text(errors="replace").splitlines()):
                    observer["skipped"].append({"stall": stamp, "reason": "already-finished"})
                    continue
                if stopped or time.monotonic() >= deadline:
                    break
                raw = output / (stamp + ".txt")
                # 缩短采样本身，给系统留出符号化和写文件的时间。
                command = [sample_tool, pid, "1", "10", "-mayDie", "-file", str(raw)]
                if Path("/usr/sbin/taskpolicy").is_file():
                    command = ["/usr/sbin/taskpolicy", "-c", "utility"] + command
                started = time.time()
                result = capture(command, output / (stamp + ".log"),
                                 timeout=min(10, max(0.1, deadline - time.monotonic())))
                result.update(stall=stamp, pid=int(pid), requested_wall=started, finished_wall=time.time(),
                              status=sample_status(result, raw, pid))
                results.append(result)
                # 采样期间主线程可能已经恢复，先重读 HangLog。
                break
            time.sleep(0.05)
    finally:
        for sig, handler in previous.items():
            signal.signal(sig, handler)
        (output / "samples.json").write_text(json.dumps(results, indent=2) + "\n")
        (output / "observer.json").write_text(json.dumps(observer, indent=2, ensure_ascii=False) + "\n")
    return results


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    collect_args = commands.add_parser("collect")
    collect_args.add_argument("--app", type=Path, required=True)
    collect_args.add_argument("--output", type=Path, required=True)
    collect_args.add_argument("--start", required=True)
    collect_args.add_argument("--pids-file", type=Path)
    log_args = commands.add_parser("logs")
    source = log_args.add_mutually_exclusive_group(required=True)
    source.add_argument("--pid", type=int)
    source.add_argument("--pids-file", type=Path)
    log_args.add_argument("--predicate", default='process == "Pop"')
    log_args.add_argument("--raw-json", type=Path)
    watch_args = commands.add_parser("watch")
    watch_args.add_argument("--hang-log", type=Path, required=True)
    watch_args.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    if args.command == "collect":
        collect(args.app, args.output, args.start, args.pids_file)
    elif args.command == "logs":
        pids = read_pids(args.pids_file) if args.pids_file else {args.pid}
        records = process_logs(pids, args.predicate)
        if args.raw_json:
            args.raw_json.write_text(json.dumps(records, ensure_ascii=False, indent=2) + "\n")
        print(render_logs(records))
    else:
        watch(args.hang_log, args.output)


if __name__ == "__main__":
    main()
