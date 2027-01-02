#!/bin/sh
# 一键远程 Open Remote（通用开放版，任何 Mac 可用，默认关）：
# 一键开/关 SSH 远程登录，并报告 USB 串口设备状态。
# 默认保持关闭，必须本人亲手开启（安全默认，不自动裸奔）。
#
# 为什么不用日常账号登录 SSH：日常账号可能免密码或弱密码，
# 拿它开 SSH 等于同 Wi-Fi 任何人可能进这台 Mac。改用专用隐藏账号
# openremote：开启时生成随机强密码，只在开启那一次显示，不写日志、
# 不写 defaults、不落盘；sshd 只允许 openremote，你的日常账号 和 root
# 一律拒绝。关闭时删账号、删家目录、关远程登录、撤 sshd 硬化配置，
# 日常账号全程不动。旧版 shengremote 账号/配置在关闭时一并清理（兼容）。
# 用法: remote.sh [status|enable|disable|toggle|serial|tailscale]
# serial/tailscale 只看状态（只读），不开启任何东西、不替用户登录账号。
# 小米平板 6S Pro 适配。检测修复：以前只看 systemsetup 一路，sshd 没真起来/
# USB 串口换了名字就「无法识别」。现在 status/serial 多路交叉检测——
# SSH：systemsetup + sshd 进程 + 22 端口监听（lsof/nc/netstat）+ launchctl；
# USB：/dev/cu.* 与 /dev/tty.* 全枚举（含 usbmodem/usbserial 等）+ ioreg USB
# 设备；最后给 AI_CONCLUSION_SSH / AI_CONCLUSION_USB 两行结论供 AI 直接判断。
# 本目录名为历史兼容路径保留，内容是小米适配。
set -u
cmd=${1:-status}
case "$cmd" in status|enable|disable|toggle|serial|tailscale) ;; *) echo "用法: remote.sh [status|enable|disable|toggle|serial|tailscale]" >&2; exit 2;; esac

B=org.openremote
RUSER=openremote
# 路径可用环境变量覆盖（仅供自检假环境模拟，真机用默认值）
SYSTEMSETUP=${OPEN_REMOTE_SYSTEMSETUP:-${SHENG_REMOTE_SYSTEMSETUP:-/usr/sbin/systemsetup}}
DSCL=${OPEN_REMOTE_DSCL:-${SHENG_REMOTE_DSCL:-/usr/bin/dscl}}
SSHD=${OPEN_REMOTE_SSHD:-${SHENG_REMOTE_SSHD:-/usr/sbin/sshd}}
SSHD_DROPIN=${OPEN_REMOTE_SSHD_DROPIN:-${SHENG_REMOTE_SSHD_DROPIN:-/etc/ssh/sshd_config.d/99-open-remote.conf}}
LEGACY_DROPIN=/etc/ssh/sshd_config.d/99-sheng-remote.conf
LEGACY_USER=shengremote
HOME_BASE=${OPEN_REMOTE_HOME_BASE:-${SHENG_REMOTE_HOME_BASE:-/Users}}
RHOME="$HOME_BASE/$RUSER"
SUDO=${OPEN_REMOTE_SUDO:-${SHENG_REMOTE_SUDO:-sudo}}
DEFAULTS=${SHENG_DEFAULTS:-defaults}
PGREP=${SHENG_PGREP:-pgrep}
LSOF=${SHENG_LSOF:-lsof}
NC=${SHENG_NC:-nc}
NETSTAT=${SHENG_NETSTAT:-netstat}
IOREG=${SHENG_IOREG:-ioreg}
LAUNCHCTL=${SHENG_LAUNCHCTL:-launchctl}
DEV_DIR=${SHENG_DEV_DIR:-/dev}
RETRY_SLEEP=${SHENG_REMOTE_RETRY_SLEEP:-1}

