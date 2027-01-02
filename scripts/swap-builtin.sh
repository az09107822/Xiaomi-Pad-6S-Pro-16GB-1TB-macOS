#!/bin/sh
# SPDX-License-Identifier: BSD-2-Clause-Patent
# 内置 swap（硬盘当内存）：种子自带，不用下载工具包。
# 由 LaunchDaemon org.unixnu.sheng.swap 每次开机以 root 自动 enable，
# 副本也在 ~/Library/Application Support/ShengFirstBoot/ 供桌面/胶囊调用。
# swap（硬盘当内存）开关/状态（小米平板 6S Pro sheng，16GB 内存，
# 约 900GiB 可用，动态上限 32GiB）。
# macOS 的 swap 由系统 dynamic_pager 自动管理：内存不够时在
# /private/var/vm（或 /System/Volumes/VM 卷）建 swapfile，用完自动回收。
# 不要手动 dd/mkfile 造假 swapfile，内核不会用；不要删正在用的 swapfile；
# 也不要为了「验证」去故意吃满内存逼 swap（会卡死/杀应用）。
# 用法：swap-builtin.sh [status|enable|disable|desktop|pressure|optimize]，默认 status。
# 针对本机优化（小米平板 6S Pro 16GB/1TB，mac 卷约 821GiB）：
# 32GiB=内存 2 倍、占 mac 卷约 3.9%，足够浏览器+虚拟机+大应用突发；
# 再大只会让系统长时间 thrashing（反复换页卡死）并磨盘，再小（<=16）
# 突发时应用易被杀。注意：cap 是建议上限/磁盘守卫线，dynamic_pager
# 没有硬上限参数，真正用量由内核按内存压力动态决定，脚本不假装能封顶；
# 用量逼近 cap 时桌面小部件与 pressure 子命令会明确提醒关应用。
# desktop=桌面小部件/胶囊用的机器可读一行状态（开关+用量+诊断码）。
# 安全：只动 macOS 自己的 Data/VM 卷，绝不碰安卓 userdata 分区；
# 磁盘剩余不足 64GiB 时拒绝启用（32GiB 上限 + 32GiB 保留，防爆盘）；
# 上限只是记录的建议值，真正大小由内核按压力动态增减，典型用量 0-2GiB。
#
# 真机诊断背景（2027-01-02）：swap total=0、dynamic_pager not-running、
# vm_volume present、swap_pref enabled、cap=32 —— 即偏好开着、VM 卷在，
# 但 pager 没起来。本版 enable 因此做全套：查 plist Disabled 键与
# launchctl override、查 /private/var/vm 权限、查 VM 卷挂载，
# 再 enable -> bootstrap -> kickstart，每步报结果，最后重试读回，
# 失败按 F1-F10 分级输出 SWAP_DIAG_CODE，AI 可直接判断下一步。
# system_installd 忙（真机曾 144% CPU）时只提示等待，不杀它、不抢跑。
# 本目录名为历史兼容路径保留，内容是小米适配。
set -u
CMD=${1:-status}
CAP_GIB=${SHENG_SWAP_CAP_GIB:-32}
# cap 合法化：非数字或超出 8-64 一律回落本机最优 32，防误设爆盘/过小
case "$CAP_GIB" in ''|*[!0-9]*) CAP_GIB=32 ;; esac
if [ "$CAP_GIB" -lt 8 ] || [ "$CAP_GIB" -gt 64 ]; then CAP_GIB=32; fi
# 磁盘守卫：至少 cap + 32GiB 系统保留（cap=32 时即原 64GiB 线）
MIN_FREE_GIB=$((CAP_GIB + 32))
DOMAIN=org.unixnu.sheng.swap
# 路径/工具可覆盖（仅供自检假环境模拟，真机用默认值）
PLIST=${SHENG_SWAP_PLIST:-/System/Library/LaunchDaemons/com.apple.dynamic_pager.plist}
VM_DIR=${SHENG_SWAP_VM_DIR:-/private/var/vm}
VM_VOLUME=${SHENG_SWAP_VM_VOLUME:-/System/Volumes/VM}
DEFAULTS=${SHENG_DEFAULTS:-defaults}
SYSCTL=${SHENG_SYSCTL:-sysctl}
LAUNCHCTL=${SHENG_LAUNCHCTL:-launchctl}
SUDO=${SHENG_SUDO:-sudo}
PGREP=${SHENG_PGREP:-pgrep}
PLISTBUDDY=${SHENG_PLISTBUDDY:-/usr/libexec/PlistBuddy}
DF=${SHENG_DF:-df}
RETRY_TIMES=${SHENG_SWAP_RETRY_TIMES:-6}
RETRY_SLEEP=${SHENG_SWAP_RETRY_SLEEP:-2}
SERVICE=system/com.apple.dynamic_pager
# root（守护进程）直接跑；普通用户走免密码 sudo。守护进程里没有 sudo 也不卡。
priv() { if [ "$(id -u)" = 0 ]; then "$@"; else "$SUDO" -n "$@"; fi; }
# root 写偏好要写到主人账号（桌面小部件读的是主人偏好），不是 root 的。
user_defaults() {
  if [ "$(id -u)" = 0 ] && [ -n "${SHENG_SWAP_USER:-}" ] && [ "$SHENG_SWAP_USER" != root ]; then
    /usr/bin/sudo -u "$SHENG_SWAP_USER" "$DEFAULTS" "$@"
  else "$DEFAULTS" "$@"; fi
}

