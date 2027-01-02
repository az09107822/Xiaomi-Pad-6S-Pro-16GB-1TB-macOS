#!/bin/sh
# SPDX-License-Identifier: BSD-2-Clause-Patent
# 刷新率（小米平板 6S Pro，面板 NT36532E LCD，上限 120Hz，双 DSI）：
# 内核 board.toml 已 vsync=120 vsync-fixed=1 锁定最高档。144Hz 超出本机
# 面板/DSI 带宽与 TCON 时序，有花屏、闪烁风险，不做，只在 60/90/120 内选。
#
# 铁律（切 60/90 时绝不降分辨率）：本机像素 3048x2032、逻辑 1524x1016（2x）。
# 有些驱动/工具切低刷新时会顺手给一个低分辨率模式（如 1920x1280@60），
# 那种模式一律拒绝——宁可保持 120Hz 全分辨率，也不要糊。
# 脚本侧做法：
#   1. 切之前记录当前模式（像素/逻辑/刷新，读不到就如实记 unknown）；
#   2. 只有枚举到「3048x2032（或逻辑 1524x1016 scaling）+ 目标 Hz」的
#      真实模式才真切换；低分辨率模式哪怕 Hz 对也不选；
#   3. 驱动只报一个模式（当前真机大概率如此）时只记录偏好，明说面板仍按
#      内核固定 120Hz 跑，不假装已降到 60/90；
#   4. 真切换后立刻读回校验像素/逻辑没变；变小了就尝试切回全分辨率
#      120Hz 并报错，读不到就报「未验证」，不报成功。
# 用法：refresh.sh [get|60|90|120]，默认 get。只改当前用户偏好，不需 sudo。
# 路径说明：本目录名为历史兼容路径保留，内容是小米适配。
set -u
DOMAIN="org.unixnu.sheng.refresh"
PIXEL="3048x2032"
LOGICAL="1524x1016"
# 工具路径可覆盖（仅供自检假环境模拟，真机用默认值）
DEFAULTS=${SHENG_DEFAULTS:-defaults}
SYSTEM_PROFILER=${SHENG_SYSTEM_PROFILER:-system_profiler}
DISPLAYPLACER=${SHENG_DISPLAYPLACER:-displayplacer}

# --- 当前模式读取（多路，读不到返回 unknown，绝不编） ---
# system_profiler 典型行：
#   Resolution: 3048 x 2032 Retina
#   UI Looks like: 1524 x 1016 @ 120.00Hz
# 也可能是 Resolution: 1524 x 1016 (3048 x 2032 Retina)
profiler_displays() {
  "$SYSTEM_PROFILER" SPDisplaysDataType 2>/dev/null
}
# 从一行里抽第一个 W x H，输出 WxH
extract_wxh() {
  printf '%s\n' "$1" | sed -n 's/.*[^0-9]\([0-9][0-9]*\) x \([0-9][0-9]*\).*/\1x\2/p' | head -n 1
}
current_pixel() {
  _line=$(profiler_displays | grep -i 'resolution' | head -n 1)
  [ -n "$_line" ] || { echo unknown; return; }
  # 括号里有更大的像素数时取括号内（如 1524x1016 (3048x2032 Retina)）
  case "$_line" in
    *3048*2032*) echo "$PIXEL"; return ;;
  esac
  _v=$(extract_wxh "$_line")
  [ -n "$_v" ] && echo "$_v" || echo unknown
}
current_logical() {
  _line=$(profiler_displays | grep -i 'UI Looks like' | head -n 1)
  if [ -n "$_line" ]; then
    _v=$(extract_wxh "$_line")
    [ -n "$_v" ] && { echo "$_v"; return; }
  fi
  # 没有 UI Looks like 时：像素是全分辨率则逻辑按 2x 推导需标注来源，
  # 这里不推导，返回 unknown 防假装实测。
  echo unknown
}
current_hz() {
  _hz=$(profiler_displays | sed -n 's/.*@ \([0-9][0-9]*\)\(\.[0-9]*\)\?Hz.*/\1/p' | head -n 1)
  if [ -z "$_hz" ]; then
    _hz=$(profiler_displays | sed -n 's/.*[Rr]efresh[^0-9]*\([0-9][0-9]*\)[^0-9]*Hz.*/\1/p' | head -n 1)
  fi
  [ -n "$_hz" ] && echo "$_hz" || echo unknown
}
# 分辨率判定：yes=像素与逻辑都对（或只读到一项且对），no=读到且变小/不对，
# unknown=一项都没读到
res_verdict() { # $1=pixel $2=logical
  _seen=0
  if [ "$1" != unknown ]; then
    _seen=1
    [ "$1" = "$PIXEL" ] || { echo no; return; }
  fi
  if [ "$2" != unknown ]; then
    _seen=1
    [ "$2" = "$LOGICAL" ] || { echo no; return; }
  fi
  [ "$_seen" = 1 ] && echo yes || echo unknown
}
record_mode() { # $1=前缀 before/after
  "$DEFAULTS" write "$DOMAIN" "$1-pixel" -string "$(current_pixel)" 2>/dev/null || true
  "$DEFAULTS" write "$DOMAIN" "$1-logical" -string "$(current_logical)" 2>/dev/null || true
  "$DEFAULTS" write "$DOMAIN" "$1-hz" -string "$(current_hz)" 2>/dev/null || true
  "$DEFAULTS" write "$DOMAIN" "$1-at" -string "$(date '+%Y-%m-%d %H:%M:%S' 2>/dev/null || echo unknown)" 2>/dev/null || true
}
read_key() { "$DEFAULTS" read "$DOMAIN" "$1" 2>/dev/null || echo unknown; }

