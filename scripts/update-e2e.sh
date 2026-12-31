#!/usr/bin/env bash
# 端到端测试一键更新：用本地 HTTP 服务器假装 GitHub 发布了 9.9.9，启动 Pop，让它自动检查、下载、校验、替换并重新启动。
# 依次测四种情况：
#   1. 校验和不对：拒绝安装，程序不变；
#   2. 当前版本用证书签名、新版本却是本地签名（设置了 CODESIGN_IDENTITY 时才测）：拒绝安装；
#   3. 正常的新版本：替换成 9.9.9 并重新启动；
#   4. 插件源不可达：确认新实例启动后再检查插件位置。
# 新版本和发布流程一样用 scripts/sign-app.sh 签名（设置了 CODESIGN_IDENTITY 时用证书）。
#
# 用法：scripts/update-e2e.sh <Pop.app>（测试通过后它会变成 9.9.9，请传一份拷贝进来）
set -euo pipefail

APP="${1:?用法: scripts/update-e2e.sh <Pop.app>}"
APP="$(cd "$(dirname "$APP")" && pwd)/$(basename "$APP")"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PORT="${POP_E2E_PORT:-8765}"
WORK="$(mktemp -d -t pop-update-e2e)"
FEED="$WORK/feed"
mkdir -p "$FEED"
SERVER_PID=""
START=""
NEW_PID=""
DOMAIN="io.github.whrss9527.pop.update-test.$(uuidgen)"
PLUGIN_DATA="$WORK/plugin-data"
RELAUNCH_LOG="$WORK/update-relaunch.log"
PLUGIN_SOURCE="http://127.0.0.1:${PORT}/"
BASE="$WORK/original/Pop.app"
# 独立的偏好域和插件数据，不碰已安装 Pop 的设置。
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $DOMAIN" "$APP/Contents/Info.plist"
"$ROOT/scripts/sign-app.sh" "$APP"
ditto "$APP" "$BASE"


cleanup() {
  stop_pop
  defaults delete "$DOMAIN" 2>/dev/null || true
  rm -rf "$WORK"
  if [ -n "$SERVER_PID" ]; then
    kill "$SERVER_PID" 2>/dev/null || true
  fi
}
trap cleanup EXIT

version_of() {
  /usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$1/Contents/Info.plist" 2>/dev/null || true
}

pop_log() {
  log show --start "$START" --style compact --predicate 'process == "Pop"' 2>/dev/null || true
}

fail() {
  echo "---- Pop 的更新日志 ----"
  pop_log | grep -E "Pop 更新|Pop 已启动" | tail -30 || true
  echo "---- 更新辅助进程日志 ----"
  if [ -f "$RELAUNCH_LOG" ]; then cat "$RELAUNCH_LOG"; fi
  echo "---- Pop 进程 ----"
  pgrep -lx Pop || echo "（Pop 没有在运行）"
  echo "---- Pop 最近的系统日志 ----"
  pop_log | tail -40 || true
  for report in ~/Library/Logs/DiagnosticReports/Pop*; do
    [ -f "$report" ] || continue
    echo "---- 崩溃报告 $report ----"
    head -c 6000 "$report"
  done
  echo "❌ $1"
  exit 1
}

# 造一个 9.9.9：复制当前的包，改版本号，签名，打包，写好发布列表。$1：identity（和当前环境一致）或 adhoc
make_release() {
  local dir="$WORK/build-$1"
  rm -rf "$dir" && mkdir -p "$dir"
  ditto "$APP" "$dir/Pop.app"
  /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString 9.9.9" "$dir/Pop.app/Contents/Info.plist"
  /usr/libexec/PlistBuddy -c "Set :PopBuildID update-e2e-new" "$dir/Pop.app/Contents/Info.plist"
  if [ "$1" = "adhoc" ]; then
    CODESIGN_IDENTITY="" "$ROOT/scripts/sign-app.sh" "$dir/Pop.app"
  else
    "$ROOT/scripts/sign-app.sh" "$dir/Pop.app"
  fi
  rm -f "$FEED/Pop-9.9.9.zip"
  (cd "$dir" && ditto -c -k --keepParent Pop.app "$FEED/Pop-9.9.9.zip")
  (cd "$FEED" && shasum -a 256 Pop-9.9.9.zip > SHA256SUMS.txt)
  local size
  size="$(stat -f %z "$FEED/Pop-9.9.9.zip")"
  cat > "$FEED/releases.json" <<JSON
[{"tag_name": "v9.9.9", "name": "Pop 9.9.9", "draft": false, "prerelease": false,
  "html_url": "http://127.0.0.1:${PORT}/releases.json", "published_at": "2026-01-01T00:00:00Z",
  "body": "### 新增\n\n- CI 用来测试一键更新的假版本",
  "assets": [
    {"name": "Pop-9.9.9.zip", "size": ${size}, "browser_download_url": "http://127.0.0.1:${PORT}/Pop-9.9.9.zip"},
    {"name": "SHA256SUMS.txt", "size": 80, "browser_download_url": "http://127.0.0.1:${PORT}/SHA256SUMS.txt"}]}]
JSON
}

