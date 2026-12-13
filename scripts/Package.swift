import AppKit

let files = FileManager.default
let stage = URL(fileURLWithPath: CommandLine.arguments[1])
let contents = stage.appendingPathComponent("Claude Guard 3.app/Contents")
let icons = stage.appendingPathComponent("Guard.iconset")
try files.createDirectory(at: icons, withIntermediateDirectories: true)

let team = CommandLine.arguments[2]
let version = "3.1.0", build = "5"
let repo = "JJames646/claude-guard"
let native = ProcessInfo.processInfo.environment["GUARD_BACKEND"] == "native"
let hostID = "local.james.claudeguard2"
let filterID = hostID + ".filter"
let service = team + "." + filterID + ".control"
let usage = "限制所选应用的网络连接。暂停通道时拒绝受管连接。"
var plist: [String: Any] = [
    "CFBundleIdentifier": hostID,
    "CFBundleExecutable": "ClaudeGuard3",
    "CFBundleName": "Claude Guard 3",
    "CFBundleDisplayName": "Claude Guard 3",
    "CFBundlePackageType": "APPL",
    "CFBundleVersion": build,
    "CFBundleShortVersionString": version,
    "GuardRepository": repo,
    "GuardBackend": native ? "native" : "bridge",
    "CFBundleDevelopmentRegion": "zh_CN",
    "CFBundleIconFile": "Guard.icns",
    "LSMinimumSystemVersion": "14.0",
    "NSSystemExtensionUsageDescription": usage,
    "GuardTeam": team
]
if !team.isEmpty {
    guard let key = ProcessInfo.processInfo.environment["SPARKLE_PUBLIC_KEY"],
          Data(base64Encoded: key)?.count == 32 else { fatalError("缺少有效的更新公钥") }
    plist["SUPublicEDKey"] = key
    plist["SUFeedURL"] = "https://github.com/\(repo)/releases/latest/download/appcast.xml"
    plist["SUEnableAutomaticChecks"] = false
    plist["SUAutomaticallyUpdate"] = false
}
try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
    .write(to: contents.appendingPathComponent("Info.plist"))

let ext = contents.appendingPathComponent("Library/SystemExtensions/\(filterID).systemextension/Contents")
let filter: [String: Any] = [
    "CFBundleIdentifier": filterID, "CFBundleExecutable": "GuardFilter",
    "CFBundleName": "Claude Guard Filter", "CFBundlePackageType": "SYSX",
    "CFBundleVersion": build, "CFBundleShortVersionString": version, "LSMinimumSystemVersion": "14.0",
    "NSSystemExtensionUsageDescription": usage, "GuardTeam": team,
    "NetworkExtension": ["NEMachServiceName": service,
                         "NEProviderClasses": ["com.apple.networkextension.filter-data": "GuardFilter"]]
]
if native {
    try PropertyListSerialization.data(fromPropertyList: filter, format: .xml, options: 0)
        .write(to: ext.appendingPathComponent("Info.plist"))
}

if native && !team.isEmpty {
    for id in [hostID, filterID] {
        var rights: [String: Any] = [
            "com.apple.application-identifier": team + "." + id,
            "com.apple.developer.team-identifier": team,
            "com.apple.developer.networking.networkextension": ["content-filter-provider-systemextension"],
            "com.apple.security.application-groups": [service]
        ]
        if id == hostID { rights["com.apple.developer.system-extension.install"] = true }
        try PropertyListSerialization.data(fromPropertyList: rights, format: .xml, options: 0)
            .write(to: stage.appendingPathComponent("\(id).entitlements"))
    }
}

for base in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let pixels = base * scale
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        let transform = NSAffineTransform()
        transform.scale(by: CGFloat(pixels) / 100)
        transform.concat()
        let tile = NSBezierPath(roundedRect: NSRect(x: 6, y: 6, width: 88, height: 88), xRadius: 21, yRadius: 21)
        NSGradient(starting: NSColor(srgbRed: 0.06, green: 0.25, blue: 0.26, alpha: 1),
                   ending: NSColor(srgbRed: 0.08, green: 0.63, blue: 0.53, alpha: 1))!.draw(in: tile, angle: 90)
        let mark = NSImage(systemSymbolName: "checkmark.shield", accessibilityDescription: nil)!
            .withSymbolConfiguration(.init(paletteColors: [.white]))!
        mark.draw(in: NSRect(x: 23, y: 19, width: 54, height: 62))
        NSGraphicsContext.restoreGraphicsState()
        let name = "icon_\(base)x\(base)" + (scale == 2 ? "@2x" : "") + ".png"
        try bitmap.representation(using: .png, properties: [:])!.write(to: icons.appendingPathComponent(name))
    }
}