# --- displayplacer 模式枚举：只认全分辨率 + 目标 Hz ---
# displayplacer list 模式行形如：
#   mode 12: res:3048x2032 hz:120 color_depth:8 scaling:on
# 返回：found / lowres-only（有该 Hz 但只有低分辨率）/ none / no-tool
find_fullres_mode() { # $1=目标Hz
  command -v "$DISPLAYPLACER" >/dev/null 2>&1 || { echo no-tool; return; }
  _list=$("$DISPLAYPLACER" list 2>/dev/null) || { echo none; return; }
  [ -n "$_list" ] || { echo none; return; }
  # 全分辨率像素模式或逻辑 scaling 模式，且 hz 精确等于目标
  if printf '%s\n' "$_list" | grep -E "res:($PIXEL|$LOGICAL)[^0-9]" | grep -Eq "hz:$1([^0-9]|\$)"; then
    echo found; return
  fi
  if printf '%s\n' "$_list" | grep -Eq "hz:$1([^0-9]|\$)"; then
    echo lowres-only; return
  fi
  echo none
}
displayplacer_id() {
  "$DISPLAYPLACER" list 2>/dev/null | awk '/Persistent screen id/{print $NF; exit}'
}
# 驱动模式数：displayplacer 能枚举时数 mode 行；不能枚举时 unknown
driver_modes() {
  command -v "$DISPLAYPLACER" >/dev/null 2>&1 || { echo unknown; return; }
  _n=$("$DISPLAYPLACER" list 2>/dev/null | grep -c '^[[:space:]]*mode [0-9]' || true)
  case "$_n" in ''|*[!0-9]*) echo unknown ;;
    0) echo unknown ;;
    1) echo single ;;
    *) echo multi ;;
  esac
}