swap_usage() { "$SYSCTL" -n vm.swapusage 2>/dev/null || echo "total = 0.00M  used = 0.00M  free = 0.00M"; }
swap_total_mb() { swap_usage | sed -n 's/.*total = \([0-9.]*\)M.*/\1/p' | cut -d. -f1; }
free_gib() {
  _v=$("$DF" -g /System/Volumes/Data 2>/dev/null | awk 'NR==2{print $4}')
  [ -n "$_v" ] || _v=$("$DF" -g / 2>/dev/null | awk 'NR==2{print $4}')
  echo "${_v:-0}"
}
pager_running() { "$PGREP" -x dynamic_pager >/dev/null 2>&1; }
num_or_0() { case "${1:-}" in ''|*[!0-9]*) echo 0 ;; *) echo "$1" ;; esac; }

# plist 里的 Disabled 键：true/false/absent/unknown（多路读，读不到不编）
plist_disabled() {
  [ -f "$PLIST" ] || { echo unknown; return; }
  _v=$("$PLISTBUDDY" -c 'Print :Disabled' "$PLIST" 2>/dev/null)
  case "$_v" in true|false) echo "$_v"; return ;; esac
  _v=$("$DEFAULTS" read "$PLIST" Disabled 2>/dev/null)
  case "$_v" in 1|true) echo true; return ;; 0|false) echo false; return ;; esac
  if command -v plutil >/dev/null 2>&1; then
    _v=$(plutil -extract Disabled raw -o - "$PLIST" 2>/dev/null)
    case "$_v" in true|false) echo "$_v"; return ;; esac
  fi
  # 三路都读不到该键：多半是 plist 里没有 Disabled 键（正常）
  echo absent
}
# launchctl override 里是否被 disable（print-disabled）
override_disabled() {
  _out=$("$LAUNCHCTL" print-disabled system 2>/dev/null | grep dynamic_pager | head -n 1)
  case "$_out" in
    *'=>'*true*|*disabled*) echo true ;;
    *'=>'*false*|*enabled*) echo false ;;
    '') echo unknown ;;
    *) echo unknown ;;
  esac
}
vm_dir_state() {
  if [ -L "$VM_DIR" ]; then echo "symlink->$(readlink "$VM_DIR" 2>/dev/null || echo unknown)"
  elif [ -d "$VM_DIR" ]; then
    _perm=$(ls -ld "$VM_DIR" 2>/dev/null | awk '{print $1, $3":"$4}')
    echo "dir ${_perm:-unknown}"
  else echo missing; fi
}
vm_volume_state() {
  if [ -d "$VM_VOLUME" ]; then
    if mount 2>/dev/null | grep -q "on $VM_VOLUME "; then echo present-mounted
    else echo present-unverified-mount; fi
  else echo missing; fi
}
installd_cpu() {
  _pid=$("$PGREP" -x system_installd 2>/dev/null | head -n 1)
  [ -n "$_pid" ] || { echo absent; return; }
  _cpu=$(ps -o %cpu= -p "$_pid" 2>/dev/null | tr -d ' ' | cut -d. -f1)
  case "$_cpu" in ''|*[!0-9]*) echo unknown ;; *) echo "$_cpu" ;; esac
}
# 内存压力等级：1=正常 2=警告 4=危急（kern.memorystatus_vm_pressure_level）；
# 读不到输出 unknown，不编造。swap 由内核按压力自动触发，脚本只判断/提醒，
# 绝不故意吃满内存逼 swap（会卡死/杀应用）。
pressure_level() {
  _v=$("$SYSCTL" -n kern.memorystatus_vm_pressure_level 2>/dev/null | tr -d ' ')
  case "$_v" in 1|2|4) echo "$_v" ;; *) echo unknown ;; esac
}
swap_used_mb() {
  _u=$(swap_usage | sed -n 's/.*used = \([0-9.]*\)M.*/\1/p' | cut -d. -f1)
  num_or_0 "$_u"
}
# AI/桌面可读建议：ok|watch|close-apps|critical|off
swap_advice() {
  _u=$(swap_used_mb); _p=$(pressure_level)
  if ! pager_running; then echo off; return; fi
  if [ "$_p" = 4 ] || [ "$_u" -ge $((CAP_GIB * 1024 * 3 / 4)) ]; then echo critical
  elif [ "$_p" = 2 ] || [ "$_u" -ge 8192 ]; then echo close-apps
  elif [ "$_u" -ge 2048 ]; then echo watch
  else echo ok; fi
}
pref_enabled() { user_defaults read "$DOMAIN" enabled 2>/dev/null || echo unknown; }
pref_cap() { user_defaults read "$DOMAIN" cap_gib 2>/dev/null || echo unknown; }

