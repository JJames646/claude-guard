<p align="center"><a href="README.md">English</a> · <strong>简体中文</strong></p>

![Claude Guard：看清 AI 应用的网络路径](assets/branding/banner-ZH.jpg)

<p align="center">
  <a href="https://github.com/JJames646/claude-guard/releases/download/v3.2.0/ClaudeGuard-v3.2.0-macOS-arm64.zip"><img alt="下载 macOS ZIP" src="https://img.shields.io/badge/下载_macOS_ZIP-Apple_Silicon-067660?style=for-the-badge&amp;logo=apple"></a>
  <a href="https://github.com/JJames646/claude-guard/releases/tag/v3.2.0"><img alt="版本 3.2.0" src="https://img.shields.io/badge/GitHub-v3.2.0-156298?style=for-the-badge&amp;logo=github"></a>
</p>
<p align="center"><a href="docs/installation.zh-CN.md">安装与授权</a> · <a href="https://github.com/JJames646/claude-guard/releases/download/v3.2.0/SHA256SUMS.txt">校验文件</a> · <a href="CHANGELOG.md">更新记录</a> · <a href="https://github.com/JJames646/claude-guard/issues">问题反馈</a></p>

**Claude Guard** 是 macOS 菜单栏里的多应用网络监控工具。它自动发现 AI 应用，核对当前代理的出口，在同一个看板显示连接路径、实时流量和拦截记录。已有代理继续负责选节点，Guard 不需要订阅链接。

