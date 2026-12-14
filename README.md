<p align="center"><strong>English</strong> · <a href="README.zh-CN.md">简体中文</a></p>

![Claude Guard: See where your AI apps connect](assets/branding/banner-EN.jpg)

<p align="center">
  <a href="https://github.com/JJames646/claude-guard/releases/download/v3.2.0/ClaudeGuard-v3.2.0-macOS-arm64.zip"><img alt="Download macOS ZIP" src="https://img.shields.io/badge/Download_macOS_ZIP-Apple_Silicon-067660?style=for-the-badge&amp;logo=apple"></a>
  <a href="https://github.com/JJames646/claude-guard/releases/tag/v3.2.0"><img alt="Release 3.2.0" src="https://img.shields.io/badge/GitHub-v3.2.0-156298?style=for-the-badge&amp;logo=github"></a>
</p>
<p align="center"><a href="docs/installation.md">Installation &amp; permissions</a> · <a href="https://github.com/JJames646/claude-guard/releases/download/v3.2.0/SHA256SUMS.txt">SHA-256</a> · <a href="CHANGELOG.md">Changelog</a> · <a href="https://github.com/JJames646/claude-guard/issues">Report an issue</a></p>

**Claude Guard** is a macOS menu bar app that discovers AI apps and checks the public IP of your existing proxy. See the route, live traffic and connection decisions together. Your proxy client still handles server selection. Guard needs no subscription URL.

