#!/bin/sh
# SPDX-License-Identifier: BSD-2-Clause-Patent
# macOS 首次设置（sheng）：中文界面 + 拼音输入法、虚拟键盘、爪子图壁纸、
# 可选省电（熄屏后台唤醒关掉、屏幕几分钟自动熄）。
# 在 macOS 里运行一次：sh macos-first-setup.sh
# 每一项都可以单独开关，默认全开；不想开的在命令前加变量关掉，例如：
#   ENABLE_CHINESE=0 sh macos-first-setup.sh           # 不要中文
#   ENABLE_SYSTEM_KEYBOARD=0 sh macos-first-setup.sh   # 关系统自带键盘（默认开，见下）
#   ENABLE_VIRTUAL_KEYBOARD=0 sh macos-first-setup.sh  # 不要我们的悬浮键盘
#   ENABLE_WALLPAPER=0 sh macos-first-setup.sh         # 不要壁纸
#   ENABLE_POWER_SAVE=0 sh macos-first-setup.sh        # 不要省电段（整段跳过）
#   ENABLE_INSTALL_TOOLS=0 sh macos-first-setup.sh     # 不要自动装工具包
#   ENABLE_LOGIN_ITEMS=0 sh macos-first-setup.sh       # 工具不要开机自动出现
# 工具包：自动找已编译好的 sheng-tools（本脚本同目录 / SHENGESP 卷 / 下载文件夹），
# 装到 ~/sheng-tools 并把常用工具加入登录项。找不到只提示，不报错。
# 省电段里每一小项也能单独关（见下面 POWER_SAVE_* 变量）；
# 省电段要用 sudo 改电源设置，会让你输一次开机密码（输的时候不显示，正常）。
# 可重复运行。中文界面要注销重新登录（或重启）才生效。
# 双键盘默认都开（用户要求系统级）：系统键盘管登录/锁屏/密码框，
# 悬浮大按键键盘管桌面打字。两者都开时悬浮键盘开机先收成右下角
# 小按钮（startMinimized），不与系统键盘同时展开叠屏；点小按钮或
# 胶囊「键盘开关」展开。只想要一个：
#   ENABLE_SYSTEM_KEYBOARD=0 sh macos-first-setup.sh        # 只悬浮（开机展开）
#   ENABLE_VIRTUAL_KEYBOARD=0 sh macos-first-setup.sh       # 只系统键盘
# ENABLE_VIRTUAL_KEYBOARD 只控制是否把悬浮键盘加入登录项（见工具包段）。
set -u

ENABLE_CHINESE=${ENABLE_CHINESE:-1}
ENABLE_VIRTUAL_KEYBOARD=${ENABLE_VIRTUAL_KEYBOARD:-1}  # 悬浮键盘加登录项
ENABLE_SYSTEM_KEYBOARD=${ENABLE_SYSTEM_KEYBOARD:-1}    # 系统键盘默认开（登录/锁屏也能打字）
FORCE_INSTALL_TOOLS=${FORCE_INSTALL_TOOLS:-0}          # 1=不比版本强制装工具包
ENABLE_WALLPAPER=${ENABLE_WALLPAPER:-1}
ENABLE_POWER_SAVE=${ENABLE_POWER_SAVE:-1}
ENABLE_INSTALL_TOOLS=${ENABLE_INSTALL_TOOLS:-1}
ENABLE_LOGIN_ITEMS=${ENABLE_LOGIN_ITEMS:-1}
ENABLE_SWAP=${ENABLE_SWAP:-1}
ENABLE_FINGERPRINT=${ENABLE_FINGERPRINT:-1}            # 指纹解锁/授权默认开（FPC1020电源键，需本人录入）                          # swap硬盘当内存默认开（动态32GiB上限，按需增长）
# 省电小项（只在 ENABLE_POWER_SAVE=1 时生效，每项可单独关）：
POWER_SAVE_POWERNAP=${POWER_SAVE_POWERNAP:-1}          # 1=关 powernap（熄屏后台唤醒同步）
POWER_SAVE_TCPKEEPALIVE=${POWER_SAVE_TCPKEEPALIVE:-1}  # 1=关 tcpkeepalive（熄屏保持网络唤醒）
POWER_SAVE_DISPLAYSLEEP_MIN=${POWER_SAVE_DISPLAYSLEEP_MIN:-5}  # 几分钟自动熄屏；0=不改这一项

SETUP_FAILED=0
# setup 锁（与 first-boot 锁不同，避免 first-boot 调 setup 时自锁）：
# 手动跑与 5 分钟重试同时跑会互相杀工具/ditto 同目录，必须串行。
SETUP_LOCK="$HOME/.sheng-first-setup.lock"
if ! mkdir "$SETUP_LOCK" 2>/dev/null; then
  _old_pid=$(cat "$SETUP_LOCK/pid" 2>/dev/null || echo "")
  _lock_mtime=$(stat -f %m "$SETUP_LOCK" 2>/dev/null || stat -c %Y "$SETUP_LOCK" 2>/dev/null || echo 0)
  _now=$(date +%s)
  if [ -n "$_old_pid" ] && kill -0 "$_old_pid" 2>/dev/null && [ $((_now - _lock_mtime)) -lt 1800 ]; then
    echo "另一个 macos-first-setup 正在跑（pid $_old_pid），这次先退出，避免互相打架。" >&2
    exit 1
  fi
  rm -rf "$SETUP_LOCK"; mkdir "$SETUP_LOCK" 2>/dev/null || { echo "拿不到 setup 锁，退出。" >&2; exit 1; }
fi
echo $$ > "$SETUP_LOCK/pid" 2>/dev/null || true
trap 'rm -rf "$SETUP_LOCK" 2>/dev/null || true' EXIT
# defaults 写后读回校验：写失败/被回滚要大声报并让 setup 返回非零，
# first-boot 据此不写完成标记、5 分钟后重试（有 attempts 上限）。
check_default() { # domain key expected_substring label
  _got=$(defaults read "$1" "$2" 2>/dev/null || echo "")
  if [ "$3" = "1" ] || [ "$3" = "0" ]; then
    case "$_got" in
      "$3"|true|false)
        if { [ "$3" = "1" ] && [ "$_got" = "false" ]; } || { [ "$3" = "0" ] && [ "$_got" = "true" ]; }; then
          echo "⚠️ 设置没生效：$4（读回：$_got）。" >&2; SETUP_FAILED=1
        fi ;;
      *) echo "⚠️ 设置没生效：$4（读回：${_got:-空}）。" >&2; SETUP_FAILED=1 ;;
    esac
  else
    case "$_got" in
      *"$3"*) ;;
      *) echo "⚠️ 设置没生效：$4（读回：${_got:-空}）。" >&2; SETUP_FAILED=1 ;;
    esac
  fi
}