**macOS 14 及以上 · Apple Silicon · 中文界面。** [下载应用 ZIP](https://github.com/JJames646/claude-guard/releases/download/v3.2.0/ClaudeGuard-v3.2.0-macOS-arm64.zip) 使用本地临时签名，未经 Apple 公证。系统级过滤需要另行授权 ProxyBridge。本项目与 Anthropic 无隶属关系。

## 项目状态

Claude Guard 自身代码目前没有声明整体许可证；第三方代码仍遵循各自原许可。请勿把整个仓库理解为 MIT 授权。

## 32 秒看懂系统级过滤

代理掉线后，AI 应用可能绕过代理直接联网。看看系统级过滤如何按应用规则拦截这类直连。

https://github.com/user-attachments/assets/a0d0e198-59f6-4165-bdbb-0cb345b8d05e

`00:00` 代理掉线 · `00:06` 拦截直连 · `00:11` 选择应用 · `00:15` 自动扫描与添加 · `00:19` 切换到系统级过滤 · `00:23` 通道流量

[Watch in English](README.md#system-filtering-in-32-seconds) · [下载中文 MP4](https://github.com/JJames646/claude-guard/releases/download/v3.2.0/ClaudeGuard-Promo-ZH.mp4) · [Download English MP4](https://github.com/JJames646/claude-guard/releases/download/v3.2.0/ClaudeGuard-Promo-EN.mp4) · [中文字幕](https://github.com/JJames646/claude-guard/releases/download/v3.2.0/ClaudeGuard-Promo-ZH.srt) · [English subtitles](https://github.com/JJames646/claude-guard/releases/download/v3.2.0/ClaudeGuard-Promo-EN.srt)

开场动画演示过滤原理。原生界面使用脱敏示例数据，不是实网拦截录像。

## 快速上手

1. 解压 ZIP，将 `Claude Guard 3.app` 拖到 Mac 的「应用程序」。打开现有代理客户端，确保系统 HTTP 和 HTTPS 使用同一个 `127.0.0.1` 端口。
2. 在「应用监控」核对列表。默认自动扫描并添加已识别的 AI 应用，可在「设置」中关闭自动添加或停止后台扫描。也能手动选取其他应用和独立命令行程序。
3. 选择下方一种通道。使用「新手三步」核对代理、确认工具和出口、复检通道。**已添加不代表规则已生效**，请先看通道状态，再启动受管应用。

[首次启动、网络扩展、更新与回退指南](docs/installation.zh-CN.md)

## 两种通道

| 模式 | 管理范围 | 限制 |
| --- | --- | --- |
| 系统级过滤 | 通过已授权的 ProxyBridge 4.3.0 限制匹配程序的连接，覆盖范围比仅设置代理更广 | 依赖扩展、进程匹配和已载入的规则。退出 Guard 或扩展失效后不保证继续拦截 |
| 安全阀门代理 | 管理经本机入口转发的连接，不要求网络扩展 | 应用可能忽略代理配置；其他路径不受控，不能阻止直连 |

两种模式使用同一个已确认的上游。应用选择相互独立，不是每个应用各自一条代理线路。现有断线暂停与恢复进程功能只针对经核实的 Claude 主程序，不会任意暂停其他应用。

## 应用与网络路径

| <img src="assets/icons/Claude.png" width="48" alt="Claude"> | <img src="assets/icons/ChatGPT.png" width="48" alt="ChatGPT"> | <img src="assets/icons/ProxyBridge.png" width="48" alt="ProxyBridge"> | <img src="assets/icons/Shadowrocket.png" width="48" alt="Shadowrocket"> |
| :---: | :---: | :---: | :---: |
| Claude | ChatGPT | ProxyBridge 系统过滤 | Shadowrocket 代理示例 |

自动识别 Claude、ChatGPT、Codex、Cursor、Antigravity、Windsurf、Muse、Grok Bot、Perplexity、Poe、Zed、Gemini、OpenCode、Ollama 和 LM Studio。按 `.app` 文件名识别，改名后可手动添加。代理按系统配置和监听进程识别，不限定某个品牌。

## 界面图集

| 系统级过滤：核对通道与出口 | 安全阀门代理：查看本机入口 |
| --- | --- |
| ![系统过滤看板](assets/screenshots/overview.png) | ![代理看板](assets/screenshots/proxy.png) |
| **应用监控：逐个启用、停用或移除** | **设置：分别控制自动发现与更新** |
| ![应用监控](assets/screenshots/monitor.png) | ![设置](assets/screenshots/settings.png) |
| **统计：60 秒曲线与每日累计** | **向导：三步核对通道** |
| ![统计](assets/screenshots/stats.png) | ![向导](assets/screenshots/setup.png) |

[菜单栏快速查看](assets/screenshots/quick.png) · [本次运行告警](assets/screenshots/alerts.png)

## 数据含义与隐私

- 扫描应用目录、读取进程可执行路径和系统流量计数，不采集命令行参数、对话或会话凭据。不要添加共享解释器或上游代理本身。
- 本地偏好保存所选路径、出口摘要、设置、近期事件和日流量。应用列表不上传。应用行显示系统当前可归属的进程字节数，可能包含非代理流量；通道流量只统计入口实际转发的字节，二者不能相加。
- 放行指入口接受转发，不表示远端请求成功。拦截为入口拒绝加上匹配的系统阻断事件；主动断开的旧连接另计。会话记录为共享入口数据，不能分摊到单个应用。
- 新连接触发出口核验，并发连接可共享尚在进行的核验。IP 属性、质量、风险按有效来源独立判断，缺失或冲突时不编造结论。出口、时区与网络体检不等同于账号风险。
- 检测会请求 ipify、ipwho.is、IPPure、IP99、IPYou 和 IPOK 等第三方服务，服务方可看到请求出口，部分查询包含出口地址。WebRTC 项仅检查本机 WebKit 接口，并非其他应用的泄漏测试。
- 默认在启动后及每六小时向 GitHub 查询一次，可关闭或手动检查。仅本仓库提供应用更新，另外两个项目只展示版本。发现新版本后可下载对应 ZIP，不会静默替换应用。

## 常见问题

**不想自动添加某个应用？** 在「应用监控」停用或移除，点「应用更改」。这台 Mac 会记住选择。再次启用开关，或点「恢复添加」后保存即可。移除不会卸载软件。

**为什么没有自动更新监控列表？** 后台约每 30 秒扫描一次。有未保存的更改，或载入系统规则需要先退出受管程序时，列表更新会等到条件满足后再试。

**检测到了 TUN，为什么通道还没就绪？** 仅有 TUN、PAC 或 SOCKS 不满足当前 HTTP 代理要求。先核对系统代理、当前工具和出口，再检查扩展授权。

## 构建与验证

需安装 Apple 命令行开发工具。在项目目录执行：

```sh
bash build.sh
```

脚本输出临时目录中的 `.app` 并运行本机检查。可选的首个参数是已验证的 ProxyBridge 安装包与许可文件所在目录；未打包时由设置页打开官方发布页。普通构建不下载依赖、不加载系统过滤规则。联网复测在构建目录运行：

```sh
./Check "Claude Guard 3.app/Contents/Info.plist" --live
```

以下为单独的系统集成测试。仅在专用测试环境、已授权扩展、Guard 与独立 ProxyBridge 均退出时使用。测试会临时启用系统扩展，只给本次创建的应用包和命令行探针设置规则，结束后卸载测试规则。

```sh
work="$(mktemp -d)"
xcrun swiftc Policy.swift Channel.swift ProxyBridge.swift Applications.swift tests/SystemCheck.swift -o "$work/SystemCheck"
"$work/SystemCheck" --local-system-test
```

版本号、构建号和仓库名在 `scripts/Package.swift` 中维护。[签名构建说明](docs/installation.zh-CN.md#签名构建) · [Star 历史](https://star-history.com/#JJames646/claude-guard&Date)

## 致谢与许可

- [AI NetGuard](https://github.com/Denszh/ai-net-guard)：参考三步引导、面板、应用扫描和流量采集等实现，改编说明与 MIT 许可见 [AI-NetGuard-LICENSE.txt](AI-NetGuard-LICENSE.txt)。
- [ProxyBridge](https://github.com/InterceptSuite/ProxyBridge) 是独立网络扩展，随包附原始 MIT 许可证。启用 Sparkle 的构建附带其原许可。图标仅用于识别对应产品，各归原权利人所有。
- 第三方组件遵循各自的许可。此仓库新增代码的对外授权范围待项目所有者确认。