stop_pop() {
  pkill -x Pop 2>/dev/null || true
  for _ in $(seq 1 20); do
    pgrep -x Pop > /dev/null || return 0
    sleep 0.5
  done
  pkill -9 -x Pop 2>/dev/null || true
  sleep 1
}

# 启动 Pop：它会马上检查这个假的发布列表，发现新版本就自动安装。
# 像用户双击一样用 open 启动，环境变量用 --env 传进去
launch_pop() {
  stop_pop
  START="$(date '+%Y-%m-%d %H:%M:%S')"
  rm -f "$RELAUNCH_LOG"
  open -n --env "POP_UPDATE_RELAUNCH_LOG=$RELAUNCH_LOG" --env "POP_PLUGIN_DATA_DIR=$PLUGIN_DATA" --env "POP_PLUGIN_SOURCE=$PLUGIN_SOURCE" --env "POP_UPDATE_URL=http://127.0.0.1:${PORT}/releases.json" --env POP_UPDATE_AUTO_INSTALL=1 "$APP"
}

wait_for_log() {
  local pattern="$1" seconds="$2" source="${3:-pop_log}"
  for _ in $(seq 1 "$seconds"); do
    if "$source" | grep "$pattern" >/dev/null; then
      return 0
    fi
    sleep 1
  done
  return 1
}

# 只查本轮新进程，避免上一轮同版本、同名实例的插件日志误通过。
new_log() {
  pop_log | grep -F "Pop[$NEW_PID:"
}

wait_for_relaunch() {
  local deadline=$((SECONDS + 90)) stage="helper_pending"
  NEW_PID=""
  while (( SECONDS < deadline )); do
    stage="$(pop_log | python3 "$ROOT/scripts/update_relaunch_status.py" "$RELAUNCH_LOG" 9.9.9)"
    case "$stage" in
      "started pid="*)
        NEW_PID="${stage#started pid=}"
        pgrep -x Pop | grep -Fx "$NEW_PID" >/dev/null || fail "已收到启动回执，但新进程已退出（${stage}）"
        echo "更新重启：$stage"
        return 0 ;;
      old_pid_timeout|open_failed*|invalid_new_pid|unexpected_version)
        fail "重新启动失败（${stage}）" ;;
    esac
    sleep 1
  done
  fail "未确认本轮新进程启动（${stage}）"
}

ORIGINAL="$(version_of "$APP")"
echo "当前版本：${ORIGINAL}，签名：$(codesign -dvv "$APP" 2>&1 | awk -F= '/^Authority=/{print $2; exit}')"

(cd "$FEED" && exec python3 -m http.server "$PORT" --bind 127.0.0.1 > /dev/null 2>&1) &
SERVER_PID=$!
make_release identity
for _ in $(seq 1 30); do
  curl -sf -o /dev/null "http://127.0.0.1:${PORT}/releases.json" && break
  sleep 0.5
done
curl -sSf -o /dev/null "http://127.0.0.1:${PORT}/releases.json" || fail "本地的假发布服务器没有起来"

echo "==> 1. 校验和不对"
echo "0000000000000000000000000000000000000000000000000000000000000000  Pop-9.9.9.zip" > "$FEED/SHA256SUMS.txt"
launch_pop
wait_for_log "Pop 更新：更新到 9.9.9 失败" 60 || fail "校验和不对时没有报错"
# 失败原因跟着系统语言：runner 是英文系统，本机可能是中文
pop_log | grep -qE "校验和不对|checksum doesn.t match" || fail "失败原因不是校验和"
[ "$(version_of "$APP")" = "$ORIGINAL" ] || fail "校验和不对却换掉了程序"
echo "✅ 拒绝了校验和不对的包"