# 幂等备份：重复运行不覆盖最初的备份。
# backup_once <源> <备份路径>：备份已存在就跳过（保留最初那份）。
backup_once() {
  if [ -e "$1" ] && [ ! -e "$2" ]; then
    cp -R "$1" "$2" && echo "已备份原来的：$1 -> $2（重复运行不会覆盖这份最初备份）"
  fi
}
# backup_timestamped <文件>：备份名带时间戳，每次一份，互不覆盖。
backup_timestamped() {
  if [ -f "$1" ]; then
    _bak="$1.bak-$(date +%Y%m%d-%H%M%S)-$$"
    cp "$1" "$_bak" && echo "已备份原来的文件：$_bak"
  fi
}

# --- 中文界面 + 拼音输入法 --------------------------------------------------
if [ "$ENABLE_CHINESE" = "1" ]; then
  defaults write NSGlobalDomain AppleLanguages -array "zh-Hans-CN" "en-CN"
  defaults write NSGlobalDomain AppleLocale -string "zh_CN"
  defaults write NSGlobalDomain AppleMeasurementUnits -string "Centimeters"
  defaults write NSGlobalDomain AppleMetricUnits -bool true
  defaults write NSGlobalDomain AppleTemperatureUnit -string "Celsius"
  defaults write NSGlobalDomain AppleICUForce24HourTime -bool true
  defaults write NSGlobalDomain AppleFirstWeekday -dict gregorian -int 2
  defaults write NSGlobalDomain AppleFontSmoothing -int 2
  # 时区 Asia/Shanghai（systemsetup 需管理员，miejianguo NOPASSWD；失败不卡桌面）
  sudo -n systemsetup -settimezone Asia/Shanghai >/dev/null 2>&1 || echo "提醒：时区未自动设置，请在系统设置-通用-日期与时间选上海"
  [ "${SHENG_FIRST_BOOT:-0}" = "1" ] || sudo defaults write /Library/Preferences/.GlobalPreferences AppleLanguages -array "zh-Hans-CN" "en-CN" 2>/dev/null || true
  # 输入法合并：保留已有的第三方输入法（如鼠须管 Rime），只补 ABC+拼音，不覆盖。
  python3 - <<'PYEOF' || { echo "⚠️ 输入法合并没成功，可在系统设置>键盘>输入法手动加拼音。" >&2; SETUP_FAILED=1; }
import os, plistlib, tempfile
path = os.path.expanduser("~/Library/Preferences/com.apple.HIToolbox.plist")
os.makedirs(os.path.dirname(path), exist_ok=True)
try:
    with open(path, "rb") as fh: prefs = plistlib.load(fh)
except Exception:
    prefs = {}
existing = prefs.get("AppleEnabledInputSources") or []
want = [
    {"InputSourceKind": "Keyboard Layout", "KeyboardLayout ID": 252, "KeyboardLayout Name": "ABC"},
    {"Bundle ID": "com.apple.inputmethod.SCIM", "Input Mode": "com.apple.inputmethod.SCIM.ITABC", "InputSourceKind": "Input Mode"},
]
def key(e):
    return (e.get("Bundle ID"), e.get("Input Mode"), e.get("KeyboardLayout ID"), e.get("InputSourceKind"))
seen = {key(e) for e in existing if isinstance(e, dict)}
for e in want:
    if key(e) not in seen:
        existing.append(e); seen.add(key(e))
prefs["AppleEnabledInputSources"] = existing
# 原子写：临时文件+replace，崩溃/断电不截断输入法配置
_fd, _tmp = tempfile.mkstemp(dir=os.path.dirname(path), suffix=".tmp")
try:
    with os.fdopen(_fd, "wb") as fh: plistlib.dump(prefs, fh)
    os.replace(_tmp, path)
except Exception:
    try: os.unlink(_tmp)
    except Exception: pass
    raise
print("输入法已合并（原有第三方输入法如鼠须管保留）。")
PYEOF
  defaults write com.apple.HIToolbox AppleSelectedInputSources -array \
    '{ "Bundle ID" = "com.apple.inputmethod.SCIM"; "Input Mode" = "com.apple.inputmethod.SCIM.ITABC"; "InputSourceKind" = "Input Mode"; }'
  defaults write com.apple.HIToolbox AppleCurrentKeyboardLayoutInputSourceID -string "com.apple.keylayout.ABC"
  check_default NSGlobalDomain AppleLanguages "zh-Hans" "中文界面语言"
  check_default NSGlobalDomain AppleLocale "zh_CN" "中文地区"
  echo "中文界面和拼音已设置，注销重新登录后生效。"
fi

# --- 双键盘（系统键盘 + 悬浮键盘默认都开）-----------------------------------
if [ "$ENABLE_SYSTEM_KEYBOARD" = "1" ]; then
  defaults write com.apple.universalaccess virtualKeyboardOnOff -bool true
  defaults write com.apple.TextInputMenu visible -bool true
  check_default com.apple.universalaccess virtualKeyboardOnOff "1" "系统虚拟键盘开关"
  if [ "$ENABLE_VIRTUAL_KEYBOARD" = "1" ]; then
    # 两者都开：悬浮开机先收成小按钮，不与系统键盘同时展开叠屏
    defaults write org.unixnu.sheng-virtual-keyboard startMinimized -bool true
    echo "系统键盘已开（登录/密码框用）；悬浮键盘开机先收成右下角小按钮，点它展开，不叠屏。"
  else
    echo "系统自带虚拟键盘已开；悬浮键盘不加登录项。"
  fi
