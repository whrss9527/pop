"""根据整个分支相对 main 的差异选测试，无法确定范围时保留启动测试。"""
import json
import os
import subprocess


def needs_smoke(paths):
    if not paths:
        return True
    bundles = set()
    for path in paths:
        if path.startswith(("docs/", "plugins/")):
            continue
        parts = path.split("/", 2)
        if len(parts) != 3 or parts[0] != "PluginBundles" or not parts[1]:
            return True
        bundles.add(parts[1])
    return len(bundles) > 1


def plan(event, ref, paths, full_pr=False):
    full = event != "push" or ref == "refs/heads/main" or full_pr
    return {
        "xcode": ["16.4", "latest"] if full else ["latest"],
        "systems": ["macos-15", "macos-26"] if full else ["macos-15"],
        "smoke": full or needs_smoke(paths),
        "screenshots": full,
    }


def branch_changes():
    # 关闭重命名推断，移动到 docs/ 的源文件仍按删除处理。路径里可能有换行。
    diff = subprocess.run(
        ["git", "diff", "--no-renames", "--name-only", "-z", "origin/main...HEAD"],
        capture_output=True,
    )
    if diff.returncode:
        print("::warning::无法确定分支改动范围，保留启动测试")
        return []
    return [os.fsdecode(name) for name in diff.stdout.split(b"\0") if name]


def main():
    event, ref = os.environ["GITHUB_EVENT_NAME"], os.environ["GITHUB_REF"]
    paths = branch_changes() if event == "push" and ref != "refs/heads/main" else []
    result = plan(event, ref, paths, os.environ.get("FULL_PR") == "true")
    for key, value in result.items():
        print(f"{key}={json.dumps(value, separators=(',', ':'))}")


if __name__ == "__main__":
    main()
