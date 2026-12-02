# v1.0

首个带在线更新的版本，模块 WebUI 全面重做。

## WebUI

- 首页改 Material You 大卡片布局：顶部 `Magpie` 标题、状态卡（圆形状态图标 / 版本胶囊 / PID 与运行时长）、分组「接入」「维护」
- 接入分组保留原有内容：OpenAI 兼容接口地址、API Key（显示 / 隐藏 / 复制）、局域网地址、底部提示
- 维护分组保留手动更新：当前版本 / 最新版本 / 检查 / 更新
- 「进入控制台」做成整块 tonal 按钮，贴底显示；点击直接跳转带一次性 `?k=` 的地址，magpie 收到后下发 400 天 cookie，之后同一 WebView 免密
- 日志拆成独立 tab（底部 M3 导航），标题行带「复制 / 清除」；清除会截断 `run/magpie.log` 与 `webroot/lastlog.txt`，前端 8 秒不拉取防止回填
- 页面高度铺满：`100vh → 100dvh → var(--vh)` 三层兜底 + JS 量 `window.innerHeight`
- 沉浸：引入 `/internal/insets.css`，用 `var(--safe-area-inset-*)` 而非 `env()` 取系统栏高度；`html`、`body` 同时吃背景色；配色跟随 Material 3 深/浅色 token
- 底部导航改为流式布局（不再 `fixed`），小屏也不会压住按钮

## 其他

- `module.prop` 作者改为「碎屏飞牛」
- 接入 GitHub 在线更新（`updateJson`）
## 安装器补齐（同日修订）

- 补回 `META-INF/com/google/android/update-binary` + `updater-script`：标准安装入口会把 zip 全量解压到模块目录
- `install.sh` 从 `$ZIPFILE` 自解压，并同时写入 `modules_update/<id>` 与 `modules/<id>`（KSU 会用前者覆盖后者）
- `service.sh` 增加开机自愈：`action.sh` / `scripts/` / `webroot/index.html` 缺失时从 `/data/adb/magpie/module-backup` 补回
- 修 `service.sh` 的 `MODDIR=${0%/*}` 在裸文件名调用下解析成 `service.sh` 的问题
- 安装逻辑改动原因：早前用模块目录反向打包，丢了安装器，导致装完只剩 `module.prop` / `uninstall.sh`，运行按钮与 WebUI 按钮消失