else
  defaults write com.apple.universalaccess virtualKeyboardOnOff -bool false
  check_default com.apple.universalaccess virtualKeyboardOnOff "0" "系统虚拟键盘开关"
  defaults write org.unixnu.sheng-virtual-keyboard startMinimized -bool false
  echo "系统自带虚拟键盘已关，用我们的悬浮大按键键盘（开机展开；登录界面仍可临时打开系统键盘）。"
fi

# --- 开机自动登录 / 唤醒不输密码 ---------------------------------------------
# seed 构建时已 --auto-login（prepare-macos-install.py），这里只确认+关锁屏密码，
# 不改账号密码。autoLoginUser 没设时不强行写（需要密码生成 kcpassword）。
AUTO_USER=$(defaults read /Library/Preferences/com.apple.loginwindow autoLoginUser 2>/dev/null || echo "")
if [ -n "$AUTO_USER" ]; then echo "开机自动登录已开（用户 $AUTO_USER），不用输密码。";
else echo "没检测到自动登录设置；重新刷带 init_data 的新 seed 后默认自动登录。"; fi
defaults write com.apple.screensaver askForPassword -int 0 2>/dev/null || true
defaults write com.apple.screensaver askForPasswordDelay -int 0 2>/dev/null || true
check_default com.apple.screensaver askForPassword "0" "唤醒免密码"
# 自动更新：保留检查提醒，关自动下载/安装，避免 installd 反复抢核卡顿
defaults write com.apple.SoftwareUpdate AutomaticCheckEnabled -bool true 2>/dev/null || true
defaults write com.apple.SoftwareUpdate AutomaticDownload -bool false 2>/dev/null || true
defaults write com.apple.SoftwareUpdate AutomaticallyInstallMacOSUpdates -bool false 2>/dev/null || true
check_default com.apple.SoftwareUpdate AutomaticCheckEnabled "1" "自动更新检查"
check_default com.apple.SoftwareUpdate AutomaticDownload "0" "自动更新不自动下载"
check_default com.apple.SoftwareUpdate AutomaticallyInstallMacOSUpdates "0" "自动更新不自动安装"
# 系统优化默认（安全版，见docs/OPTIMIZE.md）：后台治理，不改频率/动画/Dock
defaults write com.apple.assistant.support "Siri Data Sharing Opt-In Status" -int 2 2>/dev/null || true
defaults write com.apple.CrashReporter DialogType -string none 2>/dev/null || true
defaults write com.apple.desktopservices DSDontWriteNetworkStores -bool true 2>/dev/null || true
defaults write com.apple.desktopservices DSDontWriteUSBStores -bool true 2>/dev/null || true
# 注意：这里只写了 defaults 类优化；pmset 类（powermode/hibernate）在
# optimize.sh apply 里，默认不强制低电量（与120Hz冲突）。标记只代表 defaults 段。
defaults write org.unixnu.sheng.optimize applied -bool true 2>/dev/null || true
check_default org.unixnu.sheng.optimize applied "1" "系统优化默认开"
# Dock优化默认开（安全版，见docs/DOCK.md）：关放大官方#357 workaround，可恢复。
# 直接写 defaults 真生效（不依赖工具包先装好）；原值只备份一次，dock.sh revert 还原。
if case "$(defaults read org.unixnu.sheng.dock backed-up 2>/dev/null || echo 0)" in 1|true) false;; *) true;; esac; then
  for _dk in magnification tilesize largesize launchanim show-recents mineffect; do
    defaults write org.unixnu.sheng.dock "orig-$_dk" -string "$(defaults read com.apple.dock "$_dk" 2>/dev/null || echo unset)" 2>/dev/null || true
  done
  defaults write org.unixnu.sheng.dock backed-up -bool true 2>/dev/null || true
fi
# 已应用过就不再覆盖用户后来改的 Dock 设置（重跑 setup 不打架）
DOCK_FRESH=0
if [ "$(defaults read org.unixnu.sheng.dock applied 2>/dev/null || echo 0)" != "1" ]; then
DOCK_FRESH=1
defaults write com.apple.dock magnification -bool false 2>/dev/null || true
defaults write com.apple.dock tilesize -int 48 2>/dev/null || true
defaults write com.apple.dock largesize -int 48 2>/dev/null || true
defaults write com.apple.dock launchanim -bool false 2>/dev/null || true
defaults write com.apple.dock show-recents -bool false 2>/dev/null || true
defaults write com.apple.dock mineffect -string scale 2>/dev/null || true
defaults write org.unixnu.sheng.dock applied -bool true 2>/dev/null || true
fi
check_default org.unixnu.sheng.dock applied "1" "Dock优化默认开"
# 用户后来改 Dock 不算失败：只在本次新应用时校验数值
if [ "$DOCK_FRESH" = "1" ]; then
check_default com.apple.dock magnification "0" "Dock放大关(官方workaround)"
check_default com.apple.dock tilesize "48" "Dock图标48"
fi
# 无障碍大字/好点默认开（安全版，见docs/ACCESSIBILITY.md）：大光标、大侧栏、
# 滚动条常显、双击放宽、不只靠颜色、减透明。直接写 defaults 真生效；
# 原值只备份一次，accessibility.sh revert 精确还原。已应用过不覆盖用户改的。
A11Y_ITEMS="NSGlobalDomain|AppleShowScrollBars|string|Always
NSGlobalDomain|NSTableViewDefaultSizeMode|int|3
NSGlobalDomain|com.apple.mouse.doubleClickThreshold|float|0.9
com.apple.universalaccess|mouseDriverCursorSize|float|2
com.apple.universalaccess|differentiateWithoutColor|bool|true
com.apple.universalaccess|reduceTransparency|bool|true"
if case "$(defaults read org.unixnu.sheng.accessibility backed-up 2>/dev/null || echo 0)" in 1|true) false;; *) true;; esac; then
  _ai=0
  echo "$A11Y_ITEMS" | while IFS='|' read -r _ad _ak _at _av; do
    _ai=$((_ai + 1))
    defaults write org.unixnu.sheng.accessibility "orig-$_ai" -string "$(defaults read "$_ad" "$_ak" 2>/dev/null || echo unset)" 2>/dev/null || true
  done
  defaults write org.unixnu.sheng.accessibility backed-up -bool true 2>/dev/null || true
