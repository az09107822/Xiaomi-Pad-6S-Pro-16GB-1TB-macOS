#!/bin/sh
# SPDX-License-Identifier: BSD-2-Clause-Patent
# 首次登录自动安装：刷完第一次进桌面自动装工具、开中文/键盘，不用手动跑。
# 由 LaunchAgent org.unixnu.sheng.firstboot 在每次登录时调用；
# 装好后写标记并自我停用。找不到工具包时不写标记，下次登录再试。
set -u
LOCK="$HOME/.sheng-first-boot.lock"
# Stale-lock steal: power loss/kill during install must not block forever.
if ! mkdir "$LOCK" 2>/dev/null; then
  OLD_PID=$(cat "$LOCK/pid" 2>/dev/null || echo "")
  LOCK_MTIME=$(stat -f %m "$LOCK" 2>/dev/null || stat -c %Y "$LOCK" 2>/dev/null || echo 0)
  NOW=$(date +%s)
  if [ -n "$OLD_PID" ] && kill -0 "$OLD_PID" 2>/dev/null; then exit 0; fi  # 活进程永不偷锁
  rm -rf "$LOCK"; mkdir "$LOCK" 2>/dev/null || exit 0
fi
echo $$ > "$LOCK/pid" 2>/dev/null || true
trap 'rm -rf "$LOCK" 2>/dev/null || true' EXIT
MARKER="$HOME/.sheng-first-boot-done"
LOG="$HOME/Library/Logs/sheng-first-boot.log"
mkdir -p "$(dirname "$LOG")" 2>/dev/null || true
# 日志轮转：超过1MB只留尾部，防磁盘满时无限增长
[ -f "$LOG" ] && [ "$(wc -c < "$LOG" 2>/dev/null || echo 0)" -gt 1048576 ] && tail -c 262144 "$LOG" > "$LOG.tmp" 2>/dev/null && mv "$LOG.tmp" "$LOG" 2>/dev/null || true
# 磁盘边界：剩余<2GiB先警告不标记完成，避免解压一半坏掉
FREE_GIB=$(df -g "$HOME" 2>/dev/null | awk 'NR==2{print $4}'); case "$FREE_GIB" in *[!0-9]*|"") FREE_GIB=999;; esac
if [ "$FREE_GIB" -lt 2 ]; then echo "⚠️ 磁盘只剩约${FREE_GIB}GiB，先清理空间再重启继续安装（不标记完成）。"; exit 0; fi
exec >>"$LOG" 2>&1 || true
echo "=== $(date) sheng-first-boot ==="
if [ -f "$MARKER" ]; then
  # 已完成却还被 StartInterval 每5分钟唤醒只会耗电写日志：自我停用后退出。
  echo "已完成，自我停用（工具被删/损坏不自动重装，避免每5分钟杀工具重装循环）。"
  rm -f "$HOME/Library/LaunchAgents/org.unixnu.sheng.firstboot.plist"
  launchctl bootout "gui/$(id -u)/org.unixnu.sheng.firstboot" 2>/dev/null || true
  exit 0
fi
ATTEMPTS_FILE="$HOME/.sheng-first-boot-attempts"
# swap 内置优先：种子自带脚本+开机守护，不等工具包下载/安装；
# 这里再补跑一次 enable（守护已开则幂等），失败不挡进桌面/装工具。
for _sw in "/Library/Application Support/ShengSwap/swap-builtin.sh" \
           "$HOME/Library/Application Support/ShengFirstBoot/swap-builtin.sh"; do
  if [ -f "$_sw" ]; then
    echo "内置 swap：运行 $_sw enable"
    SHENG_SWAP_USER="$(id -un)" sh "$_sw" enable || echo "⚠️ 内置 swap 这次没开起来（见上 SWAP_DIAG_CODE），守护下次开机还会自动试。"
    break
  fi
done
# 主动挂载 esp
if [ ! -d /Volumes/SHENGESP ] && command -v diskutil >/dev/null 2>&1; then
  ESP_DEV=$(diskutil list 2>/dev/null | awk '/SHENGESP/ {print $NF; exit}')
  [ -n "$ESP_DEV" ] && diskutil mount "$ESP_DEV" >/dev/null 2>&1 || true
