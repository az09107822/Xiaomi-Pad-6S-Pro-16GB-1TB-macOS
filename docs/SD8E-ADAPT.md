# SD8E 适配小米平板 6S Pro（能适配全适配，不能的说明）

给 AI 调试参考，不是刷机说明。刷机只按 docs/一键安装.md。
借鉴项目：mccding/Snapdragon8Elite-Hackintosh（SD8E，MIT，v1.0.1-rc 2026-12-31，最后推送 2027-01-01）。只借鉴思路，代码自写；GPL 部分不引入。
本机：小米平板 6S Pro（sheng / SM8550 骁龙 8 Gen 2 / Adreno 740 / 16GB / 1TB），3048x2032 逻辑 1524x1016，NT36532E LCD 上限 120Hz P3，6 扬声器，FPC1020 侧边指纹，账号 miejianguo 免密码，PD 实测 18112mV，swap 动态上限 32GiB 桌面可见。

一句话：SD8E 是给骁龙 8 Elite（SM8750 / Adreno 830）平板跑 macOS 的项目。思路能抄，驱动和硬件参数不能抄。

## 已适配（直接落到本机）

| SD8E 功能/思路 | 本机适配 | 落点 |
|---|---|---|
| 双系统自愈 | 只读体检刷新/swap/工具/磁盘/远程，问题计数，AI 结论行 | scripts/oppo-adapt/sd8e-adapt.sh status、self-heal.sh |
| 一键恢复 | 只给恢复计划不执行破坏动作：先体检、repair-safe 修偏好、esp 用 EFI.prev 暂存读回 sha256 回滚、刷机只按一键安装 | sd8e-adapt.sh recovery-plan |
| 安全修复 | repair-safe 只补缺失/纠正无效偏好：刷新无效改 120、远程缺失默认关、swap 小部件缺失默认可见、音效缺失默认 movie；用户已选的不覆盖 | sd8e-adapt.sh repair-safe |
| 视频解码思路 | 查 VideoToolbox/ffmpeg 存在性，给 AI 结论；硬解以本机 NativeMetal（Adreno 740）为准，真机播放验证 | sd8e-adapt.sh video |
| 高刷 | 本机上限 120Hz，60/90/120 原生 3048x2032 不降分辨率，拒绝 144 | sd8e-adapt.sh refresh、refresh.sh |
| 指纹 | FPC1020 原生 Touch ID，TA 校验已修，录入必须本人手指 | sd8e-adapt.sh fingerprint、fingerprint.sh |
| 相机思路 | 只读查 system_profiler 相机报告，驱动以 sheng 上游为准 | sd8e-adapt.sh camera |
| 睡眠/待机 | 查 powernap/tcpkeepalive/displaysleep，关后台唤醒省待机 | sd8e-adapt.sh sleep |
| 双系统共存 | 安卓 128GiB 与 macOS 约 821GiB 互不碰，指纹两边各录，esp 约 2GiB 共享 | native-compat.sh、doctor |
| 诊断给 AI 判断 | report 一次输出状态+视频+相机+指纹+恢复计划，含 AI_CONCLUSION 行，不含用户名/序列号 | sd8e-adapt.sh report、胶囊诊断 |

## 部分适配（如实说明）

- Full-ROM 视频解码：SD8E 靠 Adreno 830 驱动和 Pad 8 Pro ROM；本机 Adreno 740 靠 NativeMetal，H.264/HEVC 硬解效果以真机播放为准，不假装已实测。
- 相机：SD8E 相机调校是 SM8750 的；本机相机以 sheng 驱动为准，脚本只报告不调参。
- 睡眠：SD8E 深睡参数是 SM8750 的；本机深睡靠 sheng 驱动，脚本只查 pmset 不写未验证参数。
- 一键恢复：SD8E 的分区恢复不能照搬；本机恢复走 esp 暂存读回 + EFI.prev + boot_a 安全线，脚本只出计划。

## 不能适配（原因）

- Adreno 830 驱动 / SM8750 调频 / NPU：本机 Adreno 740 / SM8550，硬套会花屏或不开机。
- Face ID（GPL-3.0）：许可证不引入；本机用 FPC1020 指纹，无 Secure Enclave，Apple Pay 不可用。
- Xiaomi Pad 8 Pro 分区 / ROM（OS3.0.303 / OS4.0.5）：本机分区已定（安卓 128GiB、macOS 约 821GiB、esp 约 2GiB），照搬会丢数据。
- 144Hz：SD8E 本身也不支持；本机 LCD 上限 120Hz，拒绝超频。
- SD8E 充电/热管理参数：本机 PD 已实测 18112mV 谈上，不乱改未验证参数。

## 安全红线

不刷 userdata；esp 只用 /dev/block/by-name/esp 核对约 2GiB 不格式化；不写死 sda30 当 esp；不跳 sha256；只刷 boot_a 且先 RAM 测试看菜单选 Fastboot 退出；新 seed 首次开机 30 秒内选 Initialize；一键远程默认关、随机密码只显示一次；各自用自己 Tailscale/GitHub 连接器；不给电脑 AI PAT/密码。

## 真机待验证（不提前保证）

视频硬解实际播放、相机成像、深睡耗电、swap 开启翻转、色彩实测、驱动多模式刷新、SSH/USB 结论行。代码写进仓库、编译好、装进平板、平板上亲眼能用是四种状态，不混报。

署名：mccding/Snapdragon8Elite-Hackintosh（MIT，GPL Face ID 不引入）；UniXNU/alghiffaryfa19 BSD-2-Clause-Patent。
