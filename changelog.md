# v2.6.8

- 通用版（不含任何设备/路径专属改写，保留 `scripts/magpie-schedule.sh`）。
- Bun 自愈候选选型统一按版本号取最大（与 `scripts/magpie.service` 启动选型口径一致）：
  - `service.sh` 看门狗自愈：候选选择由「第一个可执行即用」改为遍历 `runtimes/bun/*/magpie-bun`、`bun/magpie-bun`、`bun/magpie-bun.pristine`、`.cache/magpie/bun/*/magpie-bun`，逐个 `--version` 校验版本号（非法输出跳过），取版本号最大者重建实例 `MAGPIE_BUN` 并写 `watchdog.log`。
  - `scripts/magpie.service` 启动前自愈：不再固定从 `$magpie_path/bun/magpie-bun` 重建，改为遍历全部候选取版本号最大者，重建到 `data/.cache/magpie/bun/<版本>/magpie-bun` 并重新 `export MAGPIE_BUN`；候选全不存在时不动作。
- 其余同 v2.6.7（Bun 缓存三处自愈、默认省电配置、tr 超时修复、argv[0] 主进程识别、数据目录兼容）。
- 包内 Bun 保持 1.5.0。

# v2.6.7

- 通用版（不含任何设备/路径专属改写，保留 `scripts/magpie-schedule.sh`）。
- Bun 缓存自愈三处：
  - `scripts/magpie.service` 缓存落位：由软链改为实体文件（删旧 → `cp -f` 到 `.magpie-bun.tmp` → `chmod 755` → `mv -f` 原子替换），避免缓存软链在模块目录变动后悬空。
  - `scripts/magpie.service` 启动前自愈：`export MAGPIE_BUN` 后若目标不存在或为空，从 `$magpie_path/bun/magpie-bun` 取版本并重建 `$magpie_path/data/.cache/magpie/bun/<版本>/magpie-bun`（`.tmp` 原子替换）后重新 export。
  - `service.sh` 看门狗自愈：每 20s 读 `$MP/run/magpie.pid` → `timeout 2 /system/bin/toybox tr '\0' '\n' < /proc/<pid>/environ` 取 `MAGPIE_BUN`，缺失/为空则按候选（`bun/magpie-bun`、`bun/magpie-bun.pristine`、`runtimes/bun/*/magpie-bun`、`.cache/magpie/bun/*/magpie-bun`）重建并写 `watchdog.log`。
- 承接 v2.6.6 默认省电三改：`MAGPIE_GOMAXPROCS=2`；`install.sh seed_defaults()` 默认 `redactModelOff=true`、`pluginCheckins.trae-cn=false`。
- 包内 Bun 保持 1.5.0。

# v2.6.6

- 模块默认省电：`scripts/magpie.config` 的 `MAGPIE_GOMAXPROCS` 由 `4` 改为 `2`（`GOMAXPROCS` / `OMP_NUM_THREADS` / `ORT_NUM_THREADS` 全部跟随该值）。
- `install.sh` 新增 `seed_defaults()`（§5.2.1 调用）：装/升级后自动把 `data/.config/magpie/settings.json` 的 `redactModelOff` 置 `true`、`pluginCheckins.trae-cn` 置 `false`；已有其它字段保留，不动其他 key，已有该 key 的不覆盖。
- 背景：int8 ONNX 脱敏模型每请求 2s 超时 + 4 线程打满 4 核 + trae-cn token 失效插件轮询；实测三处改动后真实请求窗口 2.6% 单核、onnx 映射 0。
- 包内 Bun 保持 1.5.0。
- 仅影响新装/升级时的默认配置注入与线程数默认值，不改变已安装用户既有配置以外的东西。

# v2.6.5

- 网关本体升级：`bin/magpie` 从 `0.1.6446`（sha256 `81a49b648e9b8fd39e40f9733874e0c7f3fd362c98e0cb935b8ee718be53c079`，96,927,906 B）换为 `v0.1.8129` / `0.1.8129`（`magpie-cli-linux-arm64`，sha256 `2a8de8c3ba144c3e355a6ac7bf29feb19fb71433d83cf60203b2ab88fece430f`，123,732,130 B）。
- tr 超时修复（CPU 空转）：读 `/proc/<pid>/cmdline`、`/proc/<pid>/environ` 的 `tr '\0' ...` 统一改用 `timeout 2 /system/bin/toybox tr ...`，避免 PID 消失后 toybox tr 空转烧 CPU。
  - `scripts/magpie.service`：新增 `_cmdline()`（`\n`+`head -n 1`）与 `_cmdline_all()`（空格）两个 helper，三处调用点改为 `$(_cmdline "$_p")`、`$(_cmdline "$pid")`、`_cl=$(_cmdline_all "$1")`。
  - 同根因脚本一并包裹（10 个）：`service.sh`、`fix-magpie-bun.sh`、`scripts/magpie-bin-update.sh`、`scripts/magpie-npm-heal.sh`、`scripts/magpie-plugin-autoupdate.sh`、`scripts/magpie.service`、`scripts/magpie-update-now.sh`、`scripts/status.sh`、`scripts/magpie-toggle.sh`、`scripts/magpie-schedule.sh`。
- 包内 Bun 保持 1.5.0。

