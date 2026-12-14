#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
stage="$(mktemp -d "${TMPDIR:-/tmp}/ClaudeGuard3.XXXXXXXX")"
app="$stage/Claude Guard 3.app"
hostid=local.james.claudeguard2
ext="$app/Contents/Library/SystemExtensions/$hostid.filter.systemextension"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp AI-NetGuard-LICENSE.txt GitHub.png "$app/Contents/Resources/"
link=()
rights=()
team=""
if [[ -n "${SIGN_IDENTITY:-}" ]]; then
    team="${TEAM_ID:?缺少签名团队}"
    [[ "$team" =~ ^[A-Z0-9]{10}$ ]] || exit 2
    archive="${SPARKLE_ARCHIVE:?缺少 Sparkle-2.10.1.tar.xz}"
    : "${SPARKLE_PUBLIC_KEY:?缺少更新公钥}"
    [[ "$(shasum -a 256 "$archive" | awk '{print $1}')" == 1a856d2a9edb8e628de88121d7be04cf0e2167f8641650b78fca00b14244cf27 ]] || exit 2
    tar -xf "$archive" -C "$stage"
    codesign --verify --deep --strict "$stage/Sparkle.framework"
    mkdir -p "$app/Contents/Frameworks"
    ditto "$stage/Sparkle.framework" "$app/Contents/Frameworks/Sparkle.framework"
    cp "$stage/LICENSE" "$app/Contents/Resources/Sparkle-LICENSE.txt"
    link=(-F "$stage" -framework Sparkle -Xlinker -rpath -Xlinker @executable_path/../Frameworks)
fi
if [[ "${GUARD_BACKEND:-bridge}" == native ]]; then
    : "${team:?原生扩展需要签名}"
    mkdir -p "$ext/Contents/MacOS"
    cp "${APP_PROFILE:?缺少应用描述文件}" "$app/Contents/embedded.provisionprofile"
    cp "${FILTER_PROFILE:?缺少扩展描述文件}" "$ext/Contents/embedded.provisionprofile"
    xcrun swiftc -O -target arm64-apple-macos14.0 Policy.swift Filter/main.swift -o "$ext/Contents/MacOS/GuardFilter"
fi
sources=(Policy.swift Channel.swift ProxyBridge.swift Protection.swift Monitor.swift Applications.swift Guard.swift Releases.swift)
xcrun swiftc -O -target arm64-apple-macos14.0 ${link[@]+"${link[@]}"} "${sources[@]}" ConsoleViews.swift MonitorViews.swift main.swift -o "$app/Contents/MacOS/ClaudeGuard3"
xcrun swift scripts/Package.swift "$stage" "$team"
iconutil -c icns "$stage/Guard.iconset" -o "$app/Contents/Resources/Guard.icns"
plutil -lint "$app/Contents/Info.plist"
if [[ -d "$ext" ]]; then
    plutil -lint "$ext/Contents/Info.plist"
    codesign --force --options runtime --timestamp --sign "$SIGN_IDENTITY" --entitlements "$stage/$hostid.filter.entitlements" "$ext"
    codesign --verify --strict "$ext"
    rights=(--entitlements "$stage/$hostid.entitlements")
fi
if [[ -z "$team" ]]; then
    if [[ -n "${1:-}" ]]; then
        cp "$1/ProxyBridge-v4.3.0-Universal-Installer.pkg" "$1/ProxyBridge-LICENSE.txt" "$app/Contents/Resources/"
    fi
    codesign --force --sign - --timestamp=none "$app"
    printf '使用本地签名，未公证。ProxyBridge 需手动安装和授权。\n'
else
    codesign --force --options runtime --timestamp --sign "$SIGN_IDENTITY" ${rights[@]+"${rights[@]}"} "$app"
fi
codesign --verify --strict --deep "$app"
xcrun swiftc -target arm64-apple-macos14.0 "${sources[@]}" tests/Check.swift -o "$stage/Check"
"$stage/Check" "$app/Contents/Info.plist"
printf '已通过检查：%s\n' "$app"