fi
if [ "$(defaults read org.unixnu.sheng.accessibility applied 2>/dev/null || echo 0)" != "1" ]; then
  echo "$A11Y_ITEMS" | while IFS='|' read -r _ad _ak _at _av; do
    case "$_at" in
      string) defaults write "$_ad" "$_ak" -string "$_av" 2>/dev/null || true ;;
      int) defaults write "$_ad" "$_ak" -int "$_av" 2>/dev/null || true ;;
      float) defaults write "$_ad" "$_ak" -float "$_av" 2>/dev/null || true ;;
      bool) defaults write "$_ad" "$_ak" -bool "$_av" 2>/dev/null || true ;;
    esac
  done
  defaults write org.unixnu.sheng.accessibility applied -bool true 2>/dev/null || true
  check_default NSGlobalDomain AppleShowScrollBars "Always" "滚动条常显"
  check_default NSGlobalDomain NSTableViewDefaultSizeMode "3" "大侧栏图标"
fi
check_default org.unixnu.sheng.accessibility applied "1" "无障碍大字默认开"
# 一键远程SSH系统级默认：脚本随工具包在（清数据重装也在），但默认关闭，
# 绝不自动开启——日常账号可能免密码，开SSH必须本人亲手点，
# 开启生成随机强密码只显示一次（见docs/REMOTE.md）。这里只写默认关状态，
# 重跑不覆盖用户已开启的状态。
defaults read org.openremote enabled >/dev/null 2>&1 || defaults write org.openremote enabled -bool false 2>/dev/null || true
defaults read org.unixnu.sheng.remote enabled >/dev/null 2>&1 || defaults write org.unixnu.sheng.remote enabled -bool false 2>/dev/null || true
echo "一键远程SSH：默认关（平板助手大按钮一键开，随机密码只显示一次）"
echo "两种连接：USB串口看平板助手「USB串口状态」；SSH外网用各自自己的Tailscale账号（docs/BOTH-CONNECT.md）"
# 刷新率系统级默认：面板上限120Hz锁定（内核vsync=120 vsync-fixed=1随构建走）；
# 这里写用户偏好120，清数据重装后first-boot重跑仍默认120。144是OPPO OLED规格，
# 本机LCD硬超有花屏/烧屏风险，不设。平板助手可切60/90/120。
# 只在没设过时写120，重跑不覆盖用户选的60/90省电档
defaults read org.unixnu.sheng.refresh rate >/dev/null 2>&1 || defaults write org.unixnu.sheng.refresh rate -int 120 2>/dev/null || true
echo "刷新率偏好：$(defaults read org.unixnu.sheng.refresh rate 2>/dev/null || echo 120)Hz（默认120，可在平板助手切换）"
# 音效系统级默认：movie预设（6扬声器48kHz保守曲线，EQ引擎见docs/AUDIO.md）
# 只在没设过时写默认，重跑不覆盖用户选的预设/开关
defaults read org.unixnu.sheng.audio preset >/dev/null 2>&1 || defaults write org.unixnu.sheng.audio preset -string movie 2>/dev/null || true
defaults read org.unixnu.sheng.audio enabled >/dev/null 2>&1 || defaults write org.unixnu.sheng.audio enabled -bool true 2>/dev/null || true
echo "音效预设：$(defaults read org.unixnu.sheng.audio preset 2>/dev/null || echo movie)（默认movie，可在平板助手切换）"
# swap 系统级默认：清数据重装后 first-boot 重跑仍开启（约900GiB磁盘，动态上限32GiB按需增长不预占）
if [ "$ENABLE_SWAP" = "1" ]; then
  defaults write org.unixnu.sheng.swap enabled -bool true 2>/dev/null || true
  defaults write org.unixnu.sheng.swap cap_gib -int 32 2>/dev/null || true
  check_default org.unixnu.sheng.swap enabled "1" "swap默认开"
  check_default org.unixnu.sheng.swap cap_gib "32" "swap动态上限32GiB"
  # swap 桌面可见默认：状态小助手桌面小部件默认显示（只在没设过时写，
  # 重跑不覆盖用户隐藏的选择；胶囊 swap 状态条常显不受此偏好影响）
  defaults read local.sheng.status-monitor swapWidgetVisible >/dev/null 2>&1 || defaults write local.sheng.status-monitor swapWidgetVisible -bool true 2>/dev/null || true
  echo "swap 桌面小部件：默认桌面可见（状态小助手菜单可隐藏/找回，胶囊也有 swap 状态条）"
  # 内置优先（种子自带，不用下载工具包），工具包版只是后备。
  if [ -f "/Library/Application Support/ShengSwap/swap-builtin.sh" ]; then
    SHENG_SWAP_USER="$(id -un)" sh "/Library/Application Support/ShengSwap/swap-builtin.sh" enable || { echo "⚠️ 内置 swap 这次没开起来（见上），不影响进桌面，守护下次开机自动试。" >&2; SETUP_FAILED=1; }
  elif [ -f "$HOME/Library/Application Support/ShengFirstBoot/swap-builtin.sh" ]; then
    sh "$HOME/Library/Application Support/ShengFirstBoot/swap-builtin.sh" enable || { echo "⚠️ 内置 swap 这次没开起来（见上），不影响进桌面。" >&2; SETUP_FAILED=1; }
  elif [ -f "$HOME/sheng-tools/oppo-adapt/swap.sh" ]; then
    sh "$HOME/sheng-tools/oppo-adapt/swap.sh" enable || { echo "⚠️ swap 这次没开起来（见上），不影响进桌面，稍后跑 swap.sh enable 重试。" >&2; SETUP_FAILED=1; }
  elif [ -f "$(dirname "$0")/oppo-adapt/swap.sh" ]; then
    sh "$(dirname "$0")/oppo-adapt/swap.sh" enable || { echo "⚠️ swap 这次没开起来（见上），不影响进桌面。" >&2; SETUP_FAILED=1; }
  fi
fi

