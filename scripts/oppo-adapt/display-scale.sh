#!/bin/sh
# 显示缩放（小米平板 6S Pro）：3048x2032 物理，2.0=1524x1016pt 默认；列出可用模式
# 本目录名为历史兼容路径保留，内容是小米适配。
echo "当前逻辑分辨率应为1524x1016(2x)。可用模式："
system_profiler SPDisplaysDataType 2>/dev/null | grep -iE "resolution|UI Looks like" || echo "读不到显示信息"
echo "改缩放：系统设置-显示器选更大文字/更多空间。其他机型的 1680x2520 等参数不适用于本机（本机 3048x2032 / 1524x1016）。"
