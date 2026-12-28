// SPDX-License-Identifier: GPL-3.0-or-later
// First-run preparation for V24 Metal. Both Silvex engine stages exit before gameplay.
import AppKit
import CryptoKit
import Metal

enum Stage: String, CaseIterable {
    case shaders = "only", pipelines
    var title: String {
        switch self {
        case .shaders: return tr("1 / 2    正在准备本机着色器", "1 / 2    Preparing shaders")
        case .pipelines: return tr("2 / 2    正在编译 Metal 管线", "2 / 2    Building Metal pipelines")
        }
    }
    func succeeded(_ log: String) -> Bool {
        let pattern: String
        switch self {
        case .shaders:
            pattern = #"(?m)^containers +[1-9][0-9]* in [^\n]+: ([1-9][0-9]* already cached|[0-9]+ already cached, [1-9][0-9]* translated)"#
        case .pipelines:
            pattern = #"(?m)^Metal pipelines: (all [1-9][0-9]* pipelines already cached|[1-9][0-9]* of [1-9][0-9]* resolved)"#
        }
        return log.range(of: pattern, options: .regularExpression) != nil &&
            log.range(of: #"\b[1-9][0-9]* write failures?"#, options: .regularExpression) == nil
    }
}

final class PreparationWindow {
    let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 466, height: 200),
                        styleMask: [.titled, .miniaturizable], backing: .buffered, defer: false)
    let heading = NSTextField(labelWithString: "")
    let count = NSTextField(labelWithString: "")
    let bar = NSProgressIndicator()
    let continueToGame = NSButton(checkboxWithTitle: tr("准备完成后启动游戏", "Play when ready"), target: nil, action: nil)
    private var current: Stage?

    init() {
        panel.title = "Silvex"
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        heading.font = .systemFont(ofSize: 17, weight: .semibold)
        heading.frame = NSRect(x: 26, y: 148, width: 418, height: 25)
        bar.frame = NSRect(x: 28, y: 115, width: 410, height: 18)
        bar.style = .bar
        bar.minValue = 0
        bar.maxValue = 100
        count.font = .monospacedDigitSystemFont(ofSize: 13, weight: .regular)
        count.textColor = .secondaryLabelColor
        count.frame = NSRect(x: 26, y: 88, width: 410, height: 20)
        let info = NSTextField(labelWithString: tr("首次准备可能需要较长时间。下次会复用本机缓存。",
                                                   "First setup can take a while. Later launches reuse this cache."))
        info.frame = NSRect(x: 26, y: 59, width: 420, height: 20)
        continueToGame.state = .on
        continueToGame.frame = NSRect(x: 26, y: 21, width: 410, height: 24)
        for view in [heading, bar, count, info, continueToGame] { panel.contentView?.addSubview(view) }
        panel.center()
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
    }

    func update(_ stage: Stage, _ output: String) {
        if stage != current {
            current = stage
            heading.stringValue = stage.title
            bar.isIndeterminate = true
            bar.startAnimation(nil)
            count.stringValue = tr("正在检查缓存…", "Checking the cache…")
        }
        let type = stage == .shaders ? "containers" : "pipelines to make"
        let regex = try? NSRegularExpression(pattern: "([0-9]+) of ([0-9]+) " + type + " [(]([0-9]+)%[)]")
        let text = output as NSString
        guard let match = regex?.matches(in: output, range: NSRange(location: 0, length: text.length)).last else { return }
        let n = text.substring(with: match.range(at: 1)), total = text.substring(with: match.range(at: 2))
        let percent = text.substring(with: match.range(at: 3))
        bar.isIndeterminate = false
        bar.doubleValue = Double(percent) ?? 0
        count.stringValue = "\(n) / \(total)   ·   \(percent)%"
    }
}

