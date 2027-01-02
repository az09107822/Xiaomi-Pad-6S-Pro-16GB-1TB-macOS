#!/bin/sh
# 小米平板 6S Pro 双系统自愈体检（借鉴 SD8E 自愈思路，代码自写）
# 只读默认；--repair-safe 只恢复刷新率偏好默认值，绝不刷机/格式化/碰 userdata/esp。
# 更全的 SD8E 适配体检见同目录 sd8e-adapt.sh。
set -u
MODE="${1:-status}"
case "$MODE" in
  status|--repair-safe) ;;
  *) echo "用法: self-heal.sh [status|--repair-safe]"; exit 2 ;;
esac
if [ "$#" -gt 1 ]; then echo "参数太多，只给一个" >&2; exit 2; fi
echo "AI_CONCLUSION_SELFHEAL=checking"
echo "device=Xiaomi-Pad-6S-Pro"
echo "soc=SM8550"
echo "gpu=Adreno740"
REFRESH="$(defaults read org.unixnu.sheng.refresh rate 2>/dev/null || echo unknown)"
echo "refresh_pref=$REFRESH"
case "$REFRESH" in 60|90|120) echo "refresh_ok=1" ;; *) echo "refresh_ok=0" ;; esac
SWAP="$(sysctl -n vm.swapusage 2>/dev/null || echo unknown)"
echo "swap=$SWAP"
echo "swap_pref_enabled=$(defaults read org.unixnu.sheng.swap enabled 2>/dev/null || echo unknown)"
echo "swap_pref_cap_gib=$(defaults read org.unixnu.sheng.swap cap_gib 2>/dev/null || echo unknown)"
APPS_DIR="${SHENG_SD8E_APPS_DIR:-/Applications}"
for app in "VirtualKeyboard" "ControlCapsule" "TabletHelper" "StatusMonitor" "AudioEQ"; do
  if [ -d "$APPS_DIR/$app.app" ] || [ -d "$HOME/Applications/$app.app" ]; then
    echo "tool_${app}=present"
  else
    echo "tool_${app}=missing"
  fi
done
free_kb="$(df -k "$HOME" 2>/dev/null | awk 'NR==2 {print $4}')"
case "$free_kb" in
  ''|*[!0-9]*) echo "disk_free_gib=unknown" ;;
  *) echo "disk_free_gib=$((free_kb / 1024 / 1024))" ;;
esac
echo "remote_pref_enabled=$(defaults read org.unixnu.sheng.remote enabled 2>/dev/null || echo unknown)"
echo "pd_check=run-doctor"
echo "sd8e_full_check=sd8e-adapt.sh-status"
if [ "$MODE" = "--repair-safe" ]; then
  case "$REFRESH" in
    60|90|120) ;;
    *) defaults write org.unixnu.sheng.refresh rate -int 120; echo "repaired=refresh-120" ;;
  esac
  echo "AI_CONCLUSION_SELFHEAL=repair-safe-done"
else
  echo "AI_CONCLUSION_SELFHEAL=status-only"
fi
exit 0
