# 完全卸载

1. 用户自己退出 ShadowsocksX-NG。
2. 双击 `uninstall-shadowsocksx-ng.command`，输入 Y 确认（N 取消），再输入管理员密码。
3. 在窗口中查看逐项删除明细；窗口会区分已删除、不存在和删除失败。目录内的文件也会逐条列出。

脚本发现软件运行时会提醒先正常退出，并停止卸载。退出后，脚本删除 `/Applications/ShadowsocksX-NG.app` 和 `~/Applications/ShadowsocksX-NG.app`（如存在），再清理本软件的隐藏配置、节点、自定义规则、偏好设置、缓存、日志、后台服务和系统辅助程序。应用、节点和配置会永久删除；源码和 DMG/ZIP 安装包保留。

成功完成后，下次安装会恢复该版本的默认设置，包括模式选择、接管方式、菜单勾选、节点、端口和自定义规则。脚本会检查旧偏好设置是否仍存在，检查失败会报错。macOS 记录的安全授权、下载隔离标记不属于软件配置，不在清理范围内。

分发时提供 `uninstall-shadowsocksx-ng.command` 即可；脚本不依赖项目源码或当前工作目录。若下载后失去执行权限，可运行 `chmod +x uninstall-shadowsocksx-ng.command` 后再双击。

若发现本软件仍有未恢复的 TUN/DNS 会话，先恢复再删除辅助程序；恢复失败就中止并保留记录。脚本不重置整台电脑的网络、安全策略或其他软件的配置。

只预览，不删除：

```bash
bash scripts/uninstall-shadowsocksx-ng.command --dry-run
```
