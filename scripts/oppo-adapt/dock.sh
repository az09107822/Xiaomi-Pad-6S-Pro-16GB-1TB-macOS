#!/bin/sh
# Dock 优化（安全版）：顶一下各项目方案——
#  UniXNU 官方 #357/#366：放大卡顿根因是显示驱动光标快路径缺失，
#  官方 workaround 是关放大；小屏 tilesize=48 触控好点。
# 本目录名为历史兼容路径保留，内容是小米适配。
# 只用公开 defaults，可开关可恢复，apply 前备份原值，revert 精确还原。
# 不改动画时长/频率/温度参数（负优化不加）。
# 用法: dock.sh [status|apply|revert|toggle]
set -u
cmd=${1:-status}
case "$cmd" in status|apply|revert|toggle) ;; *) echo "用法: dock.sh [status|apply|revert|toggle]" >&2; exit 2;; esac
D=com.apple.dock
B=org.unixnu.sheng.dock
KEYS="magnification tilesize largesize launchanim show-recents mineffect"

read_key() { defaults read "$D" "$1" 2>/dev/null || echo unset; }

if [ "$cmd" = status ]; then
  echo "Dock优化: $(defaults read "$B" applied 2>/dev/null || echo unset)"
  for k in $KEYS; do echo "$k: $(read_key "$k")"; done
  exit 0
fi

if [ "$cmd" = toggle ]; then
  if case "$(defaults read "$B" applied 2>/dev/null || echo 0)" in 1|true) true;; *) false;; esac; then cmd=revert; else cmd=apply; fi
fi

if [ "$cmd" = apply ]; then
  # 备份原值（只备份一次，重复 apply 不覆盖原始备份）
  if case "$(defaults read "$B" backed-up 2>/dev/null || echo 0)" in 1|true) false;; *) true;; esac; then
    for k in $KEYS; do defaults write "$B" "orig-$k" -string "$(read_key "$k")"; done
    defaults write "$B" backed-up -bool true
  fi
  defaults write "$D" magnification -bool false   # 官方#357 workaround：关放大减卡顿
  defaults write "$D" tilesize -int 48            # 小米小屏尺寸，触控好点不挤
  defaults write "$D" largesize -int 48           # 放大关时无副作用，防误开跳变
  defaults write "$D" launchanim -bool false      # 关打开应用弹跳动画，减重绘
  defaults write "$D" show-recents -bool false    # 关最近使用区，减图标重绘
  defaults write "$D" mineffect -string scale     # 缩小动画比 genie 便宜
  defaults write "$B" applied -bool true
  killall Dock 2>/dev/null || true
  # 读回校验
  ok=1
  case "$(read_key magnification)" in 0|false) ;; *) ok=0;; esac
  [ "$(read_key tilesize)" = "48" ] || ok=0
  case "$(read_key launchanim)" in 0|false) ;; *) ok=0;; esac
  if [ "$ok" = "1" ]; then echo "Dock优化已开：关放大、图标48、关弹跳。恢复: dock.sh revert"; else echo "Dock优化没完全生效，请看 dock.sh status" >&2; exit 1; fi
  exit 0
fi

# revert：精确还原备份原值，unset 的删键
for k in $KEYS; do
  orig=$(defaults read "$B" "orig-$k" 2>/dev/null || echo unset)
  if [ "$orig" = "unset" ]; then defaults delete "$D" "$k" 2>/dev/null || true
  else
    case "$k" in
      mineffect) defaults write "$D" "$k" -string "$orig" ;;
      tilesize|largesize) defaults write "$D" "$k" -int "$orig" ;;
      *) defaults write "$D" "$k" -bool "$orig" ;;
    esac
  fi
done
defaults write "$B" applied -bool false
killall Dock 2>/dev/null || true
echo "Dock已恢复优化前设置。"