# 指纹系统级默认：开 bioutil 解锁开关 + sudo pam_tid（有权限才写），清数据重装仍在。
# 录入必须本人手指完成，脚本不录、不读模板。账号免密码+唤醒免密码是用户决定，
# 指纹主要用于授权/sudo/系统设置确认；想锁屏用指纹，录完后在系统设置开锁屏密码。
if [ "$ENABLE_FINGERPRINT" = "1" ]; then
  defaults write org.unixnu.sheng.fingerprint enabled -bool true 2>/dev/null || true
  check_default org.unixnu.sheng.fingerprint enabled "1" "指纹默认开"
  bioutil -w -u 1 2>/dev/null && echo "指纹解锁开关已开（录入：系统设置 > Touch ID 与密码 > 添加指纹，轻触电源键）。" \
    || echo "指纹解锁开关没改成（可能还没录指纹），录完后跑 fingerprint.sh unlock-on。"
  if [ -f "$HOME/sheng-tools/oppo-adapt/fingerprint.sh" ]; then
    sh "$HOME/sheng-tools/oppo-adapt/fingerprint.sh" enable-sudo \
      || { echo "sudo 指纹授权没开成，不影响使用（账号已免密码）。" >&2; SETUP_FAILED=1; }
  fi
fi

# --- 爪子图壁纸 ---------------------------------------------------------------
if [ "$ENABLE_WALLPAPER" = "1" ]; then
  SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
  WALLPAPER=""
  for candidate in "$SCRIPT_DIR/wallpaper.jpg" "$SCRIPT_DIR/../assets/wallpaper.jpg" "$HOME/sheng-tools/wallpaper.jpg" "$HOME/Library/Application Support/ShengFirstBoot/wallpaper.jpg" /Volumes/SHENGESP/sheng-tools/wallpaper.jpg "$HOME/Pictures/wallpaper.jpg"; do
    if [ -f "$candidate" ]; then
      WALLPAPER="$candidate"
      break
    fi
  done
  if [ -n "$WALLPAPER" ]; then
    mkdir -p "$HOME/Pictures"
    if [ -f "$HOME/Pictures/MieJianguo-wallpaper.jpg" ] && \
       ! cmp -s "$WALLPAPER" "$HOME/Pictures/MieJianguo-wallpaper.jpg"; then
      backup_timestamped "$HOME/Pictures/MieJianguo-wallpaper.jpg"
    fi
    cp "$WALLPAPER" "$HOME/Pictures/MieJianguo-wallpaper.jpg"
    osascript -e "tell application \"System Events\" to set picture of every desktop to \"$HOME/Pictures/MieJianguo-wallpaper.jpg\"" 2>/dev/null || \
      echo "壁纸已保存到 ~/Pictures/MieJianguo-wallpaper.jpg，没自动生效的话在系统设置>壁纸里选它。"
  else
    echo "没找到 wallpaper.jpg，跳过壁纸。"
  fi
fi

# --- 省电（可选，默认开；每一小项可单独关）----------------------------------
# 只关“熄屏时后台唤醒”类设置和设自动熄屏，不做任何性能改动。
# 借鉴 OPPO Pad Mini 项目 iPadOS 化思路里“待机别乱唤醒、省电优先”的一面，
# 实现走 macOS 公开 pmset，不依赖其驱动。改电源设置要 sudo 输一次密码。
# 想恢复：sudo pmset -a powernap 1 / sudo pmset -a tcpkeepalive 1 /
#         sudo pmset -a displaysleep 10（分钟数按自己习惯改）
if [ "$ENABLE_POWER_SAVE" = "1" ]; then
  echo "省电设置：接下来可能让你输开机密码（输的时候屏幕上不显示，输完按回车）。"
  if [ "$POWER_SAVE_POWERNAP" = "1" ]; then
    sudo pmset -a powernap 0 2>/dev/null \
      && echo "已关 powernap（熄屏时不再后台唤醒同步，待机更省电）。" \
      || echo "powernap 没改成功（密码不对或系统不支持），跳过，不影响其他设置。"
  fi
  if [ "$POWER_SAVE_TCPKEEPALIVE" = "1" ]; then
    sudo pmset -a tcpkeepalive 0 2>/dev/null \
      && echo "已关 tcpkeepalive（熄屏时不再保持网络唤醒）。" \
      || echo "tcpkeepalive 没改成功，跳过，不影响其他设置。"
  fi
  case "$POWER_SAVE_DISPLAYSLEEP_MIN" in
    ''|*[!0-9]*)
      echo "POWER_SAVE_DISPLAYSLEEP_MIN 不是数字，跳过自动熄屏设置。" ;;
    0)
      echo "自动熄屏这一项按你的设置不改。" ;;
    *)
      sudo pmset -a displaysleep "$POWER_SAVE_DISPLAYSLEEP_MIN" 2>/dev/null \
        && echo "已设为 ${POWER_SAVE_DISPLAYSLEEP_MIN} 分钟没操作就自动熄屏。" \
        || echo "自动熄屏没改成功，跳过，不影响其他设置。" ;;
  esac
fi


