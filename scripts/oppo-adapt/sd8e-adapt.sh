#!/bin/sh
# SD8E 思路适配小米平板 6S Pro（sheng / SM8550 / Adreno 740）
# 借鉴 mccding/Snapdragon8Elite-Hackintosh（MIT）自愈/恢复/视频等思路，代码自写。
# 默认全部只读；repair-safe 只补缺失/纠正无效的偏好默认值。
# 绝不刷机、格式化、改分区，不碰 userdata/esp 内容，不引入 GPL Face ID。
set -u

MODE="${1:-status}"
case "$MODE" in
  status|video|recovery-plan|sleep|camera|fingerprint|refresh|repair-safe|report|help) ;;
  *) echo "用法: sd8e-adapt.sh [status|video|recovery-plan|sleep|camera|fingerprint|refresh|repair-safe|report]" >&2; exit 2 ;;
esac
if [ "$#" -gt 1 ]; then
  echo "参数太多，只给一个子命令" >&2; exit 2
fi

# 本机规格（唯一口径，禁止套 SD8E 的 830/SM8750 参数）
DEVICE="Xiaomi-Pad-6S-Pro"
SOC="SM8550"
GPU="Adreno740"
PANEL="NT36532E"
RESOLUTION="3048x2032"
LOGICAL="1524x1016"
MAX_HZ=120
APPS_DIR="${SHENG_SD8E_APPS_DIR:-/Applications}"
ISSUES=0

note_issue() { ISSUES=$((ISSUES + 1)); }

pref() {
  # pref domain key -> value or unknown（只读）
  defaults read "$1" "$2" 2>/dev/null || echo unknown
}

check_refresh() {
  rate="$(pref org.unixnu.sheng.refresh rate)"
  echo "refresh_pref_hz=$rate"
  echo "refresh_panel_max_hz=$MAX_HZ"
  echo "refresh_resolution=$RESOLUTION"
  echo "refresh_logical=$LOGICAL"
  case "$rate" in
    60|90|120) echo "refresh_ok=1" ;;
    144) echo "refresh_ok=0"; echo "refresh_reject=144hz-over-panel-max"; note_issue ;;
    *) echo "refresh_ok=0"; echo "refresh_reject=invalid-pref-repair-safe-sets-120"; note_issue ;;
  esac
}

check_tools() {
  for app in VirtualKeyboard ControlCapsule TabletHelper StatusMonitor AudioEQ; do
    if [ -d "$APPS_DIR/$app.app" ] || [ -d "$HOME/Applications/$app.app" ]; then
      echo "tool_${app}=present"
    else
      echo "tool_${app}=missing"; note_issue
    fi
  done
}

check_swap() {
  echo "swap_pref_enabled=$(pref org.unixnu.sheng.swap enabled)"
  echo "swap_pref_cap_gib=$(pref org.unixnu.sheng.swap cap_gib)"
  swap_line="$(sysctl -n vm.swapusage 2>/dev/null || echo unknown)"
  echo "swap_usage=$swap_line"
  case "$swap_line" in
    *total\ =\ 0.00M*) echo "swap_state=off-or-idle-check-desktop-widget" ;;
    unknown) echo "swap_state=unknown-report-full-output" ;;
    *) echo "swap_state=present" ;;
  esac
}

check_disk() {
  free_kb="$(df -k "$HOME" 2>/dev/null | awk 'NR==2 {print $4}')"
  case "$free_kb" in
    ''|*[!0-9]*) echo "disk_free_gib=unknown" ;;
    *) echo "disk_free_gib=$((free_kb / 1024 / 1024))"
       if [ "$free_kb" -lt 67108864 ]; then echo "disk_ok=0"; note_issue; else echo "disk_ok=1"; fi ;;
  esac
}

check_sleep() {
  pm="$(pmset -g 2>/dev/null || echo unknown)"
  for key in powernap tcpkeepalive displaysleep; do
    val="$(printf '%s\n' "$pm" | awk -v k="$key" '$1==k {print $2; exit}')"
    echo "sleep_${key}=${val:-unknown}"
  done
  echo "sleep_advice=powernap0-tcpkeepalive0-saves-standby"
  echo "sleep_note=deep-sleep-depends-sheng-driver-not-sd8e-params"
}

check_video() {
  echo "video_gpu=$GPU"
  echo "video_soc=$SOC"
  echo "video_driver=NativeMetal-sheng"
  echo "video_sd8e_830_driver=not-applicable"
  if [ -d /System/Library/Frameworks/VideoToolbox.framework ]; then
    echo "video_toolbox=present"
  else
    echo "video_toolbox=unknown"
  fi
  if command -v ffmpeg >/dev/null 2>&1; then echo "video_ffmpeg=present"; else echo "video_ffmpeg=absent-optional"; fi
  echo "video_codecs=h264-hevc-hardware-depends-on-sheng-driver-verify-on-device"
  echo "AI_CONCLUSION_VIDEO=use-sheng-nativemetal-not-adreno830-fullrom"
}