# 结论分级（status 与 enable 共用，AI 看 SWAP_DIAG_CODE 一行即可判断）：
#   OK-ACTIVE        pager 在跑且 total>0，swap 已在用
#   OK-IDLE          pager 在跑、total=0，启用成功但暂无压力（正常，不逼它写盘）
#   F1-SUDO          sudo -n 不可用（免密码没生效），无法拉起系统服务
#   F2-PLIST-MISSING 系统没有 dynamic_pager plist，这版系统没带 swap 服务
#   F3-DISABLED      plist Disabled 或 launchctl override 仍禁用，enable 没清掉
#   F4-VM-DIR        /private/var/vm 缺失/权限不对且修不好
#   F5-VM-VOLUME     VM 卷缺失（种子/内核没建 VM 卷，脚本侧修不了）
#   F6-BOOTSTRAP     launchctl bootstrap 失败且服务不在
#   F7-PAGER-EXITS   kickstart 后 pager 仍不跑/立刻退出（看 launchctl print）
#   F9-DISK          磁盘剩余不足，拒绝启用防爆盘
#   F10-INSTALLD-BUSY system_installd 高 CPU，先等它忙完再重试（不是失败）
diagnose() { # 输出结论行；$1=上下文 status/enable
  _t=$(num_or_0 "$(swap_total_mb)")
  if pager_running && [ "$_t" -gt 0 ]; then
    echo "结论：swap 已启用且在用 ✅（total=${_t}MB）"
    echo "SWAP_DIAG_CODE=OK-ACTIVE"
  elif pager_running; then
    echo "结论：dynamic_pager 已运行，swap 已启用；total=0 是暂无内存压力的空闲态，"
    echo "内存不够时内核会自动建 swapfile 增长（上限约 ${CAP_GIB}GiB），不用手动造文件。"
    echo "SWAP_DIAG_CODE=OK-IDLE"
  elif [ ! -f "$PLIST" ]; then
    echo "结论：找不到 dynamic_pager 服务文件（$PLIST），这版系统可能没带 swap 服务。"
    echo "SWAP_DIAG_CODE=F2-PLIST-MISSING"
  elif [ "$(vm_volume_state)" = missing ] && [ ! -d "$VM_DIR" ]; then
    echo "结论：VM 卷和 $VM_DIR 都没有，pager 无处写 swapfile；需种子/内核补 VM 卷，脚本侧修不了。"
    echo "SWAP_DIAG_CODE=F5-VM-VOLUME"
  else
    echo "结论：swap 还没启用（total=${_t}MB，dynamic_pager 没运行）。"
    [ "$1" = status ] && echo "运行 swap.sh enable 开启（会依次 enable/bootstrap/kickstart 并重试读回）。"
    echo "SWAP_DIAG_CODE=NOT-RUNNING"
  fi
  echo "SWAP_TOTAL_MB=$_t"
  echo "SWAP_PAGER=$(pager_running && echo running || echo not-running)"
  echo "SWAP_PREF_ENABLED=$(pref_enabled)"
  echo "SWAP_PREF_CAP_GIB=$(pref_cap)"
  echo "SWAP_VM_VOLUME=$(vm_volume_state)"
  echo "SWAP_PRESSURE_LEVEL=$(pressure_level)"
  echo "SWAP_ADVICE=$(swap_advice)"
}

