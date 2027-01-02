#!/bin/sh
# 旋转（小米平板 6S Pro）：四向旋屏；小米无 IMU 驱动接口时用系统显示旋转（需 displayplacer 或系统设置）
# 本目录名为历史兼容路径保留，内容是小米适配。
if command -v displayplacer >/dev/null 2>&1; then displayplacer "id:$(displayplacer list | awk '/Persistent screen id/{print $NF; exit}') degree:90" 2>&1; echo "已请求旋转90度"; else echo "系统没装displayplacer，自动旋屏需内核IMU接口(ADSP SSC)落地；现在可在系统设置-显示器里手动旋转。"; fi