ssh_on() { "$SYSTEMSETUP" -getremotelogin 2>/dev/null | grep -qi 'on$'; }
user_exists() { "$DSCL" . -read "/Users/$RUSER" >/dev/null 2>&1; }
legacy_exists() { "$DSCL" . -read "/Users/$LEGACY_USER" >/dev/null 2>&1; }
is_enabled() { ssh_on && user_exists; }

lan_ip() {
  for i in en0 en1 en2; do
    ip=$(ipconfig getifaddr "$i" 2>/dev/null) && [ -n "$ip" ] && { echo "$ip"; return; }
  done
  echo ""
}
# --- USB 串口全枚举：cu.* / tty.* 全部列出再分类，不再只认几个固定名字 ---
all_devs() { # $1=cu|tty
  for _f in "$DEV_DIR/$1".*; do
    [ -e "$_f" ] || continue
    printf '%s ' "$_f"
  done
}
is_usb_serial_name() { # $1=basename，如 cu.usbmodem14201
  case "$1" in
    cu.usbmodem*|cu.usbserial*|cu.SLAB*|cu.wch*|cu.usb*|*usbmodem*|*usbserial*) return 0 ;;
    tty.usbmodem*|tty.usbserial*|tty.SLAB*|tty.wch*|tty.usb*) return 0 ;;
    *) return 1 ;;
  esac
}
usb_devs() { # $1=cu|tty，只留 USB 串口类
  for _f in "$DEV_DIR/$1".*; do
    [ -e "$_f" ] || continue
    is_usb_serial_name "$(basename "$_f")" && printf '%s ' "$_f"
  done
}
serial_devs() { usb_devs cu; }