status() {
  echo "swap 用量：$(swap_usage)"
  if pager_running; then echo "dynamic_pager：运行中"; else echo "dynamic_pager：没运行"; fi
  echo "偏好：enabled=$(pref_enabled)，cap_gib=$(pref_cap)（推荐动态上限 ${CAP_GIB}GiB，按需增长不预占）"
  echo "plist：$PLIST $([ -f "$PLIST" ] && echo 存在 || echo 不存在)，Disabled 键=$(plist_disabled)，launchctl override 禁用=$(override_disabled)"
  echo "VM 卷：$(vm_volume_state)（$VM_VOLUME）"
  echo "$VM_DIR：$(vm_dir_state)"
  ls -lh "$VM_DIR"/swapfile* "$VM_VOLUME"/swapfile* 2>/dev/null \
    || echo "swapfile：暂无（内存够时没有是正常的，不要手动造假文件）"
  echo "磁盘剩余：约 $(free_gib) GiB（守卫线 ${MIN_FREE_GIB}GiB=上限${CAP_GIB}+保留32）"
  echo "内存压力等级：$(pressure_level)（1正常/2警告/4危急/unknown读不到），建议：$(swap_advice)"
  echo "本机画像：16GB 内存/1TB，mac 卷约 821GiB；32GiB 上限为内存 2 倍、占卷约 3.9%，动态增长不预占。"
  _cpu=$(installd_cpu)
  echo "system_installd CPU：${_cpu}%（高占用时等它忙完再 enable，不杀它）"
  diagnose status
}

