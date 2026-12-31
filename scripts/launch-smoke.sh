#!/usr/bin/env bash
# 像用户双击一样启动 Pop.app，确认它没有闪退、创建了菜单栏图标，并且首次启动的设置窗口显示在最前面。
# Pop.app 旁边有插件包（scripts/build-app.sh 构建出来的 PopXxx.bundle）时，再测两件事：
#   1. 让 Pop 一起装载这些插件包，确认每个都装载上了；
#   2. 把插件包打成发布用的压缩包放进一个文件夹，当作发布页，设置里要一个插件包的功能，
#      让 Pop 自己下载、校验、解压、装上。
#
# 用法：scripts/launch-smoke.sh <Pop.app 路径>
set -euo pipefail

APP="${1:?用法: scripts/launch-smoke.sh <Pop.app 路径>}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BUNDLE_ID="$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$APP/Contents/Info.plist")"

pkill -x Pop 2>/dev/null || true
# 等上一个 Pop（比如截图时开的）真的退出：还没退干净时 open 可能只是去叫醒它，带的环境变量就不生效了
for _ in $(seq 1 20); do
  pgrep -x Pop > /dev/null || break
  sleep 0.5
done
# 模拟全新安装：清掉上次留下的偏好设置
defaults delete "$BUNDLE_ID" 2>/dev/null || true
xattr -dr com.apple.quarantine "$APP" 2>/dev/null || true

