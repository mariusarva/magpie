# v2.1

- 本体更新改为「下载前实测各镜像速度并排序」，优先用当时最快的通道；候选镜像扩到 6 个（ghfast.top / gh-proxy.com / ghproxy.net / gh-proxy.net / ghproxy.cc / gh.llkk.cc），30 分钟内复用排序结果。
- 修复面板误报「更新锁被占用」：更新脚本锁冲突改用退出码 3，不再靠翻日志尾巴判断。
- 保留 v2.0 的定时启停、手动启停、日志与 WebUI 改动。