extension Runtime {
    func process(_ output: FileHandle, preparing stage: Stage? = nil) throws -> Process {
        guard let plan else { throw Planning.changed }
        var env = environment()
        if let stage = stage {
            env["WINMAC_PREWARM"] = stage.rawValue
            env["WINMAC_PREWARM_WINDOW"] = "0"
            let jobs = String(plan.prewarmJobs)
            env["WINMAC_PREWARM_JOBS"] = jobs
            env["WINMAC_METAL_COMPILER_JOBS"] = jobs
            if plan.prewarmJobs == 1 { env["WINMAC_MSC_WORKERS"] = "1" }
        }
        for key in ["USER", "LOGNAME", "TMPDIR", "LANG", "LC_ALL", "__CF_USER_TEXT_ENCODING", "SHELL"] {
            env[key] = ProcessInfo.processInfo.environment[key]
        }
        env["HOME"] = home.path
        env["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin"
        env["WINE"] = engine.child("target/wine-cx/bin/wine").path
        env["WINEPREFIX"] = engine.child("target/wineprefix-play").path
        env["WINMAC_HELPER_DXC"] = engine.child("target/dxc-d3dmetal").path
        env["DXC_LIB"] = engine.child("target/wine-cx/lib/external/D3DMetal.framework/Versions/A/Resources/libdxcompiler.dylib").path
        if let host = try? embeddedHost() {
            env["WINMAC_APP_ICON"] = host.child("Contents/Resources/Silvex.icns").path
        } else {
            env["WINMAC_APP_ICON"] = Bundle.main.resourceURL?.child("V24Metal.icns").path
        }
        let p = Process()
        p.currentDirectoryURL = engine
        p.executableURL = URL(fileURLWithPath: "/bin/bash")
        p.arguments = ["tools/macos/repro-native.sh", game.child(titleExe).path]
        p.environment = env
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = output
        p.standardError = output
        try applyHostOptions(to:p, options:options)
        return p
    }

    func cacheKey() throws -> Data {
        var key = hashes.filter { $0.key != "profile.json" }
        key["build"] = try engineRelease(engine).archive
        key["device"] = plan?.hardware.name ?? "offline"
        key["variant"] = cacheID
        key["system"] = ProcessInfo.processInfo.operatingSystemVersionString
        for file in [game.child("shaders.rpf"),
                     engine.child("target/wine-cx/lib/external/D3DMetal.framework/Versions/A/Resources/libmetalirconverter.dylib")] {
            let meta = try file.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
            key[file.lastPathComponent] = "\(meta.fileSize ?? 0)/\(meta.contentModificationDate?.timeIntervalSince1970 ?? 0)"
        }
        let bytes = try JSONSerialization.data(withJSONObject: key, options: [.sortedKeys])
        return Data(SHA256.hash(data: bytes))
    }

    func evidence(_ stage: Stage) -> Bool {
        func children(_ url: URL) -> [URL] {
            guard (try? validate(url, folder: true)) != nil else { return [] }
            return (try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)) ?? []
        }
        let shaderDir = cache.child("shaders")
        let hasWarm = children(shaderDir).contains { folder in
            children(folder).contains { file in
                file.lastPathComponent.hasPrefix("warm-") && file.pathExtension == "done" &&
                // 1.3-20 translate.rs writes WARM_DONE only after the Metal
                // stage ran. Do not accept the previous engine's "ok" marker.
                file.regular && file.physical.path == file.path && (try? Data(contentsOf: file)) == Data("ok 2".utf8)
            }
        }
        guard hasWarm else { return false }
        let archives = children(metalCache).filter { $0.lastPathComponent.hasPrefix("metal-cache-") }
        let hasLibraries = archives.contains { folder in
            children(folder).contains { file in
                file.lastPathComponent.hasPrefix("pipelines") && file.pathExtension == "metallib" &&
                file.regular && file.physical.path == file.path &&
                ((try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) > 0
            }
        }
        guard hasLibraries else { return false }
        if stage == .shaders { return true }
        let index = cache.child("pipelines/prebuilt-metal-pipelines.txt")
        return index.regular && index.physical.path == index.path &&
            ((try? index.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) > 0
    }

    func prepareForPlay(showWindow: Bool, force: Bool) throws -> Bool {
        let key = try cacheKey()
        var progress: PreparationWindow?
        defer { progress?.panel.orderOut(nil) }
        var changed = force
        for stage in Stage.allCases {
            try recheck()
            let stamp = cache.child("v24-" + stage.rawValue + ".stamp")
            try validate(stamp, folder: false)
            if !changed, (try? Data(contentsOf: stamp)) == key, evidence(stage) { continue }
            changed = true
            try Data().write(to: stamp, options: .atomic)
            let log = root.child("Logs/setup-\(stage.rawValue)-\(UUID().uuidString).log")
            let fd = open(log.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard fd >= 0 else { throw Issue("无法创建准备日志。", "Could not create a setup log.") }
            let stream = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            let reader = try FileHandle(forReadingFrom: log)
            defer { try? reader.close() }
            if showWindow, progress == nil { progress = PreparationWindow() }
            progress?.update(stage, "")
            let task = try process(stream, preparing: stage)
            if !showWindow { print(stage.title, log.path) }
            try task.run()
            while task.isRunning {
                if let display = progress {
                    let until = Date(timeIntervalSinceNow: 0.35)
                    while Date() < until, let event = NSApp.nextEvent(matching: .any, until: until, inMode: .default, dequeue: true) {
                        NSApp.sendEvent(event)
                    }
                    NSApp.updateWindows()
                    if let bytes = try reader.read(upToCount: 262144), !bytes.isEmpty {
                        display.update(stage, String(decoding: bytes, as: UTF8.self))
                    }
                } else { task.waitUntilExit() }
            }
            task.waitUntilExit()
            try stream.close()
            let output = String(decoding: try Data(contentsOf: log), as: UTF8.self)
            guard task.terminationReason == .exit, task.terminationStatus == 0,
                  stage.succeeded(output), evidence(stage) else {
                throw Issue("本机渲染准备未完成，已停止启动。请检查磁盘空间和 Silvex 安装后重试。\n\(log.path)",
                            "Local rendering setup did not finish. Check free space and Silvex, then retry.\n\(log.path)")
            }
            try key.write(to: stamp, options: .atomic)
        }
        return progress?.continueToGame.state != .off
    }
}
