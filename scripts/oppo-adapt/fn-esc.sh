#!/bin/sh
# Fn/Esc 重映射（小米键盘盖）：只对小米键盘盖 VID/PID 生效，装前先核对
# 本目录名为历史兼容路径保留，内容是小米适配。
echo "当前HID键盘："; ioreg -r -c IOHIDDevice -l 2>/dev/null | grep -iE "Product|VendorID|ProductID" | head -20
echo "确认小米键盘盖 VID/PID 后用 hidutil 映射 Fn->Esc；其他机型的键盘盖 VID/PID（如 0x21CE/0xB907）不适用于小米，未核对前不自动改。"
exit 0