fi
SETUP=""
# Seed-embedded copy first: works even if esp/sheng-tools was never copied.
EMBED="$HOME/Library/Application Support/ShengFirstBoot"
[ -f "$EMBED/sheng-tools.zip" ] && export SHENG_TOOLS_ZIP="$EMBED/sheng-tools.zip"
for c in "$EMBED/macos-first-setup.sh" \
         "$HOME/sheng-tools/macos-first-setup.sh" \
         /Volumes/SHENGESP/sheng-tools/macos-first-setup.sh \
         "$HOME/Downloads/macos-first-setup.sh"; do
  [ -f "$c" ] && { SETUP="$c"; break; }
done
# esp 里只有 zip 时先解出 setup 脚本
if [ -z "$SETUP" ] && [ -f /Volumes/SHENGESP/sheng-tools/sheng-tools.zip ]; then
  TMP=$(mktemp -d /tmp/sheng-first-boot.XXXXXX)
  if ditto -x -k /Volumes/SHENGESP/sheng-tools/sheng-tools.zip "$TMP" 2>/dev/null; then
    SETUP=$(find "$TMP" -name macos-first-setup.sh | head -n 1)
  fi
fi
if [ -z "$SETUP" ]; then
  echo "没找到安装脚本/工具包，下次登录再试（不写完成标记）。"
  exit 0
fi
# 只有 setup 真找到并要运行时才计数；没找到不烧次数、不自删，
# esp 拷贝迟到多久都能等到（上次事故正是工具包迟到）。
ATTEMPTS=$(cat "$ATTEMPTS_FILE" 2>/dev/null || echo 0)
case "$ATTEMPTS" in *[!0-9]*|"") ATTEMPTS=0;; esac
ATTEMPTS=$((ATTEMPTS+1)); echo "$ATTEMPTS" > "$ATTEMPTS_FILE" 2>/dev/null || true
if [ "$ATTEMPTS" -gt 12 ]; then
  echo "setup 已真跑 $ATTEMPTS 次仍未完成，停止自动重试；手动跑 macos-first-setup.sh 修复。"
  rm -f "$HOME/Library/LaunchAgents/org.unixnu.sheng.firstboot.plist"
  launchctl bootout "gui/$(id -u)/org.unixnu.sheng.firstboot" 2>/dev/null || true
  exit 0
fi
echo "运行 $SETUP"
# 省电段要 sudo 输密码，自动运行时关掉，避免卡住；其余全自动。
SETUP_RC=0
ENABLE_POWER_SAVE=0 SHENG_FIRST_BOOT=1 sh "$SETUP" || SETUP_RC=$?
[ "$SETUP_RC" -ne 0 ] && echo "setup 返回非零($SETUP_RC)，不写完成标记，下次再试。"
if [ "$SETUP_RC" -eq 0 ] && [ -d "$HOME/sheng-tools/控制胶囊.app" ] && [ -d "$HOME/sheng-tools/ShengVirtualKeyboard.app" ] && [ -d "$HOME/sheng-tools/状态小助手.app" ] && [ -d "$HOME/sheng-tools/剪贴板历史.app" ] && [ -d "$HOME/sheng-tools/平板助手.app" ] && [ -d "$HOME/sheng-tools/音效引擎.app" ]; then
  for app in 控制胶囊 ShengVirtualKeyboard 状态小助手 剪贴板历史 平板助手 音效引擎; do
    [ -d "$HOME/sheng-tools/$app.app" ] && open "$HOME/sheng-tools/$app.app" 2>/dev/null || true
  done
  date > "$MARKER"
  rm -f "$HOME/Library/LaunchAgents/org.unixnu.sheng.firstboot.plist" "$ATTEMPTS_FILE"
  launchctl bootout "gui/$(id -u)/org.unixnu.sheng.firstboot" 2>/dev/null || true
  echo "完成：工具已装好并打开，agent 已自我停用。"
else
  echo "工具还没装上，下次登录再试。"
fi