# 工具包版本比较：读 VERSION.txt 的 commit 行；装前比一比。
# version_of <目录> 输出 commit 或空。same_or_newer 已装==新包时跳过（FORCE=1 强装）。
tools_commit_of() {
  [ -f "$1/VERSION.txt" ] || return 0
  sed -n 's/^commit: //p' "$1/VERSION.txt" | head -n 1
}
quit_running_tools() {
  for _app in "控制胶囊" "状态小助手" "剪贴板历史" "ShengVirtualKeyboard" "截图取字" "切到安卓" "平板助手" "音效引擎"; do
    osascript -e "tell application \"$_app\" to quit" >/dev/null 2>&1 || true
  done
  # 轮询进程真消失（最多 5 秒）；没消失返回非零，调用方中止覆盖安装，
  # 不能覆盖正在运行的二进制（会崩溃/签名失效）。
  _waited=0
  while [ "$_waited" -lt 5 ]; do
    _alive=0
    for _app in "控制胶囊" "状态小助手" "剪贴板历史" "ShengVirtualKeyboard" "截图取字" "切到安卓" "平板助手" "音效引擎"; do
      if pgrep -f "$HOME/sheng-tools/$_app.app/Contents/MacOS/" >/dev/null 2>&1; then _alive=1; fi
    done
    [ "$_alive" -eq 0 ] && return 0
    sleep 1; _waited=$((_waited + 1))
  done
  echo "⚠️ 旧工具进程 5 秒还没退出，为安全起见中止覆盖安装（先手动退出工具再重跑）。" >&2
  return 1
}
# ditto 是合并拷贝，旧残留文件会留下来；装前把旧目录整体挪走再装，
# 备份去 .app 后缀避免 LaunchServices 收录旧版抢启动。
install_tools_dir() { # $1=源目录
  quit_running_tools || return 1
  if ls "$TOOLS_DEST"/*.app >/dev/null 2>&1; then
    backup_once "$TOOLS_DEST" "$HOME/sheng-tools.first-backup.noindex"
    # 旧备份名迁移：同 bundle ID 旧 app 不再被 LaunchServices 收录
    if [ -d "$HOME/sheng-tools.first-backup" ] && [ ! -e "$HOME/sheng-tools.first-backup.noindex" ]; then
      mv "$HOME/sheng-tools.first-backup" "$HOME/sheng-tools.first-backup.noindex" 2>/dev/null || true
    fi
    # 脚本就在 ~/sheng-tools 里跑时不能删自己所在目录，退回合并拷贝
  fi
  # 原子安装：先装临时目录校验，成功才交换；失败旧工具保留
  _stage="$HOME/.sheng-tools.stage.$$"
  rm -rf "$_stage"; mkdir -p "$_stage"
  if ! { ditto "$1" "$_stage" 2>/dev/null || cp -R "$1"/. "$_stage"/; }; then
    rm -rf "$_stage"; echo "⚠️ 工具拷贝失败，旧工具保留未动。" >&2; return 1
  fi
  ls "$_stage"/*.app >/dev/null 2>&1 || { rm -rf "$_stage"; echo "⚠️ 新工具包里没有 app，旧工具保留。" >&2; return 1; }
  if [ "${SCRIPT_DIR:-}" = "$TOOLS_DEST" ]; then
    ditto "$_stage" "$TOOLS_DEST" 2>/dev/null || cp -R "$_stage"/. "$TOOLS_DEST"/
    rm -rf "$_stage"
  else
    rm -rf "$TOOLS_DEST.prev"
    [ -d "$TOOLS_DEST" ] && mv "$TOOLS_DEST" "$TOOLS_DEST.prev"
    if mv "$_stage" "$TOOLS_DEST"; then rm -rf "$TOOLS_DEST.prev"; else
      [ -d "$TOOLS_DEST.prev" ] && mv "$TOOLS_DEST.prev" "$TOOLS_DEST"
      echo "⚠️ 工具交换失败，已恢复旧工具。" >&2; return 1
    fi
  fi
}

# --- 工具包自动安装（已编译好的 sheng-tools）--------------------------------
# 来源优先级：SHENG_TOOLS_ZIP 环境变量 > 本脚本同目录 > esp 分区
# （只认卷标为 SHENGESP 的卷：/Volumes/SHENGESP/sheng-tools/sheng-tools.zip，
#   刷引导时随 esp-bundle 带过来；别的卷上有同名文件也不认，防装错/装到假包）
# > ~/Downloads。装到 ~/sheng-tools，控制胶囊等工具按这个位置互相查找。
# 工具包旁边有 .sha256 校验文件时必须先验，验不过就停装。
if [ "$ENABLE_INSTALL_TOOLS" = "1" ]; then
  TOOLS_DEST="$HOME/sheng-tools"
  SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
  TOOLS_ZIP=""
  TOOLS_SRC_DIR=""
  # 主动挂载 esp（macOS 默认不自动挂载 SHENGESP）
  if [ ! -d /Volumes/SHENGESP ] && command -v diskutil >/dev/null 2>&1; then
    ESP_DEV=$(diskutil list 2>/dev/null | awk '/SHENGESP/ {print $NF; exit}')
    [ -n "$ESP_DEV" ] && diskutil mount "$ESP_DEV" >/dev/null 2>&1 || true
  fi
  for candidate in \
    "${SHENG_TOOLS_ZIP:-}" \
    "$SCRIPT_DIR/sheng-tools.zip" \
    "$SCRIPT_DIR/../sheng-tools/sheng-tools.zip" \
    /Volumes/SHENGESP/sheng-tools/sheng-tools.zip \
    "$HOME/Downloads/sheng-tools.zip"; do
    if [ -n "$candidate" ] && [ -f "$candidate" ]; then
      TOOLS_ZIP="$candidate"
      break
    fi
  done
  if [ -z "$TOOLS_ZIP" ]; then
    for candidate in "$SCRIPT_DIR/sheng-tools" /Volumes/SHENGESP/sheng-tools; do
      if [ -d "$candidate" ] && ls "$candidate"/*.app >/dev/null 2>&1; then
        TOOLS_SRC_DIR="$candidate"
        break
      fi
    done
  fi

  if [ "$SCRIPT_DIR" = "$TOOLS_DEST" ] && ls "$TOOLS_DEST"/*.app >/dev/null 2>&1; then
    echo "工具包已经在 ~/sheng-tools，不用再装。"
  elif [ -n "$TOOLS_ZIP" ]; then
    echo "找到工具包：$TOOLS_ZIP"
    # 有 .sha256 就必须验：对不上说明文件坏了或被换过，停装，别装坏包。
    if [ -f "$TOOLS_ZIP.sha256" ]; then
      EXPECTED_SHA=$(awk 'NR==1 {print tolower($1)}' "$TOOLS_ZIP.sha256" 2>/dev/null || echo "")
      ACTUAL_SHA=""
      if command -v shasum >/dev/null 2>&1; then
        ACTUAL_SHA=$(shasum -a 256 "$TOOLS_ZIP" 2>/dev/null | awk '{print tolower($1)}')
      elif command -v sha256sum >/dev/null 2>&1; then
        ACTUAL_SHA=$(sha256sum "$TOOLS_ZIP" 2>/dev/null | awk '{print tolower($1)}')
      fi
      case "$EXPECTED_SHA" in
        *[!0-9a-f]*|'')
          echo "⚠️ 工具包的校验文件（$TOOLS_ZIP.sha256）读不懂，没法确认这个包是好的，先不装了。" >&2
          echo "把工具包和它的 .sha256 文件重新下载/拷贝一份，再运行一次本脚本。" >&2
          exit 1 ;;
      esac
      if [ "${#EXPECTED_SHA}" -ne 64 ] || [ -z "$ACTUAL_SHA" ] || [ "$ACTUAL_SHA" != "$EXPECTED_SHA" ]; then
        echo "⚠️ 工具包校验没通过：文件内容和校验码对不上，可能是下载/拷贝时坏了，也可能被换过。" >&2
        echo "为了安全，这次不装了。把 $TOOLS_ZIP 删掉重新下载/拷贝一份，再运行一次本脚本。" >&2
        exit 1
      fi
      echo "工具包校验通过（sha256 对得上），正在装到 ~/sheng-tools ..."
    else
      case "$TOOLS_ZIP" in
        "$HOME/Downloads/"*)
          echo "⚠️ Downloads 里的工具包没有 .sha256 校验文件，拒绝安装未验证代码。" >&2
          echo "把 sheng-tools.zip.sha256 一起放到 Downloads，或用 esp/seed 内嵌的包，再重跑。" >&2
          exit 1 ;;
        *)
          echo "（seed/esp 来源的工具包没有 .sha256，来源可信，照常安装。）" ;;
      esac
      echo "正在装到 ~/sheng-tools ..."
    fi
    TMP_UNZIP=$(mktemp -d "${TMPDIR:-/tmp}/sheng-tools-unzip.XXXXXX")
    if ditto -x -k "$TOOLS_ZIP" "$TMP_UNZIP" 2>/dev/null || unzip -q -o "$TOOLS_ZIP" -d "$TMP_UNZIP"; then
      if [ -d "$TMP_UNZIP/sheng-tools" ]; then TOOLS_SRC_DIR="$TMP_UNZIP/sheng-tools"; else TOOLS_SRC_DIR="$TMP_UNZIP"; fi
      NEW_COMMIT=$(tools_commit_of "$TOOLS_SRC_DIR")
      OLD_COMMIT=$(tools_commit_of "$TOOLS_DEST")
      if [ "$FORCE_INSTALL_TOOLS" != "1" ] && [ -n "$NEW_COMMIT" ] && [ "$NEW_COMMIT" = "$OLD_COMMIT" ] && [ -d "$TOOLS_DEST/控制胶囊.app" ] && [ -d "$TOOLS_DEST/ShengVirtualKeyboard.app" ] && [ -d "$TOOLS_DEST/状态小助手.app" ] && [ -d "$TOOLS_DEST/剪贴板历史.app" ] && [ -d "$TOOLS_DEST/平板助手.app" ] && [ -d "$TOOLS_DEST/音效引擎.app" ]; then
        echo "已装的工具包和这个包是同一版（commit $NEW_COMMIT），跳过安装。想强制重装：FORCE_INSTALL_TOOLS=1 再运行。"
      else
        if install_tools_dir "$TOOLS_SRC_DIR"; then
          echo "工具包已装到 ~/sheng-tools。"
        else
          SETUP_FAILED=1
        fi
      fi
    else
      echo "工具包解压失败，跳过。手动解压 $TOOLS_ZIP 到 ~/sheng-tools 也可以。"
    fi
    case "$TMP_UNZIP" in
      */sheng-tools-unzip.*)
        [ -n "$TMP_UNZIP" ] && [ -d "$TMP_UNZIP" ] && rm -rf -- "$TMP_UNZIP" ;;
    esac
  elif [ -n "$TOOLS_SRC_DIR" ]; then
    echo "找到工具文件夹：$TOOLS_SRC_DIR，正在装到 ~/sheng-tools ..."
    if install_tools_dir "$TOOLS_SRC_DIR"; then
      echo "工具包已装到 ~/sheng-tools。"
    else
      SETUP_FAILED=1
    fi
  else
    echo "没找到已编译的工具包（sheng-tools.zip），跳过工具安装。"
    echo "拿到工具包后放到 ~/Downloads 或 ~/sheng-tools，再运行一次本脚本即可。"
  fi

  if ls "$TOOLS_DEST"/*.app >/dev/null 2>&1; then
    # FAT32/下载过来的文件可能丢可执行权限、带隔离标记，统一修好
    chmod 700 "$TOOLS_DEST"/*.sh "$TOOLS_DEST"/oppo-adapt/*.sh "$TOOLS_DEST"/lan-drop/start.sh "$TOOLS_DEST"/esp-ota/*.sh 2>/dev/null || true  # 脚本只给本人执行，权限最小化
    for app in "$TOOLS_DEST"/*.app; do
      chmod u+x "$app"/Contents/MacOS/* 2>/dev/null || true
    done
    xattr -dr com.apple.quarantine "$TOOLS_DEST" 2>/dev/null || true

    if [ "$ENABLE_LOGIN_ITEMS" = "1" ]; then
      # 开机自动出现：控制胶囊/状态/剪贴板/虚拟键盘。
      # 截图取字不要加（开机就框选），切到安卓不要加（防误触）。
      # 按完整路径去重（同名不同位置不算已有）；顺手清掉路径已失效的旧登录项。
      LOGIN_APPS="控制胶囊 状态小助手 剪贴板历史 平板助手 音效引擎"
      if [ "$ENABLE_VIRTUAL_KEYBOARD" = "1" ]; then
        LOGIN_APPS="$LOGIN_APPS ShengVirtualKeyboard"
      fi
      if ! EXISTING_PATHS=$(osascript -e 'tell application "System Events" to get the path of every login item' 2>/dev/null); then
        # 查询失败（自动化权限未给等）：跳过添加，绝不猜成空列表重复加；
        # 标记失败让 first-boot 5 分钟后重试（attempts 有上限）。
        echo "⚠️ 登录项查询失败（可能没给自动化权限），这次不添加，避免重复添加；下次重试。" >&2
        SETUP_FAILED=1
      else
        # 清理路径已失效的旧登录项（只清指向 sheng-tools 的，别的 app 不碰）
        printf '%s' "$EXISTING_PATHS" | tr ',' '\n' | while IFS= read -r _p; do
          _p=$(printf '%s' "$_p" | sed 's/^ *//;s/ *$//')
          case "$_p" in
            *sheng-tools*.app)
              if [ ! -d "$_p" ]; then
                osascript -e "tell application \"System Events\" to delete (every login item whose path is \"$_p\")" >/dev/null 2>&1 \
                  && echo "已清理失效登录项：$_p" || true
              fi ;;
          esac
        done
        for app_name in $LOGIN_APPS; do
          app_path="$TOOLS_DEST/$app_name.app"
          [ -d "$app_path" ] || continue
          case ", $EXISTING_PATHS," in
            *", $app_path,"*) echo "登录项已有：$app_name" ;;
            *)
              osascript -e "tell application \"System Events\" to make login item at end with properties {path:\"$app_path\", hidden:false}" >/dev/null 2>&1 || true
              # 加后重读校验：osascript 返回成功不等于真加上（权限问题会假成功）
              _after=$(osascript -e 'tell application "System Events" to get the path of every login item' 2>/dev/null || echo "")
              case ", $_after," in
                *", $app_path,"*) echo "已加入登录项（开机自动出现）：$app_name" ;;
                *)
                  echo "⚠️ 登录项没加成功：$app_name（重读校验没找到）。下次开机工具可能不自动出现，将自动重试；也可在系统设置>通用>登录项手动加。" >&2
                  SETUP_FAILED=1 ;;
              esac
              ;;
          esac
        done
      fi
    fi
    echo "提醒：虚拟键盘第一次打字前，去 系统设置→隐私与安全性→辅助功能 打开 ShengVirtualKeyboard。"
  fi
