// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import Metal
import UniformTypeIdentifiers

func checkComputer() throws -> Hardware {
    let probe = Process()
    probe.executableURL = URL(fileURLWithPath: "/usr/bin/arch")
    probe.arguments = ["-x86_64", "/usr/bin/true"]
    probe.standardError = FileHandle.nullDevice
    try probe.run()
    probe.waitUntilExit()
    guard probe.terminationReason == .exit, probe.terminationStatus == 0 else {
        throw Issue("这台 Mac 需要 Apple 提供的 Rosetta。请在“终端”运行 softwareupdate --install-rosetta，按提示完成安装，然后回到 Silvex 点“播放”。",
                    "This Mac needs Rosetta from Apple. Run softwareupdate --install-rosetta in Terminal, follow Apple's prompts, then click Play in Silvex.")
    }
    guard let gpu = Hardware.detect() else {
        throw Issue("找不到可用的 Metal 设备。", "No Metal device is available.")
    }
    return gpu
}

private func busy(_ headline: String, _ detail: String, work: @escaping () throws -> Void) throws {
    let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 464, height: 128),
                        styleMask: [.titled], backing: .buffered, defer: false)
    panel.title = "Silvex"
    panel.isReleasedWhenClosed = false
    panel.hidesOnDeactivate = false
    let spinner = NSProgressIndicator(frame: NSRect(x: 22, y: 50, width: 32, height: 32))
    spinner.style = .spinning
    spinner.startAnimation(nil)
    let header = NSTextField(labelWithString: headline)
    header.font = .systemFont(ofSize: 16, weight: .semibold)
    header.frame = NSRect(x: 75, y: 76, width: 370, height: 23)
    let body = NSTextField(wrappingLabelWithString: detail)
    body.frame = NSRect(x: 75, y: 18, width: 370, height: 50)
    body.textColor = .secondaryLabelColor
    for view in [spinner, header, body] { panel.contentView?.addSubview(view) }
    panel.center()
    NSApp.activate(ignoringOtherApps: true)
    panel.makeKeyAndOrderFront(nil)
    defer { panel.orderOut(nil) }
    // Modal event processing keeps the panel responsive, including during archive extraction.
    final class ResultBox { var error: Error? }
    let result = ResultBox()
    DispatchQueue.global(qos: .userInitiated).async {
        do { try work() } catch { result.error = error }
        DispatchQueue.main.async { NSApp.stopModal() }
    }
    NSApp.runModal(for: panel)
    if let error = result.error { throw error }
}

// An explicit selection in Silvex takes priority over an existing installation.
// LocalImport still checks the archive, engine pins and Apple signatures.
private func preferredGraphics() -> GraphicsSource? {
    if let path = ProcessInfo.processInfo.environment["SILVEX_TOOLKIT_DMG"], path.hasPrefix("/") {
        let file = URL(fileURLWithPath: path)
        if file.pathExtension.lowercased() == "dmg", file.regular { return .toolkit(file) }
    }
    guard defaultEngine.physical.path == defaultEngine.path, (try? engineRelease(defaultEngine)) != nil,
          defaultEngine.child(".silvex-ready").regular,
          defaultEngine.child("target/wine-cx/.apple-added").regular else { return nil }
    return .installed(defaultEngine)
}

private final class AppleDownloads: NSObject {
    @objc func open(_ sender: NSButton) {
        let url = URL(string: "https://developer.apple.com/download/all/?q=game%20porting%20toolkit")!
        NSWorkspace.shared.open(url)
    }
}