# --- SSH 多路检测 ---
systemsetup_state() {
  _out=$("$SYSTEMSETUP" -getremotelogin 2>/dev/null)
  case "$_out" in
    *[Oo]n) echo on ;;
    *[Oo]ff) echo off ;;
    '') echo unknown ;;
    *) echo unknown ;;
  esac
}
sshd_running() { "$PGREP" -x sshd >/dev/null 2>&1 || "$PGREP" sshd >/dev/null 2>&1; }
port22_state() { # 输出 "<listen|no-listen|unknown> <来源>"
  if command -v "$LSOF" >/dev/null 2>&1; then
    _out=$("$LSOF" -nP -iTCP:22 -sTCP:LISTEN 2>/dev/null)
    [ -z "$_out" ] && _out=$("$SUDO" -n "$LSOF" -nP -iTCP:22 -sTCP:LISTEN 2>/dev/null)
    case "$_out" in *LISTEN*) echo "listen lsof"; return ;; esac
    # lsof 无输出可能是没监听也可能是权限，继续用 nc 交叉验证
  fi
  if command -v "$NC" >/dev/null 2>&1; then
    if "$NC" -z -w 2 127.0.0.1 22 >/dev/null 2>&1; then echo "listen nc"
    else echo "no-listen nc"; fi
    return
  fi
  if command -v "$NETSTAT" >/dev/null 2>&1; then
    if "$NETSTAT" -an -p tcp 2>/dev/null | grep -E '[.:]22[[:space:]]' | grep -qi LISTEN; then
      echo "listen netstat"
    else echo "no-listen netstat"; fi
    return
  fi
  echo "unknown none"
}
ssh_verdict() { # $1=systemsetup $2=sshd进程yes/no $3=port22
  case "$1/$2/$3" in
    on/*/listen) echo on-confirmed ;;
    on/yes/unknown) echo on-probable-process-only ;;
    on/no/no-listen) echo inconsistent-setup-on-no-sshd ;;
    on/yes/no-listen) echo inconsistent-sshd-no-listen ;;
    off/no/no-listen|off/no/unknown) echo off-confirmed ;;
    off/*/listen|off/yes/*) echo inconsistent-listener-setup-off ;;
    unknown/*/listen) echo on-confirmed-listener-setup-unknown ;;
    unknown/no/no-listen) echo off-probable ;;
    *) echo unknown ;;
  esac
}
print_ssh_detection() {
  _setup=$(systemsetup_state)
  if sshd_running; then _proc=yes; else _proc=no; fi
  _p22=$(port22_state); _port=${_p22%% *}; _src=${_p22##* }
  _lc=$("$LAUNCHCTL" print system/com.openssh.sshd 2>/dev/null | grep -iE '^[[:space:]]*state' | head -n 1 | sed 's/^[[:space:]]*//')
  echo "SSH检测: systemsetup远程登录=$_setup，sshd进程=$_proc，22端口=$_port（来源 $_src）${_lc:+，launchctl: $_lc}"
  echo "SSH_SYSTEMSETUP=$_setup"
  echo "SSH_SSHD_PROCESS=$_proc"
  echo "SSH_PORT22=$_port"
  echo "SSH_PORT22_SOURCE=$_src"
  _v=$(ssh_verdict "$_setup" "$_proc" "$_port")
  echo "SSH_DETECT=$_v"
  case "$_v" in
    on-confirmed|on-confirmed-listener-setup-unknown)
      echo "AI_CONCLUSION_SSH=ssh-reachable-port22-listening" ;;
    on-probable-process-only)
      echo "AI_CONCLUSION_SSH=sshd-running-but-port22-unverified-try-connect" ;;
    inconsistent-setup-on-no-sshd)
      echo "AI_CONCLUSION_SSH=remote-login-flag-on-but-sshd-not-running-do-disable-then-enable" ;;
    inconsistent-sshd-no-listen)
      echo "AI_CONCLUSION_SSH=sshd-process-but-no-port22-listener-check-sshd-config-or-port" ;;
    off-confirmed|off-probable)
      echo "AI_CONCLUSION_SSH=ssh-off-enable-first" ;;
    inconsistent-listener-setup-off)
      echo "AI_CONCLUSION_SSH=port22-or-sshd-present-but-remote-login-off-unmanaged-check-who-listens" ;;
    *) echo "AI_CONCLUSION_SSH=ssh-state-unknown-report-full-output" ;;
  esac
}
print_usb_detection() {
  _all_cu=$(all_devs cu); _all_tty=$(all_devs tty)
  _usb_cu=$(usb_devs cu); _usb_tty=$(usb_devs tty)
  echo "USB检测: 全部cu设备: ${_all_cu:-无}"
  echo "USB检测: 全部tty设备: ${_all_tty:-无}"
  echo "USB_CU_ALL=${_all_cu:-none}"
  echo "USB_TTY_ALL=${_all_tty:-none}"
  echo "USB_CU_SERIAL=${_usb_cu:-none}"
  echo "USB_TTY_SERIAL=${_usb_tty:-none}"
  if [ -n "$_usb_cu" ]; then
    # shellcheck disable=SC2086
    ls -l $_usb_cu 2>/dev/null | sed 's/^/  /'
  fi
  # ioreg USB 设备（只报产品/厂商 ID，不打印序列号防外泄）
  _usbdev=$("$IOREG" -p IOUSB -l -w 0 2>/dev/null \
    | grep -iE '"USB Product Name"|"idVendor"|"idProduct"' \
    | grep -viE 'serial' | head -n 12)
  if [ -z "$_usbdev" ]; then
    _usbdev=$("$IOREG" -r -c IOUSBHostDevice -l -w 0 2>/dev/null \
      | grep -iE '"USB Product Name"|"idVendor"|"idProduct"' \
      | grep -viE 'serial' | head -n 12)
  fi
  if [ -n "$_usbdev" ]; then
    echo "USB检测: ioreg 看到 USB 设备:"
    printf '%s\n' "$_usbdev" | sed 's/^[[:space:]]*/  /'
    _ioreg_usb=present
  else
    echo "USB检测: ioreg 没看到 USB 设备（或读不到）"
    _ioreg_usb=absent
  fi
  echo "USB_IOREG_DEVICE=$_ioreg_usb"
  if [ -n "$_usb_cu" ]; then
    echo "USB串口: 已看到设备 $_usb_cu"
    echo "USB_SERIAL_DETECT=found-cu"
    echo "AI_CONCLUSION_USB=serial-device-present-use-cu-path-115200-8N1"
  elif [ -n "$_usb_tty" ]; then
    echo "USB串口: 只有 tty 设备 $_usb_tty，没有对应的 cu 设备（macOS 串口应优先用 cu，tty-only 多半驱动没建全）"
    echo "USB_SERIAL_DETECT=tty-only-no-cu"
    echo "AI_CONCLUSION_USB=tty-only-no-cu-check-usb-serial-driver-or-replug"
  elif [ "$_ioreg_usb" = present ]; then
    echo "USB串口: ioreg 有 USB 设备但没有串口节点（设备不是串口类，或串口驱动/gadget 没起来）"
    echo "USB_SERIAL_DETECT=usb-device-no-serial-node"
    echo "AI_CONCLUSION_USB=usb-present-but-no-serial-node-check-gadget-mode-and-driver"
  else
    echo "USB串口: 没看到串口设备（插上数据线、电脑端开串口后再看；蓝牙/debug-console 等非 USB 节点不算）"
    echo "USB_SERIAL_DETECT=none"
    echo "AI_CONCLUSION_USB=no-serial-device-check-cable-and-pc-com-port"
  fi
}