enable() {
  _free=$(num_or_0 "$(free_gib)")
  if [ "$_free" -lt "$MIN_FREE_GIB" ]; then
    echo "⚠️ 磁盘只剩约 ${_free}GiB（少于 ${MIN_FREE_GIB}GiB），拒绝启用 swap 防爆盘。先清理空间。" >&2
    echo "SWAP_DIAG_CODE=F9-DISK"
    exit 1
  fi
  _cpu=$(installd_cpu)
  case "$_cpu" in ''|*[!0-9]*) ;; *)
    if [ "$_cpu" -ge 100 ]; then
      echo "提示：system_installd 正忙（CPU ${_cpu}%），enable 会继续尝试；若这次没起来，等它降下来再跑一次。"
      echo "SWAP_NOTE=F10-INSTALLD-BUSY"
    fi ;;
  esac
  # 偏好写入 + 读回校验
  user_defaults write "$DOMAIN" enabled -bool true 2>/dev/null || true
  user_defaults write "$DOMAIN" cap_gib -int "$CAP_GIB" 2>/dev/null || true
  [ "$(pref_enabled)" = 1 ] || { echo "⚠️ swap 开关偏好没写上" >&2; echo "SWAP_DIAG_CODE=PREF-WRITE-FAILED"; exit 1; }
  [ "$(pref_cap)" = "$CAP_GIB" ] || { echo "⚠️ swap 上限偏好没写上" >&2; echo "SWAP_DIAG_CODE=PREF-WRITE-FAILED"; exit 1; }
  echo "偏好已写并读回：enabled=1，cap_gib=${CAP_GIB}"

  if [ ! -f "$PLIST" ]; then
    echo "⚠️ 系统里找不到 dynamic_pager 服务（$PLIST），无法开启。" >&2
    echo "SWAP_DIAG_CODE=F2-PLIST-MISSING"
    exit 1
  fi
  echo "plist Disabled 键：$(plist_disabled)；launchctl override 禁用：$(override_disabled)"
  echo "VM 卷：$(vm_volume_state)；$VM_DIR：$(vm_dir_state)"

  # sudo 前置检查：miejianguo 免密码账号应有 NOPASSWD；-n 失败不卡等密码
  if ! priv true 2>/dev/null; then
    echo "⚠️ sudo -n 不可用（免密码没生效），拉不起系统服务 dynamic_pager。" >&2
    echo "SWAP_DIAG_CODE=F1-SUDO"
    exit 1
  fi

  # /private/var/vm：缺了建、权限修到 root:wheel 755；是软链就别动目标
  if [ -L "$VM_DIR" ]; then
    echo "$VM_DIR 是软链（->$(readlink "$VM_DIR" 2>/dev/null)），保持原样不改权限。"
  else
    priv mkdir -p "$VM_DIR" 2>/dev/null || true
    priv chown root:wheel "$VM_DIR" 2>/dev/null || \
      priv chown root "$VM_DIR" 2>/dev/null || true
    priv chmod 755 "$VM_DIR" 2>/dev/null || true
  fi
  if [ ! -d "$VM_DIR" ] && [ "$(vm_volume_state)" = missing ]; then
    echo "⚠️ $VM_DIR 建不出来且 VM 卷缺失，pager 无处写 swapfile。" >&2
    echo "SWAP_DIAG_CODE=F5-VM-VOLUME"
    exit 1
  fi
  if [ ! -d "$VM_DIR" ]; then
    echo "⚠️ $VM_DIR 不存在且建不出来（权限/只读卷问题）。" >&2
    echo "SWAP_DIAG_CODE=F4-VM-DIR"
    exit 1
  fi
  echo "$VM_DIR 修后状态：$(vm_dir_state)"

  # 依次 enable（清 override 禁用）-> bootstrap（装入 system 域）-> kickstart（拉起）
  # 每步报结果，不再静默 || true 吞掉原因。
  if priv "$LAUNCHCTL" enable "$SERVICE" 2>/dev/null; then
    echo "STEP launchctl-enable=ok"
  else
    echo "STEP launchctl-enable=failed（继续 bootstrap/kickstart 尝试）"
  fi
  if "$LAUNCHCTL" print "$SERVICE" >/dev/null 2>&1; then
    echo "STEP launchctl-bootstrap=already-loaded"
  elif priv "$LAUNCHCTL" bootstrap system "$PLIST" 2>/dev/null; then
    echo "STEP launchctl-bootstrap=ok"
  elif priv "$LAUNCHCTL" load -w "$PLIST" 2>/dev/null; then
    echo "STEP launchctl-bootstrap=ok-via-load-w"
  else
    echo "STEP launchctl-bootstrap=failed"
  fi
  if pager_running; then
    echo "STEP launchctl-kickstart=skipped-already-running"
  elif priv "$LAUNCHCTL" kickstart "$SERVICE" 2>/dev/null; then
    echo "STEP launchctl-kickstart=ok"
  elif priv "$LAUNCHCTL" kickstart -k "$SERVICE" 2>/dev/null; then
    echo "STEP launchctl-kickstart=ok-via-k"
  else
    echo "STEP launchctl-kickstart=failed"
  fi

  # 重试读回：pager 起来可能要几秒；total=0 但 pager 在跑算启用成功（空闲态）
  _i=0
  while [ "$_i" -lt "$RETRY_TIMES" ]; do
    pager_running && break
    _i=$((_i + 1))
    [ "$_i" -lt "$RETRY_TIMES" ] && sleep "$RETRY_SLEEP"
  done
  echo "重试读回：尝试 ${_i} 次后 dynamic_pager=$(pager_running && echo running || echo not-running)，用量：$(swap_usage)"

  if pager_running; then
    diagnose enable
    echo "SWAP_BUILTIN=enabled"
    echo "swap 已开启（动态管理，内存不够才写盘；重启后仍生效）。"
    exit 0
  fi

  # 失败分级：给 AI 一个能直接判断的代码 + 证据
  echo "⚠️ dynamic_pager 没起来，按证据分级：" >&2
  echo "  plist Disabled=$(plist_disabled)，override 禁用=$(override_disabled)，VM 卷=$(vm_volume_state)，$VM_DIR=$(vm_dir_state)" >&2
  "$LAUNCHCTL" print "$SERVICE" 2>/dev/null | grep -iE "state|last exit|disabled" | head -n 5 >&2 || true
  if [ "$(override_disabled)" = true ] || [ "$(plist_disabled)" = true ]; then
    echo "SWAP_DIAG_CODE=F3-DISABLED" >&2
    echo "判断：服务仍被禁用（override/plist Disabled），enable 没清掉；系统 plist 在只读卷上不能手改，需查种子里谁写了禁用。" >&2
  elif [ "$(vm_volume_state)" = missing ]; then
    echo "SWAP_DIAG_CODE=F5-VM-VOLUME" >&2
    echo "判断：VM 卷缺失，pager 无处写 swapfile；需种子/内核补 VM 卷。" >&2
  elif ! "$LAUNCHCTL" print "$SERVICE" >/dev/null 2>&1; then
    echo "SWAP_DIAG_CODE=F6-BOOTSTRAP" >&2
    echo "判断：服务没装入 system 域（bootstrap 失败），看上面 STEP 行与 launchctl print 输出。" >&2
  else
    echo "SWAP_DIAG_CODE=F7-PAGER-EXITS" >&2
    echo "判断：服务已装入但进程不跑/立刻退出，多半内核 swap 未开或 VM 卷不可写；重启后再看，仍如此需上游内核/种子修。" >&2
  fi
  exit 1
}