fi

# swap/指纹重试：swap 内置版种子自带（守护开机已开），这里幂等补跑；
# 工具包版只是后备，保证清数据重装第一次开机就生效、不用下载。
if [ "$ENABLE_SWAP" = "1" ] && [ -f "/Library/Application Support/ShengSwap/swap-builtin.sh" ]; then
  SHENG_SWAP_USER="$(id -un)" sh "/Library/Application Support/ShengSwap/swap-builtin.sh" enable || { echo "⚠️ 内置 swap 这次没开起来，不影响进桌面，守护下次开机自动试。" >&2; SETUP_FAILED=1; }
elif [ "$ENABLE_SWAP" = "1" ] && [ -f "$HOME/sheng-tools/oppo-adapt/swap.sh" ]; then
  sh "$HOME/sheng-tools/oppo-adapt/swap.sh" enable || { echo "⚠️ swap 这次没开起来，不影响进桌面，稍后跑 swap.sh enable 重试。" >&2; SETUP_FAILED=1; }
fi
if [ "$ENABLE_FINGERPRINT" = "1" ] && [ -f "$HOME/sheng-tools/oppo-adapt/fingerprint.sh" ]; then
  sh "$HOME/sheng-tools/oppo-adapt/fingerprint.sh" enable-sudo || { echo "sudo 指纹授权没开成，不影响使用（账号已免密码）。" >&2; SETUP_FAILED=1; }