if [ "$cmd" = serial ]; then
  # USB 串口状态（只读）：只报 mac 侧看到的串口设备，不开启、不假装已通。
  # 串口能不能通以电脑端 COM 口出现且能看到输出为准（见 docs/USB-SERIAL-FOR-AI.md）。
  print_usb_detection
  print_ssh_detection
  echo "电脑端: Windows 设备管理器找新 COM 口，参数先用 115200 8N1，无流控。"
  echo "乱码或无输出就停下回报，不要乱试波特率、不要发二进制。完整指令见 docs/USB-SERIAL-FOR-AI.md"
  exit 0
fi

if [ "$cmd" = tailscale ]; then
  # Tailscale 状态（只读）：各自用自己的账号，本脚本不登录、不收集账号/令牌。
  # 诊断/状态里不打印 Tailscale 地址全串，防截图外泄私人网络信息。
  if [ -d /Applications/Tailscale.app ] || command -v tailscale >/dev/null 2>&1; then
    echo "Tailscale: 已安装（请用你自己的账号登录平板和你的电脑）"
    if ifconfig 2>/dev/null | grep -q 'inet 100\.'; then
      echo "Tailscale: 看起来已连接（有 100 开头的私人地址，地址不在这里打印）"
      echo "连接命令: ssh $RUSER@平板的Tailscale地址（地址在 Tailscale 里看）"
    else
      echo "Tailscale: 还没连上（打开 Tailscale 用你自己的账号登录并批准设备）"
    fi
  else
    echo "Tailscale: 没装。想外网连 SSH 就装 Tailscale，用你自己的账号登录。"
    echo "不装也能用：同一 Wi-Fi 直接 ssh，或用 USB 串口（docs/USB-SERIAL-FOR-AI.md）。"
  fi
  echo "规矩: 各自用自己的账号，不要用别人的，不要把账号/密码/令牌给任何人。"
  exit 0
fi

if [ "$cmd" = status ]; then
  if is_enabled; then echo "一键远程: 已开（SSH 只允许 $RUSER，你的日常账号/root 拒绝）"
  elif ssh_on; then echo "一键远程: 警告——远程登录开着但专用账号不存在，请点关闭再重新开启"
  else echo "一键远程: 已关（默认关，要用时运行 open-remote enable 或点「一键远程SSH」）"; fi
  legacy_exists && echo "提示: 发现旧版远程账号，运行 disable 会一并清理"
  ip=$(lan_ip); host=$(hostname 2>/dev/null || echo mac)
  [ -n "$ip" ] && echo "连接命令: ssh $RUSER@$ip（或 ssh $RUSER@$host.local）"
  echo "开启时间: $("$DEFAULTS" read "$B" enabled-at 2>/dev/null || echo 无)"
  print_ssh_detection
  print_usb_detection
  exit 0