**macOS 14 or later · Apple Silicon · Simplified Chinese interface.** The [app ZIP](https://github.com/JJames646/claude-guard/releases/download/v3.2.0/ClaudeGuard-v3.2.0-macOS-arm64.zip) is ad hoc signed, not notarized by Apple. System filtering requires separate approval for ProxyBridge. This project is independent of Anthropic.

## Current project state

The GitHub repository has no declared license for Claude Guard's own code yet. Third-party components retain their original licenses. Do not assume the overall repository is MIT-licensed.

## System filtering in 32 seconds

What happens when a proxy drops? See how system filtering can block direct connections from selected apps, even if they ignore the proxy.

https://github.com/user-attachments/assets/fb723466-e937-4a00-806f-0ffa6e63a2ff

`00:00` Proxy drop · `00:06` Blocking direct connections · `00:11` App selection · `00:15` Auto-discovery · `00:19` Switch to system filtering · `00:23` Traffic

[观看中文版](README.zh-CN.md#32-秒看懂系统级过滤) · [Download English MP4](https://github.com/JJames646/claude-guard/releases/download/v3.2.0/ClaudeGuard-Promo-EN.mp4) · [下载中文 MP4](https://github.com/JJames646/claude-guard/releases/download/v3.2.0/ClaudeGuard-Promo-ZH.mp4) · [English subtitles](https://github.com/JJames646/claude-guard/releases/download/v3.2.0/ClaudeGuard-Promo-EN.srt) · [中文字幕](https://github.com/JJames646/claude-guard/releases/download/v3.2.0/ClaudeGuard-Promo-ZH.srt)

The animation illustrates how filtering works. The native interface uses sample data, not a live network test.

## Quick start

1. Unzip and drag `Claude Guard 3.app` into Applications. Start your proxy client. Its system HTTP and HTTPS proxies must share one port on `127.0.0.1`.
2. Review **App Monitor (应用监控)**. Automatic discovery and addition are on by default. Turn off automatic addition or stop background scanning under **Settings (设置)**. Other apps and standalone CLI executables can be selected manually.
3. Choose a mode below. Use **Setup (新手三步)** to review the proxy, confirm the client and exit, then recheck the channel. **Listed does not mean protected**. Check the channel status before starting the selected apps.

[First launch, extension approval, updates and rollback](docs/installation.md)

## Which mode fits?

| Mode | What it controls | What to check |
| --- | --- | --- |
| System filtering (系统级过滤) | Authorized ProxyBridge 4.3.0 rules can restrict matching connections even when an app ignores proxy settings. | Requires a working extension, a matching process and loaded rules. Quitting Guard or losing the extension can remove those restrictions. |
| Guard Proxy (安全阀门代理) | Only connections entering Guard's local proxy. No network extension required. | An app can ignore proxy settings. This mode cannot block direct connections outside that listener. |

Select apps individually. They share one confirmed upstream, not a separate proxy per app. Process suspension and recovery apply only to the verified Claude main process.

## Apps and routing

| <img src="assets/icons/Claude.png" width="48" alt="Claude"> | <img src="assets/icons/ChatGPT.png" width="48" alt="ChatGPT"> | <img src="assets/icons/ProxyBridge.png" width="48" alt="ProxyBridge"> | <img src="assets/icons/Shadowrocket.png" width="48" alt="Shadowrocket"> |
| :---: | :---: | :---: | :---: |
| Claude | ChatGPT | ProxyBridge filter | Example client: Shadowrocket |

Discovery recognizes Claude, ChatGPT, Codex, Cursor, Antigravity, Windsurf, Muse, Grok Bot, Perplexity, Poe, Zed, Gemini, OpenCode, Ollama and LM Studio by `.app` name. Add renamed apps manually. Guard identifies the proxy by its system settings and listening process, not by a required brand.

## Screenshots

| System filtering and exit status | Local proxy and connection counts |
| --- | --- |
| ![System dashboard](assets/screenshots/overview.png) | ![Proxy dashboard](assets/screenshots/proxy.png) |
| **App selection and exclusions** | **Discovery and update settings** |
| ![App monitor](assets/screenshots/monitor.png) | ![Settings](assets/screenshots/settings.png) |
| **Last 60 seconds and daily totals** | **Three-step setup** |
| ![Statistics](assets/screenshots/stats.png) | ![Setup](assets/screenshots/setup.png) |

[Menu bar panel](assets/screenshots/quick.png) · [Session alerts](assets/screenshots/alerts.png)

## Reading the numbers

- **Accepted** means the local listener admitted a connection, not that the remote request succeeded. **Blocked** adds listener rejections and matched system blocks. **Revoked** counts active connections explicitly closed by Guard. These session totals are shared by mode, not attributed to individual apps.
- App rows show process bytes reported by macOS and may include unproxied traffic. Channel totals count only forwarded bytes. Do not add the two.
- New connections trigger an exit check. Concurrent requests can share a check in progress. Network type, origin and risk use separate evidence. Missing or conflicting data can remain unknown. Neither IP details nor the setup score predict account status.

## Privacy

Local scans inspect app directories, executable paths and traffic counters, not command arguments, conversations or credentials. App selection, paths, exit fingerprint, preferences, recent events and daily totals stay on the Mac. The app list is not uploaded.

Exit checks contact ipify, ipwho.is, IPPure, IP99, IPYou and IPOK. Providers can see the exit IP and some requests contain that address. The WebRTC check only tests the local WebKit interface, not other apps. Optional update checks contact GitHub after launch and every six hours. Only this repository offers app updates; upstream versions are informational. Downloads do not silently replace the app.

## FAQ

**Can I skip one app?** Disable or remove it in App Monitor and apply changes. Guard remembers your choice on this Mac. Toggle it back on or select **Restore (恢复添加)** and apply. Removing an entry does not uninstall the app.

**Why is a new app missing?** Background discovery runs about every 30 seconds. Save or discard pending edits first. If active system rules must change, quit the affected apps so the next scan can apply the change.

**Why isn't TUN enough?** A TUN interface, PAC or SOCKS alone does not satisfy the HTTP proxy requirement. Check the system proxy, client and exit, then extension approval.

## Build and verify

With Apple command line developer tools installed, run `bash build.sh` in this repository. It builds a temporary `.app` and runs local checks without downloading dependencies or loading system rules. The optional first argument is a directory containing the verified ProxyBridge installer and its license. Otherwise Settings links to the vendor release.

Optional network checks from the resulting build directory:

```sh
./Check "Claude Guard 3.app/Contents/Info.plist" --live
```

For a dedicated test Mac only, quit Guard and standalone ProxyBridge first. This separate integration test requires an approved extension. It temporarily loads rules for its own test app and executable and removes them on completion. Run from the repository:

```sh
work="$(mktemp -d)"
xcrun swiftc Policy.swift Channel.swift ProxyBridge.swift Applications.swift tests/SystemCheck.swift -o "$work/SystemCheck"
"$work/SystemCheck" --local-system-test
```

Version, build number and repository are in `scripts/Package.swift`. [Signing builds](docs/installation.md#signing-builds) · [Star history](https://star-history.com/#JJames646/claude-guard&Date)

## Credits and licensing

- [AI NetGuard](https://github.com/Denszh/ai-net-guard) informed onboarding, dashboard, discovery and traffic collection. See [adaptations and MIT notice](AI-NetGuard-LICENSE.txt).
- [ProxyBridge](https://github.com/InterceptSuite/ProxyBridge) is a separate extension. The bundled installer includes its original MIT notice alongside it. Sparkle builds include its license. Product icons identify their respective owners.
- Third-party licenses apply to their components. No separate license has been specified for new code in this repository.
