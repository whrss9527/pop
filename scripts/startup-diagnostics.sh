#!/bin/bash
# 发布插件时会启动旧版 Pop，允许它不提供计时。当前源码构建的 CI 要求有效证据。
report_status_item_timing() {
  local timing_log="$1" pid="$2"
  if [ ! -s "$timing_log" ] && [ "${POP_REQUIRE_STATUS_ITEM_TIMING:-0}" != 1 ]; then
    echo '当前 Pop 未提供菜单栏图标计时，仍检查主线程卡顿'
    return 0
  fi
  python3 "$ROOT/scripts/startup-diagnostics.py" status-item --pid "$pid" --log "$timing_log"
}

# 保留原门禁退出码；诊断写盘/采集失败不能把失败洗成通过或掩盖原错误。
preserve_startup_diagnostics() {
  local result=$?
  trap - EXIT
  {
    echo "$result" > "$DIAGNOSTICS/exit-status.txt"
    python3 "$ROOT/scripts/startup-diagnostics.py" collect --app "$APP" --output "$DIAGNOSTICS" \
      --start "$DIAGNOSTIC_START" --pids-file "$DIAGNOSTICS/launch-pids.txt"
  } || echo '::warning::启动诊断归档未完整生成' >&2
  exit "$result"
}