fi

if [ "$cmd" = toggle ]; then
  if is_enabled || ssh_on; then cmd=disable; else cmd=enable; fi
fi

if [ "$cmd" = enable ]; then
  if is_enabled; then
    echo "一键远程已经开着。密码只在开启那一次显示过，忘了就先关闭再重新开启，会生成新密码。"
    exit 0
  fi
  # 随机强密码：20 位，去掉易混字符；只存内存变量，绝不写日志/defaults/文件
  PW=$(LC_ALL=C tr -dc 'ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnpqrstuvwxyz23456789' </dev/urandom | head -c 20)
  [ "${#PW}" = "20" ] || { echo "生成密码失败，未开启" >&2; exit 1; }
  # 建专用隐藏管理员账号（sudo 用同一随机密码；日常账号不动）
  if ! user_exists; then
    uid=599
    while "$DSCL" . -search /Users UniqueID "$uid" 2>/dev/null | grep -q .; do uid=$((uid + 1)); done
    "$SUDO" "$DSCL" . -create "/Users/$RUSER" || { echo "建远程账号失败，未开启" >&2; exit 1; }
    "$SUDO" "$DSCL" . -create "/Users/$RUSER" UserShell /bin/zsh
    "$SUDO" "$DSCL" . -create "/Users/$RUSER" RealName "Open Remote"
    "$SUDO" "$DSCL" . -create "/Users/$RUSER" UniqueID "$uid"
    "$SUDO" "$DSCL" . -create "/Users/$RUSER" PrimaryGroupID 20
    "$SUDO" "$DSCL" . -create "/Users/$RUSER" NFSHomeDirectory "$RHOME"
    "$SUDO" "$DSCL" . -create "/Users/$RUSER" IsHidden 1
    "$SUDO" mkdir -p "$RHOME"
    "$SUDO" chown "$RUSER:staff" "$RHOME" 2>/dev/null || "$SUDO" chown "$RUSER" "$RHOME"
    "$SUDO" chmod 700 "$RHOME"
    "$SUDO" "$DSCL" . -append /Groups/admin GroupMembership "$RUSER"
  fi
  # 设密码走 pty 交互输入，密码不进命令行参数（ps 看不到）、不进日志
  OPEN_REMOTE_PW="$PW" "$SUDO" /usr/bin/python3 - "$DSCL" "$RUSER" <<'PYEOF' || { echo "设远程密码失败，未开启（账号已建，可点关闭清理）" >&2; exit 1; }
import os, pty, sys, time
dscl, user, pw = sys.argv[1], sys.argv[2], os.environ["OPEN_REMOTE_PW"]
pid, fd = pty.fork()
if pid == 0:
    os.execv(dscl, [dscl, ".", "-passwd", "/Users/" + user])
