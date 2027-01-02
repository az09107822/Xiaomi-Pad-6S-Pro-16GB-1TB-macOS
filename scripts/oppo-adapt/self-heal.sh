#!/bin/sh
# 小米平板 6S Pro 双系统自愈体检（借鉴 SD8E 自愈思路，代码自写）
# 只读默认；--repair-safe 只恢复偏好默认值，绝不刷机/格式化/碰 userdata/esp。
set -u
MODE="${1:-status}"
case "$MODE" in
  status|--repair-safe) ;;
  *) echo "用法: self-heal.sh [status|--repair-safe]"; exit 2 ;;
esac
echo "AI_CONCLUSION_SELFHEAL=checking"
# 刷新率偏好
REFRESH="$(defaults read org.unixnu.sheng.refresh rate 2>/dev/null || echo unknown)"
echo "refresh_pref=$REFRESH"
case "$REFRESH" in 60|90|120) echo "refresh_ok=1" ;; *) echo "refresh_ok=0" ;; esac
# swap
SWAP="$(sysctl -n vm.swapusage 2>/dev/null || echo unknown)"
echo "swap=$SWAP"
# 工具目录
for app in "VirtualKeyboard" "ControlCapsule" "TabletHelper" "StatusMonitor" "AudioEQ"; do
  if [ -d "/Applications/$app.app" ] || [ -d "$HOME/Applications/$app.app" ]; then
    echo "tool_${app}=present"
  else
    echo "tool_${app}=missing"
  fi
done
# PD 电压（doctor 同口径，只读）
echo "pd_check=run-doctor"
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
