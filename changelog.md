# v2.1

- 修复面板「当前版本」不刷新：service.sh 的单实例检查用通配匹配 cmdline，终端里 cat/grep 该脚本等进程会被误判成"已有实例"，导致日志同步循环不启动、webroot/version.txt 停在旧值。改为只认 `sh <脚本路径>` 形态。
- 本体更新增加镜像测速排序：下载前实测各通道速度并倒序，优先用最快的；候选扩到 6 个（ghfast.top / gh-proxy.com / ghproxy.net / gh-proxy.net / ghproxy.cc / gh.llkk.cc），30 分钟内复用结果，全部失败才直连。
- 更新锁冲突改用退出码 3，面板不再把残留日志误判为「锁被占用」。
- 保留 v2.0 的定时启停、手动启停、日志页与沉浸 WebUI。