# v2.6.4

- 主进程识别修正：`scripts/magpie.service`、`scripts/status.sh`、`scripts/magpie-toggle.sh` 把 `*-magpie*` 通配改为按 argv[0] 匹配 `*/magpie|magpie`（取 `/proc/<pid>/cmdline` 第一段）。修「模块装在 `/data/adb/modules/magpie` 等不含 `-magpie` 的路径时 `running()` 恒失败、`status.json` 恒已停止、stop 杀不掉进程、start 起不来」；旧路径 `/data/adb/fta-magpie` 因带 `-magpie` 偶然被匹配到，缺陷长期没暴露。
- 数据目录统一：`magpie.config` 为空时优先 `/data/adb/magpie`（若其 `data` 存在），否则模块目录，兼容旧布局（`service.sh`、`scripts/magpie.service`、`scripts/status.sh` 及其余 6 个脚本）。
- `.user_stopped` 统一按数据目录判断（`service.sh`、`install.sh`、`scripts/magpie-toggle.sh`）。
- `install.sh` 安装收尾清停止标记，未运行时主动 start（在跑才 restart）。

包内 Bun 保持 1.5.0，未回退（`bun/magpie-bun` 解压后 sha256 `412c5e4f3c3bdeb27ff94079e8c24178949da2795cf083eca345e7550a1dedc5`，与 v2.6.3 逐字节相同）。

# v2.6.3

- 包内 Bun 从 1.4.5 升级到 **1.5.0**（`bun-linux-aarch64-android` 官方构建，zip 内 `bun/magpie-bun` 76160369 B，sha256 `9610f78e357d65578f6ce79f0737c8b7ac9e4f0388df43f9986da330b58552df`；解压后二进制 sha256 `412c5e4f3c3bdeb27ff94079e8c24178949da2795cf083eca345e7550a1dedc5`，真机 `--version` 实测 `1.5.0`）。
- 选型逻辑不变：`MAGPIE_BUN` → `runtimes` 按版本号取最大 → 包内 `bun/` → `.cache`；`install.sh` 自动落位 `runtimes/bun/1.5.0` 并在网关运行时重启。

# v2.6.2

- 修「升级到 v2.6.1 后 Bun 仍是 1.4.2」。根因：`scripts/magpie.service` 选 Bun 用的是「按顺序取第一个能跑出版本号的」，而顺序里 `data/.config/magpie/runtimes/bun/*` 排在包内 `bun/` **前面**；旧机器 `runtimes/1.4.2` 残留时，glob 字典序 `1.4.2` < `1.4.5`，服务永远拿 1.4.2，包里带的 1.4.5 根本没机会被选到。
- 选型改为遍历全部候选、按版本号取最大（自带 `_ver_gt` 逐段比较，不依赖 `sort -V`）；`MAGPIE_BUN` 显式指定时仍优先。沙盒实测两种现场都选 1.4.5：runtimes 同时有 1.4.2/1.4.5；runtimes 只有 1.4.2、包内 1.4.5。
- `install.sh` 解压后把包内 Bun 落位到 `data/.config/magpie/runtimes/bun/<版本>/magpie-bun`，并在网关正在运行时重启一次（不然旧进程继续拿着旧的 `MAGPIE_BUN`，看起来还是 1.4.2）。

# v2.6.1

- 包内 Bun 从 1.4.2 换成 **1.4.5 的 Android(bionic) 构建**（`bun-linux-aarch64-android`，`--version` 实测 `1.4.5`，sha256 `1a0f8ebf…95864e`），全新安装即带 1.4.5，不再需要手动放 `runtimes/`。
- `install.sh` 不再保留旧 `bun/magpie-bun`：否则升级安装会被旧的 1.4.2 顶回去，等于没换。`scripts/magpie.config` 与已在线更新过的 `bin/magpie` 仍照旧保留。
- 服务选型顺序不变：`MAGPIE_BUN` → `data/.config/magpie/runtimes/bun/*` → 包内 `bun/magpie-bun` → `.cache`；已自行下载过更高版本的机器继续优先用自己那份。

# v2.6

- 模块路径自适应：不再写死 `/data/adb/fta-magpie`、`/data/adb/modules/magpie`。所有脚本（service.sh / action.sh / uninstall.sh / scripts/*）用 `dirname $0` 推导模块目录，装到任意文件夹都能跑。
- 数据目录默认跟随模块目录：`scripts/magpie.config` 的 `magpie_path` 留空即等于模块所在目录（旧的显式路径仍被尊重，只要那个目录存在）。
- WebUI 按钮（启停 / 清日志 / 更新 / 定时保存）不再拼写死的脚本绝对路径：service.sh 与 install.sh 会把实际模块目录写进 `webroot/module_dir.txt`，页面读取它；拿不到时再按 `module.prop` 的 `id=magpie` 现场搜常见落点。
- `install.sh` 重写：自动判断是「在真实模块目录里运行」（Fta 在线安装 / 手动解压，就地解压）还是「KSU 临时抽取目录」（解压到 modules_update/magpie 与 modules/magpie）；解压前备份已有 `magpie.config`、`bin/magpie`、`bun/magpie-bun`，解压后还原，不丢配置、不把已在线更新过的本体降级。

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