time.sleep(0.5)
os.write(fd, (pw + "\n").encode()); time.sleep(0.5)
os.write(fd, (pw + "\n").encode())
_, status = os.waitpid(pid, 0)
sys.exit(os.waitstatus_to_exitcode(status))
PYEOF
  # sshd 硬化 drop-in：只允许 openremote，空密码/root 一律拒绝
  "$SUDO" mkdir -p "$(dirname "$SSHD_DROPIN")"
  printf '%s\n' \
    '# open one-key remote (remote.sh) - removed on disable' \
    "AllowUsers $RUSER" \
    'PermitEmptyPasswords no' \
    'PermitRootLogin no' \
    'PasswordAuthentication yes' \
    'PubkeyAuthentication yes' \
    'MaxAuthTries 3' \
    'LoginGraceTime 30' \
    'X11Forwarding no' | "$SUDO" tee "$SSHD_DROPIN" >/dev/null
  "$SUDO" chmod 600 "$SSHD_DROPIN"
  if ! "$SUDO" "$SSHD" -t 2>/dev/null; then
    "$SUDO" rm -f "$SSHD_DROPIN"
    echo "sshd 配置校验没过，已撤配置，未开启" >&2; exit 1
  fi
  "$SUDO" "$SYSTEMSETUP" -setremotelogin on >/dev/null 2>&1
  if ! ssh_on; then echo "远程登录没打开成功，请看 remote.sh status" >&2; exit 1; fi
  # 读回验证：systemsetup 说开不算数，22 端口真监听才算能连（重试 3 次）
  _try=0
  while [ "$_try" -lt 3 ]; do
    case "$(port22_state)" in listen*) break ;; esac
    _try=$((_try + 1)); [ "$_try" -lt 3 ] && sleep "$RETRY_SLEEP"
  done
  print_ssh_detection
  "$DEFAULTS" write "$B" enabled -bool true
  "$DEFAULTS" write "$B" enabled-at -string "$(date '+%Y-%m-%d %H:%M:%S')"
  ip=$(lan_ip); host=$(hostname 2>/dev/null || echo mac)
  sd=$(serial_devs)
  echo "✅ 一键远程已开"
  echo "连接命令: ssh $RUSER@${ip:-$host.local}"
  echo "密码（只显示这一次，马上抄好/截图，关掉窗口就没了）: $PW"
  echo "sudo 密码也是它。用完运行 open-remote disable 关闭，账号和密码一起作废。"
  if [ -n "$sd" ]; then echo "USB串口: 已看到 $sd"; else echo "USB串口: 暂没看到设备，插线后 remote.sh status 再看"; fi
  PW=""
  exit 0
fi

# disable：关远程登录、撤配置、删账号和家目录，恢复开启前状态
"$SUDO" "$SYSTEMSETUP" -setremotelogin off >/dev/null 2>&1 || true
"$SUDO" rm -f "$SSHD_DROPIN" "$LEGACY_DROPIN"
if legacy_exists; then
  "$SUDO" "$DSCL" . -delete /Groups/admin GroupMembership "$LEGACY_USER" 2>/dev/null || true
  "$SUDO" "$DSCL" . -delete "/Users/$LEGACY_USER" 2>/dev/null || true
  [ -d "$HOME_BASE/$LEGACY_USER" ] && "$SUDO" rm -rf "$HOME_BASE/$LEGACY_USER"
fi
if user_exists; then
  "$SUDO" "$DSCL" . -delete /Groups/admin GroupMembership "$RUSER" 2>/dev/null || true
  "$SUDO" "$DSCL" . -delete "/Users/$RUSER" 2>/dev/null || true
fi
# 家目录只删确切路径，防变量为空误删
[ "$RHOME" = "$HOME_BASE/openremote" ] && [ -d "$RHOME" ] && "$SUDO" rm -rf "$RHOME"
"$DEFAULTS" write "$B" enabled -bool false
"$DEFAULTS" delete "$B" enabled-at 2>/dev/null || true
"$DEFAULTS" write org.unixnu.sheng.remote enabled -bool false 2>/dev/null || true
"$DEFAULTS" delete org.unixnu.sheng.remote enabled-at 2>/dev/null || true
if ssh_on; then echo "警告：远程登录还没关掉，请到系统设置-通用-共享里手动关" >&2; exit 1; fi
echo "一键远程已关：SSH 关闭、远程账号和密码已作废、日常账号不受影响。"
print_ssh_detection
case "$(port22_state)" in
  listen*) echo "警告：22 端口仍在监听（可能不是本脚本开的），看上面 AI_CONCLUSION_SSH 判断" >&2 ;;
esac