disable() {
  user_defaults write "$DOMAIN" enabled -bool false 2>/dev/null || true
  if priv "$LAUNCHCTL" bootout "$SERVICE" 2>/dev/null; then
    echo "STEP launchctl-bootout=ok"
  elif priv "$LAUNCHCTL" unload -w "$PLIST" 2>/dev/null; then
    echo "STEP launchctl-bootout=ok-via-unload-w"
  else
    echo "STEP launchctl-bootout=failed（可能本来就没装入）"
  fi
  echo "swap 已关闭（重启后彻底生效；不推荐关，内存满时应用会被系统杀掉；不删现有 swapfile）。"
  status
}

# 桌面可见一行：SWAP_DESKTOP state=off|idle|active|heavy used_mb=N total_mb=N cap_gib=32 pager=running|not-running pref=1|0|unknown
# 状态小助手桌面小部件与胶囊状态条都按这一行显示，口径一致不打架。
desktop() {
  _t=$(num_or_0 "$(swap_total_mb)")
  _u=$(swap_usage | sed -n 's/.*used = \([0-9.]*\)M.*/\1/p' | cut -d. -f1)
  _u=$(num_or_0 "$_u")
  if pager_running && [ "$_t" -gt 0 ] && [ "$_u" -ge 2048 ]; then _s=heavy
  elif pager_running && [ "$_t" -gt 0 ]; then _s=active
  elif pager_running; then _s=idle
  else _s=off; fi
  echo "SWAP_DESKTOP state=$_s used_mb=$_u total_mb=$_t cap_gib=$CAP_GIB pager=$(pager_running && echo running || echo not-running) pref=$(pref_enabled) pressure=$(pressure_level) advice=$(swap_advice) free_gib=$(num_or_0 "$(free_gib)")"
  diagnose status | grep -E '^(结论：|SWAP_DIAG_CODE=)' || true
}

# pressure：只读判断内存压力与 swap 触发情况，给 AI/胶囊一行结论
pressure() {
  echo "SWAP_PRESSURE level=$(pressure_level) used_mb=$(swap_used_mb) total_mb=$(num_or_0 "$(swap_total_mb)") cap_gib=$CAP_GIB advice=$(swap_advice) pager=$(pager_running && echo running || echo not-running)"
  case "$(swap_advice)" in
    ok) echo "结论：内存压力正常，swap 空闲或轻用，不用管。" ;;
    watch) echo "结论：swap 已借 2GiB 以上，留意大应用，别再开虚拟机类重活。" ;;
    close-apps) echo "结论：内存压力警告或 swap 借 8GiB 以上，建议关掉不用的大应用。" ;;
    critical) echo "结论：内存危急或 swap 逼近上限，立刻关大应用并保存工作，防应用被系统杀。" ;;
    off) echo "结论：swap 没启用，运行 enable 开启（桌面小部件点「开启 swap」也可以）。" ;;
  esac
}

# optimize：本机最优预置一键落盘（偏好+桌面可见+enable），幂等可重跑；
# 不覆盖用户已明确隐藏小部件的选择（只在没设过时写可见）。
optimize() {
  user_defaults write "$DOMAIN" enabled -bool true 2>/dev/null || true
  user_defaults write "$DOMAIN" cap_gib -int "$CAP_GIB" 2>/dev/null || true
  if ! user_defaults read local.sheng.status-monitor swapWidgetVisible >/dev/null 2>&1; then
    user_defaults write local.sheng.status-monitor swapWidgetVisible -bool true 2>/dev/null || true
    echo "STEP desktop-widget=visible-default"
  else
    echo "STEP desktop-widget=keep-user-choice"
  fi
  echo "STEP prefs=enabled cap_gib=$CAP_GIB"
  enable
}

case "$CMD" in
  status) status ;;
  enable) enable ;;
  disable) disable ;;
  desktop) desktop ;;
  pressure) pressure ;;
  optimize) optimize ;;
  *) echo "用法：swap-builtin.sh [status|enable|disable|desktop|pressure|optimize]" >&2; exit 2 ;;
esac
