# Install Claude Guard

[Project home](../README.md) · [简体中文](installation.zh-CN.md)

Requires an Apple Silicon Mac running macOS 14 or later. The app interface is in Simplified Chinese. Choose **ClaudeGuard-v3.2.0-macOS-arm64.zip**, not GitHub's `Source code` archive.

## 1. Verify the download

Download the app ZIP and `SHA256SUMS.txt` from [v3.2.0](https://github.com/JJames646/claude-guard/releases/tag/v3.2.0) into the same folder. Open Terminal in that folder and run:

```sh
shasum -a 256 -c SHA256SUMS.txt
```

Expect the ZIP filename followed by `OK`. Stop if the checksum differs. A checksum verifies the file, not the publisher's identity. The app is ad hoc signed and not notarized by Apple, so macOS may block first launch. Only proceed through system prompts if you trust the source. You can also build locally as described in the README. Do not disable system security features.

## 2. Install in Applications

For an upgrade, keep the previous ZIP, quit managed apps, pause the channel and quit the old Guard. Unzip the new download and drag `Claude Guard 3.app` to `/Applications`. Run just one copy. Find `Claude Guard 3` in Finder or Spotlight and open the dashboard from the menu bar.

## 3. Choose apps

Claude is selected initially. Roughly every 30 seconds, Guard checks the top level of `/Applications`, `~/Applications`, `/Applications/Setapp` and `/System/Applications`. Recognized AI apps are added by name. Choices are local to this Mac.

| Goal | Action |
| --- | --- |
| See candidates but choose manually | In Settings (设置), turn off 自动添加新发现的 AI 应用 and keep scanning on |
| Stop background scans | Turn off 自动扫描 AI 应用. Manual refresh and the Finder picker remain available in 应用监控 |
| Skip or restore an app | Disable, remove or restore the entry (恢复添加), then apply changes (应用更改) |
| Add a CLI tool | In 命令行 / 后台进程 choose a standalone executable or enter its absolute path. Do not add arguments, shared interpreters or the upstream proxy. Guard does not run commands for you |

Turning off automatic addition keeps the existing list. Scans do not overwrite pending edits. Quit managed apps before loading or replacing system rules.

## 4. Start and verify

1. Enable system HTTP and HTTPS proxies in your existing client. Both must point to the same `127.0.0.1` port with one identifiable listening process. PAC and automatic proxy discovery must be off. A TUN interface alone does not verify the exit.
2. **System filtering (系统级过滤):** In Settings, choose 安装 ProxyBridge and complete the separate installation. Quit standalone ProxyBridge. In Guard choose 请求授权并启动 and approve the network extension in System Settings. Guard checks the vendor signature and version 4.3.0 and waits for rules to load. It does not silently fall back to proxy mode.
3. **Guard Proxy (安全阀门代理):** This option needs no extension. When ready, launch the selected app from Guard. Direct traffic from apps that ignore proxy settings is outside this listener's control.
4. Under Setup (新手三步), review the client and exit, select 一键配置通道 and recheck. Verify mode, rules and channel status. The exit is compared with a baseline you confirm locally. No personal IP is built in.
5. Review Stats (统计), Sessions (会话) and Alerts (告警). Accepted, blocked and revoked connections are counted per mode for the current run. System mode separates system blocks from listener rejections. Pausing forwarding is not the same as quitting Guard, which unloads rules.

## Updates and rollback

Login launch, background channel startup, discovery and GitHub update checks have separate controls. Login launch may require approval under macOS Login Items and does not open a project webpage. To check manually, use the GitHub menu at the top right (检查软件更新). Repeat steps 1 and 2 to replace the app.

To roll back, quit managed apps and Guard and restore a verified older ZIP. Review the app list, mode and rules again. Features may differ. Before uninstalling, disable login launch and quit Guard. ProxyBridge is installed separately.

## Signing builds

`bash build.sh` defaults to ad hoc signing. The developer signing path requires `SIGN_IDENTITY`, `TEAM_ID`, `SPARKLE_ARCHIVE` (official Sparkle 2.10.1 archive) and `SPARKLE_PUBLIC_KEY` (EdDSA public key). Keep private keys local. Signing does not perform notarization or change the backend. `Filter/` is an experimental Claude-only extension, not the default multi-app backend.

To distribute signed updates, verify and notarize the build, test upgrades, and publish the signed archive, version-specific `appcast.xml` and notes in the same release. The current download does not silently install updates.
