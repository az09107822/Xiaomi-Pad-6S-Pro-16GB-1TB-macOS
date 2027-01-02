# swap 内置（不用下载）

以前 swap 脚本只在工具包里，工具包没下载/没装好就开不了。
现在 swap 一开始就内置在系统种子里：

- 种子自带 `swap-builtin.sh`（系统级 `/Library/Application Support/ShengSwap/` + 用户副本）。
- 开机守护 `org.unixnu.sheng.swap` 每次开机自动开启，不等登录、不用下载。
- 偏好预置：swap 开、上限 32GiB、桌面小部件可见，第一次进桌面就能看到。
- 首次开机脚本也会补跑一次（幂等），失败不挡进桌面，下次开机守护再试。
- 工具包里的 swap.sh 保留作后备，口径一致（同一偏好域/诊断码）。
- 安全不变：磁盘剩 <64GiB 拒绝、防爆盘、不造假 swapfile、不碰安卓 userdata。
- 真机未验证：守护在真机第一次开机是否拉起 dynamic_pager，看 `/var/log/sheng-swap.log` 与桌面小部件状态。