# Pop.app 旁边的插件包
PLUGIN_DIR="$(cd "$(dirname "$APP")" && pwd)"
PLUGINS=()
# 和 PLUGINS 一一对应：插件包里可执行文件的路径（装载后会映射进 Pop 进程）
EXECUTABLES=()
for bundle in "$PLUGIN_DIR"/*.bundle; do
  [ -f "$bundle/Contents/Info.plist" ] || continue
  id="$(/usr/libexec/PlistBuddy -c 'Print :PopPluginID' "$bundle/Contents/Info.plist" 2>/dev/null)" || continue
  executable="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$bundle/Contents/Info.plist" 2>/dev/null)" || continue
  PLUGINS+=("$id")
  EXECUTABLES+=("$(basename "$bundle")/Contents/MacOS/${executable}")
done

# Pop 的主线程卡住超过 0.25 秒时往这个文件里写一行「hang 开始时间 秒数」（HangWatchdog）。
# 旧版本的 Pop（比如「发布插件」用的正式版）不写这个文件
DIAGNOSTICS="${POP_STARTUP_DIAGNOSTICS_DIR:-$ROOT/build/startup-diagnostics}"
mkdir -p "$DIAGNOSTICS"
DIAGNOSTICS="$(cd "$DIAGNOSTICS" && pwd)"
HANG_LOG="$DIAGNOSTICS/startup-hangs.txt"
STATUS_ITEM_LOG="$DIAGNOSTICS/status-item.txt"
: > "$STATUS_ITEM_LOG"
: > "$HANG_LOG"
LAUNCH_PID=""
: > "$DIAGNOSTICS/launch-pids.txt"
DIAGNOSTIC_START="$(date '+%Y-%m-%d %H:%M:%S')"
echo "$DIAGNOSTIC_START" > "$DIAGNOSTICS/primary-start.txt"
source "$ROOT/scripts/startup-diagnostics.sh"
trap preserve_startup_diagnostics EXIT

PRIMARY_ARGS=(--env "POP_HANG_LOG=${HANG_LOG}" --env POP_STARTUP_TRACE=1 --env "POP_STATUS_ITEM_LOG=${STATUS_ITEM_LOG}")
if [ ${#PLUGINS[@]} -gt 0 ]; then
  echo "一起装载的插件包：${PLUGINS[*]}"
  PRIMARY_ARGS+=(--env "POP_PLUGIN_DIR=${PLUGIN_DIR}")
fi
open "${PRIMARY_ARGS[@]}" "$APP"
sleep 10

record_launch_pid() {
  local found
  found="$(pgrep -x Pop || true)"
  [[ "$found" =~ ^[1-9][0-9]*$ ]] || return 1
  LAUNCH_PID="$found"
  echo "$LAUNCH_PID" >> "$DIAGNOSTICS/launch-pids.txt"
}

read_launch_logs() {
  python3 "$ROOT/scripts/startup-diagnostics.py" logs --pid "$LAUNCH_PID" --predicate "$1"
}

dump_logs() {
  echo "---- Pop 的系统日志 ----"
  read_launch_logs 'process == "Pop"' | tail -60 || true
  for report in ~/Library/Logs/DiagnosticReports/Pop*; do
    [ -f "$report" ] || continue
    echo "---- 崩溃报告 $report ----"
    head -c 8000 "$report"
  done
}

# 采样接入会扰动启动，所以只另起一次诊断，不重判或覆盖首次失败。
diagnose_startup_failure() {
  local diagnostic_log="$DIAGNOSTICS/diagnostic-hangs.txt" sampler
  for _ in $(seq 1 20); do
    pgrep -x Pop > /dev/null || break
    sleep 0.1
  done
  if pgrep -x Pop > /dev/null; then
    echo '前次进程尚未退出，跳过独立诊断' > "$DIAGNOSTICS/diagnostic-skipped.txt"
    return 0
  fi
  : > "$diagnostic_log"
  date '+%Y-%m-%d %H:%M:%S' > "$DIAGNOSTICS/diagnostic-start.txt"
  defaults delete "$BUNDLE_ID" 2>/dev/null || true
  python3 "$ROOT/scripts/startup-diagnostics.py" watch --hang-log "$diagnostic_log" \
    --output "$DIAGNOSTICS/sampled-reproduction" &
  sampler=$!
  echo '原始2秒门禁已失败；以下为独立采样启动，不用于重新判定门禁。'
  open --env "POP_PLUGIN_DIR=${PLUGIN_DIR}" --env "POP_HANG_LOG=${diagnostic_log}" \
    --env POP_STARTUP_TRACE=1 "$APP" || true
  wait "$sampler" || true
  if [ -f "$DIAGNOSTICS/sampled-reproduction/pid.txt" ]; then
    cat "$DIAGNOSTICS/sampled-reproduction/pid.txt" >> "$DIAGNOSTICS/launch-pids.txt"
  fi
  pkill -x Pop 2>/dev/null || true
}

# 主线程卡住的地方都列出来，卡了 2 秒以上的算失败：用的时候会觉得 Pop 卡死了
check_hangs() {
  local when="$1"
  [ -s "$HANG_LOG" ] || return 0
  echo "${when}时主线程卡住超过 0.25 秒：$(awk '$1 == "hang" { printf "%s 秒 ", $3 }' "$HANG_LOG")"
  if awk '$1 == "hang" && $3 + 0 >= 2 { bad = 1 } END { exit bad ? 0 : 1 }' "$HANG_LOG"; then
    echo "❌ ${when}时主线程卡了 2 秒以上"
    dump_logs
    if [ "$when" = '启动' ]; then diagnose_startup_failure; fi
    exit 1
  fi
}

if ! record_launch_pid; then
  echo "❌ Pop 启动后没有唯一活跃进程"
  dump_logs
  exit 1
fi

WINDOWS_SCRIPT="$(mktemp -t pop-windows).swift"
cat > "$WINDOWS_SCRIPT" <<'EOF'
import CoreGraphics
let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
let layers = info
    .filter { ($0[kCGWindowOwnerName as String] as? String) == "Pop" }
    .compactMap { $0[kCGWindowLayer as String] as? Int }
print(layers.map(String.init).joined(separator: " "))
EOF
LAYERS="$(swift "$WINDOWS_SCRIPT")"
echo "Pop 的窗口层级：${LAYERS}"

# 首次启动应该弹出设置窗口（普通窗口，层级 0）
if ! grep -qw 0 <<< "$LAYERS"; then
  echo "❌ 没有看到首次启动的设置窗口"
  dump_logs
  exit 1
fi

# 查 Pop 的系统日志里有没有某一行。先整个读出来再查：直接用管道接 grep -q 的话，grep 找到就退出，
# 日志多的时候 log show 会被断管信号结束，在 pipefail 下整条管道算失败，找到了也当成没找到
pop_log_has() {
  local predicate="$1" pattern="$2" logs
  logs="$(read_launch_logs "$predicate" || true)"
  grep -qE "$pattern" <<< "$logs"
}

# 菜单栏图标：macOS 15 及以前是 Pop 自己的窗口（层级 25）；
# macOS 26 起由控制中心托管，只能从 Pop 的日志里看到它请求了 NSStatusItemView 场景，或者和控制中心的场景
# （com.apple.controlcenter）来往。系统日志偶尔会晚到，多等一会儿
has_status_item() {
  grep -qw 25 <<< "$LAYERS" && return 0
  pop_log_has 'process == "Pop"' 'NSStatusItemView|\[com\.apple\.controlcenter:'
}
found_status_item=""
for _ in $(seq 1 15); do
  if has_status_item; then
    found_status_item=1
    break
  fi
  sleep 1
done
if [ -z "$found_status_item" ]; then
  echo "❌ 没有找到菜单栏图标"
  dump_logs
  exit 1
fi

# 首轮主进程的单调时钟区间，与图标存在检查和主线程卡顿门槛分别判定。
status_item_timing_failed=""
report_status_item_timing "$STATUS_ITEM_LOG" "$LAUNCH_PID" || status_item_timing_failed=1

if pop_log_has 'process == "Pop"' 'may order beneath the active application'; then
  echo "❌ 设置窗口是以非前台方式弹出的，会被其他 App 的窗口挡住"
  dump_logs
  exit 1
fi

# 每个插件包都装载上了：日志里有「loaded plugin <ID>」，或者它的可执行文件已经映射进 Pop 进程。
# 系统日志偶尔会晚到、在日志多的时候还会丢几条，所以多等一会儿，也用 lsof 看一眼
if [ ${#PLUGINS[@]} -gt 0 ]; then
  PID="$LAUNCH_PID"
  for _ in $(seq 1 15); do
    PLUGIN_LOG="$(read_launch_logs 'process == "Pop" AND category == "plugins"' || true)"
    MAPPED="$(lsof -p "$PID" 2>/dev/null || true)"
    MISSING=()
    for i in "${!PLUGINS[@]}"; do
      id="${PLUGINS[$i]}"
      grep -q "loaded plugin ${id} " <<< "$PLUGIN_LOG" && continue
      grep -qF "${EXECUTABLES[$i]}" <<< "$MAPPED" && continue
      MISSING+=("$id")
    done
    [ ${#MISSING[@]} -eq 0 ] && break
    sleep 1
  done
  if [ ${#MISSING[@]} -gt 0 ]; then
    echo "❌ 这些插件包没有装载上：${MISSING[*]}"
    echo "$PLUGIN_LOG" | tail -20
    echo "Pop 进程的环境变量：$(ps -E -ww -o command= -p "$PID" 2>/dev/null | grep -o 'POP_[A-Z_]*=[^ ]*' | tr '\n' ' ' || true)"
    dump_logs
    exit 1
  fi
  echo "插件包都装载上了：${PLUGINS[*]}"
  echo "启动时装载插件包用了：$(grep -oE 'loaded [0-9]+ plugins in [0-9]+ ms' <<< "$PLUGIN_LOG" | tail -1 || true)"
fi

pkill -x Pop || true
check_hangs "启动"
if [ -n "$status_item_timing_failed" ]; then
  echo "❌ 缺少有效的首轮启动菜单栏图标计时"
  exit 1
fi
echo "✅ Pop 启动正常：进程存活、有菜单栏图标、设置窗口在最前面"

[ ${#PLUGINS[@]} -gt 0 ] || exit 0

# 从「发布页」装插件包：挑一个 ID 和它提供的功能 ID 一样的插件包（提词器；没有的话用第一个），
# 把这个功能放到圆盘上，Pop 启动时就会去装它的插件包
INSTALL_ID="${PLUGINS[0]}"
for id in "${PLUGINS[@]}"; do
  [ "$id" = teleprompter ] && INSTALL_ID="$id"
done
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")"
SOURCE="$(mktemp -d -t pop-plugin-source)"
"$ROOT/scripts/package-plugins.sh" "$PLUGIN_DIR" "$SOURCE" "$VERSION" > /dev/null
INSTALLED_DIR="$HOME/Library/Application Support/Pop/PluginBundles"
rm -rf "$INSTALLED_DIR"
for _ in $(seq 1 20); do
  pgrep -x Pop > /dev/null || break
  sleep 0.5
done
if pgrep -x Pop > /dev/null; then
  echo "❌ 首轮进程尚未退出，不能验收新的安装进程"
  exit 1
fi
defaults delete "$BUNDLE_ID" 2>/dev/null || true
SETTINGS_HEX="$(python3 -c 'import json, sys; print(json.dumps({"ring": {"slots": ["translate", sys.argv[1], None, None]}, "installedPlugins": ["translate", sys.argv[1]]}).encode().hex())' "$INSTALL_ID")"
defaults write "$BUNDLE_ID" pop.settings.v1 -data "$SETTINGS_HEX"

date '+%Y-%m-%d %H:%M:%S' > "$DIAGNOSTICS/install-start.txt"
HANG_LOG="$DIAGNOSTICS/install-hangs.txt"
: > "$HANG_LOG"
echo "从 ${SOURCE} 装插件包 ${INSTALL_ID}"
open --env "POP_PLUGIN_SOURCE=${SOURCE}" --env "POP_HANG_LOG=${HANG_LOG}" --env POP_STARTUP_TRACE=1 "$APP"
LAUNCH_PID=""
installed=""
for _ in $(seq 1 40); do
  if [ -z "$LAUNCH_PID" ]; then record_launch_pid || true; fi
  if [ -n "$LAUNCH_PID" ] && pop_log_has 'process == "Pop" AND category == "plugins"' "installed plugin ${INSTALL_ID}"; then
    installed=1
    break
  fi
  sleep 1
done
PLUGIN_LOG="$(read_launch_logs 'process == "Pop" AND category == "plugins"' || true)"
pkill -x Pop || true
if [ -z "$installed" ]; then
  echo "❌ 插件包 ${INSTALL_ID} 没有从发布页装上"
  echo "$PLUGIN_LOG" | tail -20
  ls -la "$SOURCE" || true
  dump_logs
  exit 1
fi
if ! grep -q "loaded plugin ${INSTALL_ID} " <<< "$PLUGIN_LOG" || [ ! -d "$INSTALLED_DIR" ]; then
  echo "❌ 插件包 ${INSTALL_ID} 下载了但没有装载"
  echo "$PLUGIN_LOG" | tail -20
  exit 1
fi
echo "装好的插件包：$(ls "$INSTALLED_DIR")"
check_hangs "下载、装插件包"
# 恢复成全新安装的样子，后面的测试不受影响
rm -rf "$INSTALLED_DIR" "$SOURCE"
defaults delete "$BUNDLE_ID" 2>/dev/null || true
echo "✅ 插件包能从发布页下载、校验、装上：${INSTALL_ID}"
