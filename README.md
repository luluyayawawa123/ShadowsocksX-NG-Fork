# ShadowsocksX-NG Fork

这是 [ShadowsocksX-NG 原项目](https://github.com/shadowsocks/ShadowsocksX-NG)的个人维护版本。软件在菜单栏运行，通过 Shadowsocks 代理，并支持 PAC 自动模式、全局模式和手动模式。

[下载最新稳定版 DMG](https://github.com/luluyayawawa123/ShadowsocksX-NG-Fork/releases/latest) · [查看构建状态](https://github.com/luluyayawawa123/ShadowsocksX-NG-Fork/actions)

## 下载与安装

从本仓库的 [Releases 页面](https://github.com/luluyayawawa123/ShadowsocksX-NG-Fork/releases)下载 DMG，打开后将 `ShadowsocksX-NG.app` 拖入“应用程序”。覆盖安装前先退出正在运行的旧版。覆盖应用不会删除已有的服务器配置或自定义 PAC 规则。

正式 Release 提供带版本号的 DMG 和校验文件，例如 `ShadowsocksX-NG.2026.12.3.dmg`。正式构建的 Actions 下载包名为 `ShadowsocksX-NG.2026.12.3.zip`，其中包含同名 DMG 和校验文件。

`2026.12.3` 将代理节点连接限制为 IPv4，修复 TUN 在 IPv4 出口下仍转发 IPv6 目标的问题。直连流量继续支持 IPv6。详见[本版发布说明](docs/releases/2026.12.3.md)。

## 本维护版本的改动

- 当前内置 GFWList 在发布时与[官方规则](https://github.com/gfwlist/gfwlist)同步。首次启动会直接使用内置规则；覆盖安装后，软件会用较新的内置规则替换本地旧规则。
- 如果本地规则比内置规则更新，启动时会保留本地规则，避免降级。自定义规则和个人配置不会因此被覆盖。
- 在菜单栏点击“从 GFW List 更新PAC”后，弹窗会说明更新成功、无需更新、下载源较旧或更新失败。成功时显示规则自身标注的 `Last Modified` 日期，而不是文件保存时间。
- 规则或自定义规则改变后会重新生成 PAC；PAC 自动模式下会刷新正在使用的代理配置。
- 修复手动更新 PAC 时重复重启代理服务可能造成的闪退。
- PAC 默认通过本地 HTTP 代理转发，继续按 GFWList 和自定义规则自动分流；关闭现有 HTTP 服务开关后可使用 SOCKS5。全局模式默认开启 HTTP/HTTPS 系统代理，保留手动设置。
- 本机回环地址 `127.0.0.1`、`localhost`、`::1` 绕过代理。
- 代理节点须有 IPv4 地址。本地 HTTP 和 SOCKS5 代理拒绝 IPv6 目标，内置 PAC 对已判定走代理的请求不再回退直连。系统代理转发域名时由 SS 服务器决定访问网站所用的地址类型，如需出口也仅用 IPv4，请在服务器端限制。

## 新增接管与分流

菜单的“接管方式”可以选择系统代理或 TUN：

| 接管方式 | 支持的策略 |
| --- | --- |
| 系统代理 | PAC自动模式、大陆白名单模式、全局模式；保留原有手动和外部 PAC |
| TUN | 大陆白名单模式、全局模式 |

大陆白名单命中域名直连，其余默认代理；TUN 还使用大陆 IPv4/IPv6 网段对仅有 IP 的连接辅助分流。系统代理模式通过域名匹配生成 PAC，不为了判定归属先向本地 DNS 解析所有境外网站。

TUN 使用内置的 sing-box 1.14.9 转发到现有本地 SOCKS5，继续使用原节点和插件。TUN 接管普通 DNS 查询，直连域名使用阿里 DNS `223.5.5.5`，代理域名通过 SS 访问 Cloudflare DoH 获取 IPv4 地址。节点自身域名单独直连解析，避免连接循环。TUN 需要 macOS 11 或更新版本，以及节点链路支持相应的 TCP/UDP 转发。

首次安装新版辅助程序需要管理员授权。TUN 会话的特权配置、内核和 DNS 恢复记录由 root 管理；监督程序在主应用或内核退出时停止会话并恢复 DNS，开机恢复任务处理上次异常退出遗留的恢复记录。恢复时保留用户之后另行修改的 DNS。

“更新分流规则”一次检查 GFWList、大陆域名和大陆 IP 规则，逐项显示来源版本、来源日期、是否替换和是否应用。下载失败保留旧规则，下载源较旧时跳过，运行配置应用失败时恢复更新前文件并尝试重新应用。规则随安装包内置，启动时不会用较旧的内置副本覆盖较新的在线版本。

大陆数据来自 [Loyalsoldier/clash-rules](https://github.com/Loyalsoldier/clash-rules) 的固定来源提交，记录保存在 `rules/manifest.json`，下载时验证 Git blob 散列，保存后使用 SHA-256 检查完整性。规则与 sing-box 的许可文本随安装包提供。

原 `user-rule.txt` 不会被覆盖。TUN 支持其中的域名代理/直连规则；带 URL 路径、完整 URL 或无法转换的语法会明确提示并拒绝启用 TUN，不会静默忽略。原系统代理模式继续支持原有 PAC 规则语法。

## 升级与完全卸载

从 `2026.9.3` 升级时，先正常退出旧版，再将新版 APP 拖入“应用程序”并选择替换，然后启动新版。节点、自定义规则和个人设置会保留；升级辅助程序时按提示输入管理员密码。

仅当需要清空配置、测试全新安装时，才使用 [完全卸载脚本](scripts/uninstall-shadowsocksx-ng.command)，详见 [卸载说明](scripts/UNINSTALL.md)。脚本会永久删除节点、自定义规则和设置，普通覆盖升级不需要运行它。

## 规则文件

规则文件保存在用户目录下的 `~/.ShadowsocksX-NG/`：

| 文件 | 用途 |
| --- | --- |
| `gfwlist.txt` | 下载或内置的 GFWList 规则 |
| `user-rule.txt` | 你自己的 PAC 规则；更新 GFWList 不会覆盖它 |
| `gfwlist.js` | 软件根据以上规则生成的 PAC 文件 |

默认下载地址是 GFWList 官方 GitHub 仓库经 jsDelivr 分发的 CDN 地址。CDN 缓存偶尔可能落后于官方源；如果下载到更旧的规则，软件会保留较新的本地或内置规则。

## 原有功能

- 支持 SIP003 插件，并内置 `kcptun`、`simple-obfs` 和 `v2ray-plugin`。
- 支持 AEAD 加密方式、二维码和链接分享配置，以及从剪贴板或屏幕二维码导入配置。
- 支持自定义 PAC 规则，并通过 `privoxy` 提供 HTTP 代理。
- `ss-local` 通过 macOS 的 Launch Agent 在后台运行。退出菜单栏应用后，后台代理进程可能仍在运行。
- 手动模式不会自动修改系统代理设置，适合自行配置应用使用 SOCKS5 代理。

原项目重写的原因是旧实现包含大量不再使用的代码，且把 `ss-local` 源码直接放在应用中，不便更新依赖。新实现将 `ss-local` 作为独立后台程序运行，图形界面主要使用 Swift 编写。

## 系统与构建

工程的最低 macOS 部署目标设为 10.12；较旧系统的实际兼容性取决于构建工具和依赖，当前发布包未逐一验证。自行编译需要 Xcode、CocoaPods 和项目依赖。仓库默认开发分支是 `develop`。

推送分支代码会运行 [测试构建](https://github.com/luluyayawawa123/ShadowsocksX-NG-Fork/actions/workflows/feature.yml)。仅修改文档或 GitHub Actions 流程文件时跳过测试构建，需要时可在 Actions 页面手动运行。从要发布的提交创建并推送新版本 Tag，会运行 [正式构建](https://github.com/luluyayawawa123/ShadowsocksX-NG-Fork/actions/workflows/release.yml)，自动生成 DMG、校验文件和 GitHub Release。测试版和正式版均明确编译 Intel、Apple 芯片两种架构。

只修改 Markdown 文档或许可证时，会跳过测试构建；如果同一次提交还修改了程序、构建脚本或规则资源，测试构建仍会运行。

DMG 打包使用 `ditto` 保留框架中的符号链接，并在生成镜像前执行 `codesign --verify --deep --strict`，避免复制过程破坏签名结构。

如要贡献代码，请基于最新的 `develop` 新建独立分支提交修改；分支流程可参考 [GitFlow](https://nvie.com/posts/a-successful-git-branching-model/)。

## 反馈与许可

问题和建议请提交到本仓库的 [Issues](https://github.com/luluyayawawa123/ShadowsocksX-NG-Fork/issues)。本项目依据 [GPLv3 许可证](LICENSE)发布。