check_camera() {
  cam="$(system_profiler SPCameraDataType 2>/dev/null | head -n 20)"
  if [ -n "$cam" ]; then echo "camera_profiler=reported"; else echo "camera_profiler=unknown"; fi
  echo "camera_driver=sheng-upstream"
  echo "camera_faceid_gpl=not-introduced"
  echo "AI_CONCLUSION_CAMERA=sheng-driver-only-no-sd8e-faceid"
}

check_fingerprint() {
  echo "fingerprint_sensor=FPC1020"
  echo "fingerprint_pref_enabled=$(pref org.unixnu.sheng.fingerprint enabled)"
  if command -v bioutil >/dev/null 2>&1; then echo "fingerprint_bioutil=present"; else echo "fingerprint_bioutil=unknown"; fi
  echo "fingerprint_enroll=user-finger-required-in-settings"
  echo "fingerprint_secure_enclave=absent-apple-pay-unavailable"
  echo "AI_CONCLUSION_FINGERPRINT=fpc1020-native-touchid-enroll-on-device"
}

check_remote() {
  remote="$(pref org.unixnu.sheng.remote enabled)"
  echo "remote_pref_enabled=$remote"
  case "$remote" in
    0|false|unknown) echo "remote_default=off-ok" ;;
    1|true) echo "remote_default=user-enabled-check-capsule" ;;
    *) echo "remote_default=unknown" ;;
  esac
}

recovery_plan() {
  echo "recovery_mode=plan-only-nothing-executed"
  echo "recovery_step1=run-sd8e-adapt-status-and-doctor-first"
  echo "recovery_step2=repair-safe-only-fixes-preference-defaults"
  echo "recovery_step3=esp-rollback-uses-staged-EFI.prev-readback-sha256"
  echo "recovery_step4=flashing-only-follows-docs-one-click-install"
  echo "recovery_never=never-userdata-never-format-esp-never-hardcoded-partition-index"
  echo "recovery_boot=boot_a-only-after-ram-test-and-slot-a-check"
  echo "AI_CONCLUSION_RECOVERY=plan-only-safe-no-destructive-action"
}

repair_safe() {
  rate="$(pref org.unixnu.sheng.refresh rate)"
  case "$rate" in
    60|90|120) echo "repaired_refresh=unchanged-$rate" ;;
    *) defaults write org.unixnu.sheng.refresh rate -int 120 2>/dev/null \
         && echo "repaired_refresh=120" || echo "repaired_refresh=failed" ;;
  esac
  if [ "$(pref org.unixnu.sheng.remote enabled)" = "unknown" ]; then
    defaults write org.unixnu.sheng.remote enabled -bool false 2>/dev/null \
      && echo "repaired_remote_default=off" || echo "repaired_remote_default=failed"
  else
    echo "repaired_remote_default=unchanged-user-choice"
  fi
  if [ "$(pref local.sheng.status-monitor swapWidgetVisible)" = "unknown" ]; then
    defaults write local.sheng.status-monitor swapWidgetVisible -bool true 2>/dev/null \
      && echo "repaired_swap_widget=visible" || echo "repaired_swap_widget=failed"
  else
    echo "repaired_swap_widget=unchanged-user-choice"
  fi
  if [ "$(pref org.unixnu.sheng.audio preset)" = "unknown" ]; then
    defaults write org.unixnu.sheng.audio preset -string movie 2>/dev/null \
      && echo "repaired_audio_preset=movie" || echo "repaired_audio_preset=failed"
  else
    echo "repaired_audio_preset=unchanged-user-choice"
  fi
  echo "AI_CONCLUSION_SD8E=repair-safe-done-preferences-only"
}

status_all() {
  echo "device=$DEVICE"
  echo "soc=$SOC"
  echo "gpu=$GPU"
  echo "panel=$PANEL"
  check_refresh
  check_tools
  check_swap
  check_disk
  check_sleep
  check_remote
  echo "issues=$ISSUES"
  if [ "$ISSUES" -eq 0 ]; then
    echo "AI_CONCLUSION_SD8E=healthy-no-action"
  else
    echo "AI_CONCLUSION_SD8E=issues-found-run-repair-safe-then-doctor"
  fi
}

case "$MODE" in
  help) echo "用法: sd8e-adapt.sh [status|video|recovery-plan|sleep|camera|fingerprint|refresh|repair-safe|report]" ;;
  status) status_all ;;
  report) echo "report_time=$(date '+%Y-%m-%d %H:%M:%S %Z' 2>/dev/null || echo unknown)"; status_all; check_video; check_camera; check_fingerprint; recovery_plan ;;
  video) check_video ;;
  recovery-plan) recovery_plan ;;
  sleep) check_sleep; echo "AI_CONCLUSION_SLEEP=standby-settings-sheng-not-sd8e" ;;
  camera) check_camera ;;
  fingerprint) check_fingerprint ;;
  refresh) check_refresh; echo "AI_CONCLUSION_REFRESH=native-3048x2032-max-120hz" ;;
  repair-safe) repair_safe ;;
esac
exit 0