if [ -n "${CODESIGN_IDENTITY:-}" ]; then
  echo "==> 2. 新版本不是同一个证书签名的"
  make_release adhoc
  launch_pop
  wait_for_log "Pop 更新：更新到 9.9.9 失败" 60 || fail "签名不一致时没有报错"
  pop_log | grep -qE "同一个证书|same certificate" || fail "失败原因不是签名不一致"
  [ "$(version_of "$APP")" = "$ORIGINAL" ] || fail "签名不一致却换掉了程序"
  echo "✅ 拒绝了别的证书签名的包"
fi

# 从本次构建的插件包复制一个真实插件，用新的构建标识重签并发布。
BUNDLES="${POP_E2E_PLUGIN_BUNDLES:-$ROOT/build/ci/DerivedData/Build/Products/Release}"
[ -d "$BUNDLES/PopZip.bundle" ] || fail "没有构建 PopZip.bundle"
mkdir -p "$WORK/new-plugins" "$PLUGIN_DATA/PluginBundles"
ditto "$BUNDLES/PopZip.bundle" "$PLUGIN_DATA/PluginBundles/PopZip.bundle"
"$ROOT/scripts/sign-plugins.sh" "$PLUGIN_DATA/PluginBundles"
ditto "$BUNDLES/PopZip.bundle" "$WORK/new-plugins/PopZip.bundle"
/usr/libexec/PlistBuddy -c 'Set :PopBuildID update-e2e-new' "$WORK/new-plugins/PopZip.bundle/Contents/Info.plist"
"$ROOT/scripts/sign-plugins.sh" "$WORK/new-plugins"
"$ROOT/scripts/package-plugins.sh" "$WORK/new-plugins" "$FEED" 9.9.9
# 把插件放在圆盘上；settings.v1 存的是 JSON Data。
SETTINGS_HEX="$(python3 - <<'PYSETTINGS'
import json
print(json.dumps({'installedPlugins':['zip','unzip'],'movedToPlugins':['zip','unzip'],'ring':{'slots':['zip',None,None,None,None,None,None,None]}}).encode().hex())
PYSETTINGS
)"
defaults write "$DOMAIN" pop.settings.v1 -data "$SETTINGS_HEX"

echo "==> 3. 装着插件包的正常更新"
make_release identity
launch_pop
wait_for_relaunch
pop_log | grep -E "Pop 更新|Pop 已启动" | tail -20 || true
[ "$(version_of "$APP")" = "9.9.9" ] || fail "程序没有被替换成 9.9.9"
wait_for_log '插件回归 version=9.9.9 zip_loaded=true pending=0' 20 new_log || fail "更新后插件包没有立即可用"
new_log | grep '已接收预取插件包 zip' >/dev/null || fail "新版本没有使用预取插件包"
pgrep -x Pop | grep -Fx "$NEW_PID" >/dev/null || fail "更新后新进程没有保持运行"
codesign --verify --deep --strict "$APP" || fail "新程序的签名不完整"
if xattr "$APP" | grep -q com.apple.quarantine; then
  fail "新程序还带着隔离标记"
fi
echo "✅ 一键更新后插件包立即可用"

echo "==> 4. 插件包源不可达时保留圆盘位置"
stop_pop
rm -rf "$APP" "$PLUGIN_DATA"
ditto "$BASE" "$APP"
mkdir -p "$PLUGIN_DATA/PluginBundles"
ditto "$BUNDLES/PopZip.bundle" "$PLUGIN_DATA/PluginBundles/PopZip.bundle"
"$ROOT/scripts/sign-plugins.sh" "$PLUGIN_DATA/PluginBundles"
PLUGIN_SOURCE="http://127.0.0.1:${PORT}/unavailable/"
make_release identity
launch_pop
wait_for_relaunch
wait_for_log '插件回归 version=9.9.9 zip_loaded=false pending=1' 20 new_log || fail "新版本已启动，但插件下载失败时圆盘位置没有保留"
pgrep -x Pop | grep -Fx "$NEW_PID" >/dev/null || fail "插件源不可达时新进程没有保持运行"
[ "$(version_of "$APP")" = "9.9.9" ] || fail "插件下载失败阻止了 App 更新"
echo "✅ 下载失败时保留正在更新的格子"
