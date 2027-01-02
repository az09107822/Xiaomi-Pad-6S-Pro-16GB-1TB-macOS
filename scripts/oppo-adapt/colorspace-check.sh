#!/bin/sh
# SPDX-License-Identifier: BSD-2-Clause-Patent
# 色彩检查（小米平板 6S Pro，面板 NT36532E）：只读检查，不改任何 ICC/色彩
# 配置。小米这块 LCD 出厂规格为 Display P3 广色域（sRGB 内容由系统做色彩
# 管理映射），所以默认预期是 P3；但「规格预期」不等于「系统实测」——
# 本脚本多路读取系统实际报告的色彩空间/profile，读到什么报什么，
# 全部读不到时明说未实测、只给小米默认 P3 的规格说明，绝不假装实测到 P3，
# 也不强行把 profile 指成 P3（指错会偏色）。
# 读取顺序（任一路读到明确结论即采用并标注来源）：
#   1. system_profiler SPDisplaysDataType（Color Profile / Gamut 行）
#   2. system_profiler SPDisplaysDataType 的 Resolution 行（顺带核分辨率）
#   3. defaults 读 ColorSync 偏好（用户级 + 系统级 + currentHost）
#   4. ioreg 显示设备节点（IODisplayConnect / AppleCLCD 等的色彩字段）
#   5. /Library/ColorSync/Profiles 里是否有 Display P3 / sRGB profile 文件
#      （只证明系统带了该 profile，不证明当前显示器在用它，标注为弱证据）
# 用法：colorspace-check.sh（无参数，只读）。本目录名为历史兼容路径保留。
set -u
SYSTEM_PROFILER=${SHENG_SYSTEM_PROFILER:-system_profiler}
DEFAULTS=${SHENG_DEFAULTS:-defaults}
IOREG=${SHENG_IOREG:-ioreg}
PROFILE_DIR=${SHENG_COLORSYNC_PROFILE_DIR:-/Library/ColorSync/Profiles}

MEASURED=unknown
SOURCE=none
EVIDENCE=""

note_found() { # $1=结论 $2=来源 $3=证据行
  if [ "$MEASURED" = unknown ]; then
    MEASURED=$1; SOURCE=$2; EVIDENCE=$3
  fi
}
classify() { # $1=文本 -> P3 / sRGB / unknown（P3 优先于同行出现的 sRGB 提及）
  case "$1" in
    *"Display P3"*|*"P3"*) echo P3 ;;
    *sRGB*|*SRGB*) echo sRGB ;;
    *) echo unknown ;;
  esac
}

echo "色彩检查：小米平板 6S Pro / NT36532E（只读，不改配置）"

# --- 1+2. system_profiler ---
SP=$("$SYSTEM_PROFILER" SPDisplaysDataType 2>/dev/null)
if [ -n "$SP" ]; then
  echo "[来源1 system_profiler] 有输出"
  printf '%s\n' "$SP" | grep -iE "color|gamut|profile|resolution|UI Looks like" | head -n 10 \
    | sed 's/^[[:space:]]*/  /'
  # 只拿色彩相关行做结论，分辨率行不参与色彩判定
  COLOR_LINES=$(printf '%s\n' "$SP" | grep -iE "color|gamut|profile" | head -n 5)
  if [ -n "$COLOR_LINES" ]; then
    C=$(classify "$COLOR_LINES")
    [ "$C" != unknown ] && note_found "$C" system_profiler "$(printf '%s' "$COLOR_LINES" | head -n 1 | sed 's/^[[:space:]]*//')"
  fi
else
  echo "[来源1 system_profiler] 读不到（无输出）"
fi
echo "COLORSPACE_SRC_SYSTEM_PROFILER=$([ -n "$SP" ] && echo present || echo absent)"