cmd=${1:-get}
case "$cmd" in
  get)
    PREF=$(read_key rate); [ "$PREF" = unknown ] && PREF=120
    P=$(current_pixel); L=$(current_logical); H=$(current_hz)
    echo "刷新率偏好：${PREF}Hz（小米 NT36532E 面板上限 120Hz，内核 vsync=120 锁定）"
    echo "当前模式（实测读回）：像素 ${P}，逻辑 ${L}，刷新 ${H}Hz"
    echo "应保持：像素 ${PIXEL}，逻辑 ${LOGICAL}（切 60/90 也不许降分辨率）"
    echo "上次切换记录：结果 $(read_key switch-result)，切前 $(read_key before-pixel)/$(read_key before-logical)@$(read_key before-hz)Hz，切后 $(read_key after-pixel)/$(read_key after-logical)@$(read_key after-hz)Hz"
    profiler_displays | grep -iE "resolution|refresh|UI Looks like" || echo "读不到显示模式信息（system_profiler 无输出）"
    echo "REFRESH_PREF_HZ=$PREF"
    echo "REFRESH_ACTUAL_HZ=$H"
    echo "REFRESH_PIXEL=$P"
    echo "REFRESH_LOGICAL=$L"
    echo "REFRESH_RES_OK=$(res_verdict "$P" "$L")"
    echo "REFRESH_DRIVER_MODES=$(driver_modes)"
    ;;
  60|90|120)
    RATE=$cmd
    record_mode before
    BP=$(read_key before-pixel); BL=$(read_key before-logical); BH=$(read_key before-hz)
    echo "切前模式（已记录）：像素 ${BP}，逻辑 ${BL}，刷新 ${BH}Hz"
    if [ "$(res_verdict "$BP" "$BL")" = no ]; then
      echo "⚠️ 切前分辨率已经不是 ${PIXEL}/${LOGICAL}，先到系统设置-显示器恢复默认缩放，再切刷新率。本次不切换。" >&2
      "$DEFAULTS" write "$DOMAIN" switch-result -string rejected-already-lowres 2>/dev/null || true
      echo "REFRESH_SWITCH_RESULT=rejected-already-lowres"
      exit 1
    fi
    # 先写偏好并读回校验（偏好是省电意图，驱动多模式落地后按此切换）
    "$DEFAULTS" write "$DOMAIN" rate -int "$RATE" 2>/dev/null || true
    GOT=$(read_key rate)
    if [ "$GOT" != "$RATE" ]; then
      echo "写入失败：刷新率偏好没存上（读回 ${GOT}）" >&2
      echo "REFRESH_SWITCH_RESULT=pref-write-failed"
      exit 1
    fi
    MODE=$(find_fullres_mode "$RATE")
    case "$MODE" in
      found)
        ID=$(displayplacer_id)
        if [ -z "$ID" ]; then
          echo "枚举到全分辨率 ${RATE}Hz 模式但读不到屏幕 id，不冒险切换，只记偏好。"
          "$DEFAULTS" write "$DOMAIN" switch-result -string preference-only-no-screen-id 2>/dev/null || true
          echo "REFRESH_SWITCH_RESULT=preference-only-no-screen-id"
          exit 0
        fi
        # 只用全分辨率模式串切换，绝不拼低分辨率 res
        if ! "$DISPLAYPLACER" "id:$ID res:$PIXEL hz:$RATE scaling:on" >/dev/null 2>&1; then
          echo "⚠️ 全分辨率 ${RATE}Hz 切换命令失败，保持原模式，只记偏好。" >&2
          "$DEFAULTS" write "$DOMAIN" switch-result -string switch-command-failed 2>/dev/null || true
          echo "REFRESH_SWITCH_RESULT=switch-command-failed"
          exit 1
        fi
        record_mode after
        AP=$(read_key after-pixel); AL=$(read_key after-logical); AH=$(read_key after-hz)
        echo "切后模式（读回校验）：像素 ${AP}，逻辑 ${AL}，刷新 ${AH}Hz"
        case "$(res_verdict "$AP" "$AL")" in
          yes)
            "$DEFAULTS" write "$DOMAIN" switch-result -string applied-fullres 2>/dev/null || true
            echo "已切到 ${RATE}Hz 且分辨率保持 ${PIXEL}/${LOGICAL} ✅"
            echo "REFRESH_SWITCH_RESULT=applied-fullres"
            ;;
          no)
            echo "⚠️ 切换后分辨率变小（${AP}/${AL}），拒绝低分辨率，尝试切回 ${PIXEL}@120Hz…" >&2
            "$DISPLAYPLACER" "id:$ID res:$PIXEL hz:120 scaling:on" >/dev/null 2>&1 || true
            record_mode after
            "$DEFAULTS" write "$DOMAIN" switch-result -string rolled-back-lowres 2>/dev/null || true
            echo "已尝试回滚到全分辨率 120Hz（读回像素 $(read_key after-pixel)，逻辑 $(read_key after-logical)）。" >&2
            echo "REFRESH_SWITCH_RESULT=rolled-back-lowres"
            exit 1
            ;;
          *)
            "$DEFAULTS" write "$DOMAIN" switch-result -string applied-unverified 2>/dev/null || true
            echo "切换命令已发，但读不回当前模式，无法验证分辨率——不报成功，请看画面是否变糊并跑 refresh.sh get。"
            echo "REFRESH_SWITCH_RESULT=applied-unverified"
            ;;
        esac
        ;;
      lowres-only)
        # 关键防线：该 Hz 只有低分辨率模式时拒绝，保全分辨率
        "$DEFAULTS" write "$DOMAIN" switch-result -string rejected-lowres-only 2>/dev/null || true
        echo "拒绝切换：驱动只提供低分辨率的 ${RATE}Hz 模式，切了画面会糊。"
        echo "已保持 ${PIXEL}/${LOGICAL} 不变，${RATE}Hz 只记为偏好；等驱动提供全分辨率 ${RATE}Hz 模式后再真切。"
        echo "REFRESH_SWITCH_RESULT=rejected-lowres-only"
        echo "REFRESH_PIXEL=$BP"
        echo "REFRESH_LOGICAL=$BL"
        ;;
      none|no-tool)
        "$DEFAULTS" write "$DOMAIN" switch-result -string preference-only-single-mode 2>/dev/null || true
        echo "已设刷新率偏好 ${RATE}Hz（已读回校验）。"
        if [ "$RATE" = 120 ]; then
          echo "120Hz 是本机面板最高档，已锁定（内核 vsync-fixed=1），分辨率 ${PIXEL}/${LOGICAL}。"
        else
          echo "如实说明：当前驱动只报一个显示模式（或无模式枚举工具），面板仍按内核固定 120Hz 跑，"
          echo "${RATE}Hz 先记为省电偏好，没有真的降档，也不降分辨率；驱动多模式落地后自动按此档全分辨率切换。"
        fi
        echo "REFRESH_SWITCH_RESULT=preference-only-single-mode"
        echo "REFRESH_ACTUAL_HZ=$BH"
        ;;
    esac
    echo "在平板助手里点「刷新率」可循环切换 120/90/60。"
    ;;
  144)
    echo "不能设 144Hz：小米 NT36532E LCD 面板上限 120Hz，硬超有花屏/闪烁风险。最高 120Hz 已锁定，分辨率 ${PIXEL}/${LOGICAL}。"
    echo "REFRESH_SWITCH_RESULT=rejected-over-panel-max"
    exit 1
    ;;
  *)
    echo "用法：refresh.sh [get|60|90|120]" >&2; exit 2
    ;;
esac
