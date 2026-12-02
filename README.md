# Magpie AI 网关（KernelSU / Magisk 模块）

把 Magpie 装成系统级模块：开机自启网关与管理面板，自带一键更新、插件自动兜底、日志轮转。

- 模块 ID：`magpie`
- 当前版本：`v1.0`
- 作者：碎屏飞牛

## 包内容

**自带本体 + Android 版 Bun**（约 170 MB），装完即可用，不需要联网拉二进制：

```
bin/magpie            magpie 本体（本次打包时的最新版）
bun/magpie-bun        Android 版 Bun 1.4.2（插件宿主用，glibc 版跑不起来）
META-INF/com/google/android/
  update-binary       标准安装入口：全量解压 zip → 调 install.sh（Magisk/KSU/APatch 通用）
install.sh            自解压（暂存目录与模块目录都写）+ 载荷落盘 + 骨架备份
service.sh            开机自愈：缺 action.sh / scripts / webroot 时从 module-backup 补回
```

已有本体 / Bun 的机器升级时不会覆盖，保留你在线更新到的版本。

## 安装

1. 在 KernelSU / Magisk / APatch 里「从本地安装」，选 `magpie-v1.0.zip`
2. 重启，或在模块卡片点「执行」拉起服务
3. 打开模块 WebUI 首页，点「进入控制台」直达面板（免输密码）

## 在线更新

模块内置 `updateJson` 指向本仓库的 `update.json`，管理器检测到新版本会直接提示升级：

```
https://raw.githubusercontent.com/mariusarva/magpie/main/update.json
```

## WebUI 用法

| 位置 | 作用 |
|---|---|
| 顶部状态卡 | 运行状态、版本、PID、运行时长 |
| 接入 | OpenAI 兼容接口地址、API Key（显示/复制）、局域网地址 |
| 维护 | 当前版本、最新版本、检查 / 更新 |
| 进入控制台 | 一键跳管理面板，进来一次后 400 天免密 |
| 日志 tab | 最近 40 行，5 秒刷新，可复制 / 清除 |

## 文件结构

```
action.sh              管理器里点「执行」时跑自检
service.sh             开机启动网关 + 后台守护
uninstall.sh           卸载清理
scripts/
  magpie-cli.sh        magpie 命令包装
  magpie.service       启动/停止/重启控制
  magpie-update-now.sh 手动更新（WebUI 调用）
  magpie-bin-update.sh 本体自动更新
  magpie-plugin-autoupdate.sh  插件更新兜底
  magpie-log-clear.sh  WebUI 日志「清除」按钮
  magpie-selfcheck.sh  环境自检
  magpie.config        默认配置
webroot/
  index.html           WebUI 首页 + 日志页
```

## 说明

- 本体和 Bun 随**发布包**走（release 里的 `magpie-v1.0.zip` 内含 `bin/`、`bun/`），`install.sh` 在安装阶段落盘；仓库源码里不放这两个大文件（各 ~85 MB，超过仓库舒适区）
- 面板默认监听 `0.0.0.0:3430`，网关 `3425`；对局域网开放时注意同网段访问
- 版本号从 `v1.0` 起，跟上游 magpie 本体版本（`0.1.x`）分开计