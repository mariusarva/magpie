# Magpie AI 网关（KernelSU / Magisk 模块）

## v2.0

作者：碎屏飞牛。完整模块 ZIP 含 Magpie 本体与 Android Bun，安装器全量解压并把载荷放入 `/data/adb/magpie`；已存在的本体/Bun 会保留。

### 功能

- 首页显示运行状态、接入地址、API Key、更新入口和控制台一键进入。
- 独立「定时」页：设置每日启动/停止时间，各自开关，默认关闭；同时可手动启停。
- 独立「日志」页，支持复制和清除。
- 定时启用时由模块轻量调度器自行唤醒服务；定时关闭时不留调度进程。
- 手动停止会退出 Magpie、Bun 插件宿主、守护及日志同步；清除停止标记可恢复。
- 模块启动时自愈缺失的 `action.sh`、`scripts/` 和 `webroot/` 文件。

### 定时说明

按设备本地时间运行。深度休眠时可能延迟到设备唤醒后补执行；关机期间无法执行。启动和停止时间不能相同。

### 安装

在 KernelSU / Magisk 选择完整 `magpie-v2.0.zip` 安装。包内含 `META-INF` 标准安装入口、Magpie 本体与 Bun。安装器对 `modules_update` 和 `modules` 均解压，再做关键文件自检。

### 在线更新

`update.json` 提供 v2.0 / versionCode 200 和完整 release ZIP 地址。