private func chooseToolkit() -> GraphicsSource? {
    let panel = NSOpenPanel()
    panel.title = tr("Silvex · Apple 图形组件", "Silvex · Apple Graphics")
    panel.message = tr("请选择从 Apple 下载的完整 Game_Porting_Toolkit .dmg 文件。若尚未下载，请点下方按钮登录 Apple，下载后回到此窗口选择文件。",
                       "Select the original Game_Porting_Toolkit .dmg from Apple. To get it, use the button below, sign in to Apple and return here after downloading.")
    panel.prompt = tr("导入", "Import")
    panel.directoryURL = fm.urls(for: .downloadsDirectory, in: .userDomainMask).first
    panel.canChooseDirectories = false
    panel.canChooseFiles = true
    panel.hidesOnDeactivate = false
    panel.allowsMultipleSelection = false
    panel.allowedContentTypes = [UTType(filenameExtension: "dmg") ?? .diskImage]
    // Keep the same picker open while the user signs in on Apple's site.
    let downloads = AppleDownloads()
    let button = NSButton(title: tr("从 Apple 下载工具包", "Download Toolkit from Apple"),
                          target: downloads, action: #selector(AppleDownloads.open(_:)))
    button.sizeToFit()
    panel.accessoryView = button
    panel.isAccessoryViewDisclosed = true
    NSApp.activate(ignoringOtherApps: true)
    let response = withExtendedLifetime(downloads) { panel.runModal() }
    guard response == .OK, let url = panel.url else { return nil }
    return .toolkit(url)
}

func prepareEngine(force: Bool) throws -> URL? {
    let app = try embeddedHost()
    let exists = fm.fileExists(atPath: privateEngine.path)
    if exists && !force {
        do { try verifyLocal(privateEngine); return privateEngine }
        catch {
            if dialog(tr("Silvex 运行文件需要修复", "Silvex runtime needs repair"), error.localizedDescription,
                      [tr("重新导入", "Reimport"), tr("取消", "Cancel")]) != 0 { return nil }
        }
    }
    let free = try? supportBase.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity
    if let bytes = free, bytes < 2 * 1024 * 1024 * 1024 {
        throw Issue("请先为运行环境腾出至少 2 GB，另需缓存空间。", "Free at least 2 GB for setup plus room for caches.")
    }
    var preferred = preferredGraphics()
    while let graphics = preferred ?? chooseToolkit() {
        preferred = nil
        do {
            try busy(tr("正在准备 Silvex 引擎", "Preparing the Silvex engine"),
                     tr("正在校验内置引擎和 Apple 图形组件。首次准备可能需要几分钟。",
                        "Verifying the built-in engine and Apple graphics. First setup may take a few minutes.")) {
                try graphics.withImport(app: app) { try $0.install(to: privateEngine, replace: exists) }
            }
            try verifyLocal(privateEngine)
            return privateEngine
        } catch {
            // Mount cleanup can fail after a successful first install. Preserve
            // the original diagnostic and let the next Play verify the new tree.
            if !exists && fm.fileExists(atPath: privateEngine.path) { throw error }
            if dialog(tr("导入未完成", "Import incomplete"), error.localizedDescription,
                      [tr("选择 Apple 工具包", "Choose Apple Toolkit"), tr("取消", "Cancel")]) != 0 { break }
        }
    }
    return nil
}

func initializeWine(_ run: Runtime) throws {
    let prefix = run.engine.child("target/wineprefix-play")
    try validate(prefix, folder: true)
    let ready = run.engine.child(".v24-wine-ready")
    try validate(ready, folder: false)
    if ready.regular && prefix.child("system.reg").regular && prefix.child("user.reg").regular { return }
    let file = run.root.child("Logs/wine-\(UUID().uuidString).log")
    let fd = open(file.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
    guard fd >= 0 else { throw CocoaError(.fileWriteUnknown) }
    let log = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    defer { try? log.close() }
    let process = try run.process(log)
    process.arguments = ["tools/macos/winmac.sh", "--version"]
    process.environment?["WINEMSYNC"] = "1"
    try busy(tr("正在初始化 Wine", "Initializing Wine"),
             tr("Silvex 正在创建独立的 Windows 目录。", "Silvex is creating a private Windows directory.")) {
        try process.run()
        process.waitUntilExit()
        if process.terminationReason == .exit && process.terminationStatus == 0 {
            for _ in 0..<48 {
                if prefix.child("system.reg").regular && prefix.child("user.reg").regular { break }
                Thread.sleep(forTimeInterval: 0.25)
            }
        }
        guard process.terminationReason == .exit && process.terminationStatus == 0,
              prefix.child("system.reg").regular && prefix.child("user.reg").regular else {
            throw Issue("Wine 初始化未完成，详情见\n\(file.path)", "Wine initialization failed. See\n\(file.path)")
        }
        try Data("ok".utf8).write(to: ready, options: .atomic)
    }
}