fi
# 壁纸重试：工具包刚装好时 wallpaper.jpg 才在 ~/sheng-tools 出现
if [ "$ENABLE_WALLPAPER" = "1" ] && [ -f "$HOME/sheng-tools/wallpaper.jpg" ] && [ ! -f "$HOME/Pictures/MieJianguo-wallpaper.jpg" ]; then
  mkdir -p "$HOME/Pictures"
  cp "$HOME/sheng-tools/wallpaper.jpg" "$HOME/Pictures/MieJianguo-wallpaper.jpg"
  osascript -e "tell application \"System Events\" to set picture of every desktop to \"$HOME/Pictures/MieJianguo-wallpaper.jpg\"" 2>/dev/null || true
  echo "壁纸已补上（工具包里找到的）。"
fi
# 装完立刻打开，不等下次登录；尊重开关，已运行不重复 open 抢焦点/重展开
OPEN_APPS="控制胶囊 状态小助手 剪贴板历史 平板助手 音效引擎"
[ "$ENABLE_VIRTUAL_KEYBOARD" = "1" ] && OPEN_APPS="$OPEN_APPS ShengVirtualKeyboard"
if [ "$ENABLE_INSTALL_TOOLS" = "1" ]; then
  for app_name in $OPEN_APPS; do
    [ -d "$HOME/sheng-tools/$app_name.app" ] || continue
    if pgrep -f "$HOME/sheng-tools/$app_name.app/Contents/MacOS/" >/dev/null 2>&1; then
      echo "已在运行，不重复打开：$app_name"
    else
      open "$HOME/sheng-tools/$app_name.app" 2>/dev/null || true
    fi
  done
fi
echo "完成。工具已打开；注销重新登录（或重启）后开机自动出现。"

# 安装首次登录自动 agent：以后重刷/清数据后第一次登录自动装工具（装好自我停用）
if [ -f "$HOME/Library/Application Support/ShengFirstBoot/sheng-first-boot.sh" ]; then
  echo "seed 内嵌首次登录 agent 已存在，不覆盖（保留每 5 分钟重试）。"
elif [ -f "$HOME/sheng-tools/sheng-first-boot.sh" ] && [ -f "$HOME/sheng-tools/org.unixnu.sheng.firstboot.plist" ]; then
  mkdir -p "$HOME/Library/LaunchAgents"
  sed "s|__HOME__|$HOME|g" "$HOME/sheng-tools/org.unixnu.sheng.firstboot.plist" \
    > "$HOME/Library/LaunchAgents/org.unixnu.sheng.firstboot.plist"
  chmod 700 "$HOME/sheng-tools/sheng-first-boot.sh" 2>/dev/null || true
  echo "首次登录自动安装已就绪（下次重刷后第一次进桌面自动装工具）。"
fi

# 原生双系统兼容：时区上海+网络对时（切安卓时间不乱），失败不卡桌面
if [ -f "$HOME/sheng-tools/oppo-adapt/native-compat.sh" ]; then
  sh "$HOME/sheng-tools/oppo-adapt/native-compat.sh" time || echo "时间同步这次没成，联网后会自动对时。" >&2
fi
if [ "$SETUP_FAILED" -ne 0 ]; then
  echo "⚠️ 本次设置有项目没成功（见上面 ⚠️），返回非零让自动安装稍后重试。" >&2
  exit 1
fi
exit 0
