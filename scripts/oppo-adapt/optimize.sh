#!/bin/sh
# 系统优化（安全版，小米平板 6S Pro）：借鉴 SD8E/Puar/UniXNU 等项目的省电与后台治理思路，
# 本目录名为历史兼容路径保留，内容是小米适配。
# 只用 macOS 公开 defaults/pmset，不改频率/温度/动画/Dock（负优化已撤销）。
# 用法: optimize.sh [status|apply|revert]
set -u
cmd=${1:-status}
case "$cmd" in status|apply|revert) ;; *) echo "用法: optimize.sh [status|apply|revert]" >&2; exit 2;; esac

if [ "$cmd" = status ]; then
  echo "能量模式(电池/电源): $(pmset -g custom 2>/dev/null | awk '/powermode/{printf "%s ", $2}')"
  echo "hibernatemode: $(pmset -g 2>/dev/null | awk '/hibernatemode/{print $2}')"
  echo "powernap: $(pmset -g 2>/dev/null | awk '/powernap/{print $2}')"
  echo "分析数据提交: $(defaults read com.apple.assistant.support 'Siri Data Sharing Opt-In Status' 2>/dev/null || echo unset)"
  echo "网络盘.DS_Store禁用: $(defaults read com.apple.desktopservices DSDontWriteNetworkStores 2>/dev/null || echo unset)"
  exit 0
fi

if [ "$cmd" = apply ]; then
  # 后台治理：关分析/Siri建议数据提交，减少后台唤醒（不影响功能）
  defaults write com.apple.assistant.support "Siri Data Sharing Opt-In Status" -int 2 2>/dev/null || true
  defaults write com.apple.CrashReporter DialogType -string none 2>/dev/null || true
  # Finder：网络/USB盘不写.DS_Store，减少U盘/局域网卡顿
  defaults write com.apple.desktopservices DSDontWriteNetworkStores -bool true 2>/dev/null || true
  defaults write com.apple.desktopservices DSDontWriteUSBStores -bool true 2>/dev/null || true
  # 磁盘900G：iCloud不优化存储，避免反复下载
  defaults write NSGlobalDomain NSUbiquitousDocumentScopeEnabled -bool false 2>/dev/null || true
  # 电源（需sudo，失败跳过）：默认不强制低电量模式——powermode 1 会限CPU/GPU
  # 并可能降刷新率，与120Hz锁定/Dock流畅/音效实时处理冲突（叠加变卡）。
  # 只有用户明确 SHENG_LOW_POWER=1 时才开电池低电量模式。
  if [ "${SHENG_LOW_POWER:-0}" = "1" ]; then
    sudo pmset -b powermode 1 2>/dev/null && echo "电池: 低电量模式（你手动选的，会限性能/可能降刷新）" || echo "电池能量模式没改成，跳过"
  else
    sudo pmset -b powermode 0 2>/dev/null && echo "电池: 自动模式（保120Hz流畅）" || echo "电池能量模式没改成，跳过"
  fi
  sudo pmset -c powermode 0 2>/dev/null && echo "插电: 自动模式" || echo "插电能量模式没改成，跳过"
  sudo pmset -a hibernatemode 0 standby 0 autopoweroff 0 womp 0 proximitywake 0 2>/dev/null \
    && echo "已关休眠写盘/网络唤醒（深睡本就未通，省写盘耗电）" || echo "休眠项没改成，跳过"
  defaults write org.unixnu.sheng.optimize applied -bool true 2>/dev/null || true
  echo "优化已应用。恢复: optimize.sh revert"
  exit 0
fi

# revert
defaults delete com.apple.assistant.support "Siri Data Sharing Opt-In Status" 2>/dev/null || true
defaults delete com.apple.CrashReporter DialogType 2>/dev/null || true
defaults delete com.apple.desktopservices DSDontWriteNetworkStores 2>/dev/null || true
defaults delete com.apple.desktopservices DSDontWriteUSBStores 2>/dev/null || true
defaults delete NSGlobalDomain NSUbiquitousDocumentScopeEnabled 2>/dev/null || true
sudo pmset -b powermode 0 -c powermode 0 2>/dev/null || true
# revert 不恢复深睡/网络唤醒：本机PSCI深睡未通，standby/autopoweroff/womp开着
# 会与省电段冲突且可能睡死；只恢复到安全值。
sudo pmset -a hibernatemode 0 standby 0 autopoweroff 0 womp 0 proximitywake 0 2>/dev/null || true
defaults write org.unixnu.sheng.optimize applied -bool false 2>/dev/null || true
echo "已恢复系统默认。"
