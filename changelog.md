# v2.5

- 修「面板运行时间不动」。`status.json` 里的 `uptime` 是生成时的快照，而 `service.sh` 的 5 秒循环只同步日志与版本号、从不重跑 `status.sh`，面板每 5 秒重读同一份文件 → 时长永远停在网关启动那一刻（实测一直显示「12 秒」，实际已跑 1 小时）。
- `service.sh` 循环改为每 3 轮（15 秒）刷新一次 `status.sh`，兼顾显示与闪存；`status.sh` 本身的算法（`/proc/<pid>/stat` + `/proc/uptime`）是对的，未改。
- 注意：刷新只能由这条唯一循环驱动，多个进程各跑 `status.sh` 会抢同名 `status.json.tmp`，导致面板间歇 404。

# v2.4

- 修「插件装不上」。报错长这样：`bun add …: this system can't start the Bun magpie downloaded (bun-linux-aarch64, …/runtimes/bun/1.4.2/magpie-bun), though it is there: the build doesn't match this system's C library (glibc or musl)` / `fork/exec …/magpie-bun: no such file or directory`。
- 根因：magpie 追新版时会下官方 **glibc** 构建，Android 只有 bionic，`execve` 找不到 `/lib/ld-linux-aarch64.so.1` 就回 ENOENT；启动脚本又只按「文件存在」挑，挑中坏的那份就 export 了 `MAGPIE_BUN`，插件全部装不上。
- `scripts/magpie.service` 的 Bun 选型改为**试跑验证**：按 `MAGPIE_BUN` → `data/.config/magpie/runtimes/bun/*` → 模块自带 `bun/magpie-bun` → `.cache/magpie/bun/*` 顺序，每份都跑 `--version`，只有真出版本号的才用；选定后落位到 `.cache/magpie/bun/<ver>/magpie-bun`，缓存里那份坏的当场顶掉。
- `scripts/magpie-selfcheck.sh` 同一套逻辑，自检不再把「存在但跑不起来」的 Bun 判成可用。
- 新增 `fix-magpie-bun.sh`：已装旧模块的用户不用重装，`su -c sh fix-magpie-bun.sh` 就能挑出可用 Bun、落位、挪走 glibc 坏缓存、重启并打印 `MAGPIE_BUN` 验证结果。

# v2.3

- 修复版本号显示不一致：`version.txt` 原来只由 service.sh 的 5 秒循环写，循环没起来就长期停在旧值（出现顶部 v0.1.6165、实际 0.1.6209）。现在 `status.json` 与 `version.txt` 在 status.sh 同一处、同一时刻写入，两者必然一致。
- 更新提示文案改为按钮实际名称「更新」（原写「立即更新」，界面上没有这个按钮）。

## v2.2

- 模块卡片 [执行] 按钮改为启停切换：运行中→停止，已停止→启动；WebUI 仍用 [打开] 进入。
- 卡片状态描述同步：运行中显示「点 ▶ 停止」，已停止显示「点 ▶ 启动」。
- 停止/启动统一走 magpie-toggle.sh，停止会一并退出网关、插件宿主、日志循环与守护。
- 修掉停止过程中的 stderr 噪音（进程枚举时目标已退出）。

# v2.2

- 模块卡片里的 [执行] 按钮改为启停切换：正在运行就停止，已停止就启动；WebUI 仍用 [打开] 按钮进入。
- 停止/启动统一走 magpie-toggle.sh，停止会一并退出网关、插件宿主、日志循环与守护。
- 修掉停止过程中的 stderr 噪音（进程枚举时目标已退出）。

### v2.1

- 修复面板「当前版本」不刷新：service.sh 的单实例检查用通配匹配 cmdline，终端里 cat/grep 该脚本等进程会被误判成"已有实例"，导致日志同步循环不启动、webroot/version.txt 停在旧值。改为只认 `sh <脚本路径>` 形态。
- 本体更新增加镜像测速排序：下载前实测各通道速度并倒序，优先用最快的；候选扩到 6 个（ghfast.top / gh-proxy.com / ghproxy.net / gh-proxy.net / ghproxy.cc / gh.llkk.cc），30 分钟内复用结果，全部失败才直连。
- 更新锁冲突改用退出码 3，面板不再把残留日志误判为「锁被占用」。
- 保留 v2.0 的定时启停、手动启停、日志页与沉浸 WebUI。