# --- 3. defaults ColorSync 偏好（多路 fallback） ---
CS_FOUND=absent
for _args in "read com.apple.ColorSync" "-currentHost read com.apple.ColorSync" "read /Library/Preferences/com.apple.ColorSync"; do
  # shellcheck disable=SC2086
  _out=$("$DEFAULTS" $_args 2>/dev/null | head -n 20)
  if [ -n "$_out" ]; then
    CS_FOUND=present
    echo "[来源3 defaults ColorSync: $_args] 有输出"
    printf '%s\n' "$_out" | grep -iE "p3|srgb|profile|display" | head -n 5 | sed 's/^[[:space:]]*/  /'
    C=$(classify "$_out")
    [ "$C" != unknown ] && note_found "$C" defaults-colorsync "$(printf '%s' "$_out" | grep -iE 'p3|srgb' | head -n 1 | sed 's/^[[:space:]]*//')"
    break
  fi
done
[ "$CS_FOUND" = absent ] && echo "[来源3 defaults ColorSync] 三路都读不到"
echo "COLORSPACE_SRC_DEFAULTS=$CS_FOUND"

# --- 4. ioreg 显示节点 ---
IO_FOUND=absent
for _class in IODisplayConnect AppleCLCD IOMobileFramebuffer; do
  _out=$("$IOREG" -r -c "$_class" -l -w 0 2>/dev/null \
    | grep -iE "colorspace|color-space|gamut|profile|primaries" | head -n 5)
  if [ -n "$_out" ]; then
    IO_FOUND=present
    echo "[来源4 ioreg $_class] 有色彩字段"
    printf '%s\n' "$_out" | sed 's/^[[:space:]]*/  /'
    C=$(classify "$_out")
    [ "$C" != unknown ] && note_found "$C" "ioreg-$_class" "$(printf '%s' "$_out" | head -n 1 | sed 's/^[[:space:]]*//')"
    break
  fi
done
[ "$IO_FOUND" = absent ] && echo "[来源4 ioreg] 显示节点无色彩字段（或读不到）"
echo "COLORSPACE_SRC_IOREG=$IO_FOUND"

# --- 5. ColorSync profile 文件（弱证据，不单独定结论） ---
P3_FILE=absent; SRGB_FILE=absent
[ -e "$PROFILE_DIR/Display P3.icc" ] && P3_FILE=present
[ -e "$PROFILE_DIR/sRGB Profile.icc" ] && SRGB_FILE=present
echo "[来源5 profile 文件] Display P3.icc=$P3_FILE，sRGB Profile.icc=$SRGB_FILE（只证明系统带了，不证明在用）"
echo "COLORSPACE_PROFILE_P3_FILE=$P3_FILE"
echo "COLORSPACE_PROFILE_SRGB_FILE=$SRGB_FILE"

# --- 结论 ---
echo "COLORSPACE_MEASURED=$MEASURED"
echo "COLORSPACE_SOURCE=$SOURCE"
case "$MEASURED" in
  P3)
    echo "结论：系统实测报告 Display P3（来源 $SOURCE：$EVIDENCE），与小米 NT36532E 出厂 P3 规格一致，保持现状不用改。"
    echo "COLORSPACE_VERDICT=measured-p3-matches-xiaomi-spec"
    ;;
  sRGB)
    echo "结论：系统实测报告 sRGB（来源 $SOURCE：$EVIDENCE）。小米 NT36532E 面板本身是 P3 广色域，"
    echo "系统报 sRGB 多半是驱动/EDID 只报了 sRGB；保持 sRGB 显示不会偏色，只是没用满广色域。"
    echo "不要手动强指 P3 profile（指错参数会偏色），等驱动正确上报 P3 后系统会自动切换。"
    echo "COLORSPACE_VERDICT=measured-srgb-keep-do-not-force-p3"
    ;;
  *)
    echo "结论：多路都读不到系统实际色彩空间——这是未实测，不是测到了 P3。"
    echo "小米默认说明：NT36532E 出厂规格为 Display P3 广色域，sRGB 内容由系统色彩管理映射，"
    echo "按 P3 面板理解即可；但在系统/驱动明确上报前，不强改 ICC、不假装已确认 P3 生效。"
    echo "若画面明显偏色/发灰，回报本脚本全部输出给 AI 判断，不要自己乱换 profile。"
    echo "COLORSPACE_VERDICT=unmeasured-xiaomi-default-p3-spec-only"
    ;;
esac
echo "COLORSPACE_DEFAULT=Xiaomi-NT36532E-DisplayP3-spec"
exit 0
