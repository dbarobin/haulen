<div align="center">

<img src="assets/logo/haulen.svg" width="112" alt="">

# Haulen

**稳稳拉回，静静完成。**

[下载](#安装) · [赞助](https://github.com/sponsors/dbarobin) · [捐赠](https://ko-fi.com/robinwen) · [English](README.md)

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="assets/screenshots/main-zh-Hans-dark.png">
  <img src="assets/screenshots/main-zh-Hans-light.png" width="760" alt="Haulen 主窗口：六个下载任务、标签栏和限速表盘">
</picture>

</div>

Haulen 是一款 macOS 下载管理器。粘贴链接，它会自动判断这是文件、种子还是视频网页。免费、开源、原生，没有账号，也没有任何追踪。

## 功能

| | |
|---|---|
| **文件** | 单任务多线程，重启后继续下载，校验和验证，支持需要登录的服务器 |
| **BT 种子** | 磁力链接与 `.torrent` 文件，开始前选择文件，按分享率或时长停止做种，通过 NAT-PMP 和 UPnP 映射端口 |
| **视频与音频** | 支持 yt-dlp 能解析的所有网站，可选画质、格式和字幕，也可只保留声音 |
| **标签** | 按类型、文件名、扩展名、域名或链接设置规则。每个标签可有独立目录，可同步为访达标签，也可将歌曲加入「音乐」 |
| **计划任务** | 在一周的时间格上涂抹：全部活跃、仅下载、仅做种或关闭 |
| **智能限速** | Safari 在前台时，或在指定时段，自动放慢 |
| **搜索** | 搜索影音，或通过 Torznab 连接自建的 Jackett、Prowlarr |

此外还有菜单栏面板、悬浮拖放篮、快速查看和[浏览器扩展](browser-extension/README.md#简体中文)。

## 安装

需要 macOS 14 或更高版本，支持 Apple 芯片与 Intel。用 Homebrew 安装时会一并装好必需的 aria2：

```sh
brew tap dbarobin/haulen https://github.com/dbarobin/haulen
brew install --cask dbarobin/haulen/haulen
```

也可以从[最新 Release](https://github.com/dbarobin/haulen/releases/latest) 下载 `Haulen-x.y.z.dmg`。

**首次打开。** Haulen 尚未使用付费开发者证书签名，macOS 可能会拦截一次。请打开「系统设置 → 隐私与安全性」，点「仍要打开」。

## 引擎

Haulen 负责界面，下载由三个开源程序完成，欢迎页会帮你安装。

| 程序 | 用途 | 来源 |
|---|---|---|
| [aria2](https://aria2.github.io) | 文件与种子 | Homebrew（aria2 官方不提供 macOS 版本） |
| [yt-dlp](https://github.com/yt-dlp/yt-dlp) | 视频网页、影音搜索 | 官方 GitHub Release 或 Homebrew |
| [FFmpeg](https://ffmpeg.org) | 合并画面与声音、转换音频 | 第三方构建 [ffmpeg-static](https://github.com/eugeneware/ffmpeg-static) 或 Homebrew |

由 Haulen 下载的程序，使用前都会与发布的 SHA-256 核对。YouTube 还需要 JavaScript 运行时：`brew install deno`。

## 隐私与权限

Haulen 没有统计、没有账号、没有自建服务器。它只连接你要下载的内容、你启用的搜索源、用于端口映射的路由器，以及用于获取引擎和更新的 GitHub。如果 VPN 对 DNS 返回虚假地址，Haulen 会通过 1.1.1.1 查询种子 Tracker 的真实地址。aria2 只在本机监听命令，每次启动都使用新的随机密钥。密码保存在钥匙串中。

| 权限 | 使用时机 |
|---|---|
| 通知 | 首次有任务完成或失败时 |
| 本地网络 | 映射端口，或开启 LPD 时 |
| 自动化（音乐） | 标签开启「与『音乐』App 整合」时 |
| 完全磁盘访问权限 | 仅在读取 Safari 登录状态下载视频时需要，其他浏览器不需要 |

## 须知

- **代理**适用于文件、网页 Tracker 和视频。aria2 始终直连种子的 Peer。
- **VPN 与代理工具**：aria2 在部分 VPN 下会读错 Peer 地址，因此由 Haulen 同时询问所有 Tracker 再转交。部分 VPN 还会替不在线的 Peer 接受连接，因此 Haulen 会先确认哪些 Peer 真正应答，也能自行获取磁力链接的文件列表。经 VPN 连接 Peer 仍会慢一些。
- aria2 不支持 **µTP** 和仅含 BitTorrent v2 的种子。
- 「端口已映射」表示路由器已同意转发。Haulen 没有服务器，无法从外网实测端口。
- 无法下载受 **DRM** 保护的内容。
- 目前在 macOS 27.3（Apple 芯片）上测试过，欢迎[反馈](https://github.com/dbarobin/haulen/issues)旧系统和 Intel Mac 上的情况。

请只下载你有权获取的内容。

## 参与贡献

发现问题请[提交 Issue](https://github.com/dbarobin/haulen/issues)。从源码构建请看 [CONTRIBUTING.md](CONTRIBUTING.md)。

## 支持

如果 Haulen 帮到了你，欢迎[在 GitHub 上赞助我](https://github.com/sponsors/dbarobin)，或[在 Ko-fi 请我喝杯咖啡](https://ko-fi.com/robinwen)。

## 许可证

[MIT](LICENSE)。aria2、yt-dlp 和 FFmpeg 是独立程序，遵循各自的许可证。
