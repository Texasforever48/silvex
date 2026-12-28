// SPDX-License-Identifier: GPL-3.0-or-later
// V24 Metal for Silvex 2.4.1, 2026-12-28
import AppKit
import Foundation

// Read-only checks and disposable offline staging. No gameplay entry point here.
func offline(_ args: [String]) throws {
    let usage = Issue("请使用 --hardware、--check-silvex --silvex 路径、--check --game 路径，或 --check-inputs --silvex 路径 [--toolkit 映像 | --engine 路径]。",
                      "Use --hardware, --check-silvex --silvex PATH, --check --game PATH, or --check-inputs --silvex PATH [--toolkit DMG | --engine PATH].")
    guard let mode = args.first, args.count % 2 == 1 else { throw usage }
    if ["--plan", "--shell-plan"].contains(mode), args.count == 1 {
        guard let gpu = Hardware.detect() else { throw Issue("找不到可用的 Metal 设备。", "No Metal device is available.") }
        if mode == "--shell-plan" { try Planning.shell(gpu, ProcessInfo.processInfo.environment) }
        else { try Planning.printJSON(Planning.resolve(gpu)) }
        return
    }
    if mode == "--hardware", args.count == 1 {
        guard let gpu = Hardware.detect() else {
            throw Issue("无法读取 Metal 设备。", "Cannot inspect Metal device.")
        }
        let plan = try Planning.resolve(gpu)
        let report: [String: Any] = ["device": try JSONSerialization.jsonObject(with: JSONEncoder().encode(gpu)),
                                      "mode": gpu.mode, "settings": plan.settings]
        FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject: report, options: [.sortedKeys]))
        print("")
        return
    }
    var paths = [String: URL]()
    for i in stride(from: 1, to: args.count, by: 2) {
        let key = args[i], value = args[i + 1]
        guard ["--engine", "--game", "--support", "--silvex", "--toolkit"].contains(key), paths[key] == nil, !value.isEmpty else { throw usage }
        paths[key] = URL(fileURLWithPath: value).standardizedFileURL
    }
    guard paths["--toolkit"] == nil || paths["--engine"] == nil else { throw usage }
    if mode == "--check-silvex" {
        guard paths.count == 1, let app = paths["--silvex"]?.physical else { throw usage }
        _ = try verifiedArchive(app)
        let r = try silvexRelease(app)
        print("Silvex \(r.silvex) (\(r.build)) / engine \(r.version) / archive SHA-256 OK")
        return
    }
    let tmp = fm.temporaryDirectory.physical
    let selectedRoot = paths["--support"] ?? defaultSupport
    try validate(selectedRoot, folder: true)
    let root = selectedRoot.physical
    let installed = mode == "--check" && paths["--engine"] == nil && fm.fileExists(atPath: privateEngine.path)
    let engine = paths["--engine"]?.physical ?? (installed ? privateEngine : defaultEngine)
    func requireScratch(_ url: URL) throws {
        guard url.physical.inside(tmp), url.physical.pathComponents.count > tmp.pathComponents.count,
              !url.physical.inside(defaultSupport), !url.physical.inside(defaultEngine),
              !url.physical.inside(privateEngine), !url.physical.inside(Bundle.main.bundleURL.physical)
              else { throw usage }
    }
    if mode == "--stage-runtime" || mode == "--check-inputs" {
        guard let app = paths["--silvex"]?.physical, paths["--game"] == nil else { throw usage }
        let release = try silvexRelease(app)
        let source = paths["--toolkit"].map(GraphicsSource.toolkit) ?? .installed(engine)
        if mode == "--stage-runtime" {
            guard paths["--support"] != nil else { throw usage }
            try requireScratch(root)
            try validate(root, folder: true)
            try source.withImport(app: app) { try $0.install(to: root) }
            try verifyLocal(root)
        } else {
            guard paths["--support"] == nil else { throw usage }
            try source.withImport(app: app) { _ = try $0.payload() }
        }
        print("Silvex \(release.silvex) (\(release.build)) / engine \(release.version) / V24 OK")
        return
    }
    guard let game = paths["--game"], paths["--silvex"] == nil, paths["--toolkit"] == nil else { throw usage }
    if mode == "--inspect-session" {
        guard paths.count == 3, paths["--engine"] != nil, paths["--support"] != nil,
              let gpu = Hardware.detect() else { throw usage }
        try requireScratch(root)
        try requireScratch(engine)
        try requireScratch(game)
        try verifyLocal(engine)
        let run = try Runtime(root:root, engine:engine, game:game, plan:Planning.resolve(gpu))
        try run.inspect()
        return
    }
    let run = try Runtime(root: root, engine: engine, game: game)
    if mode == "--check" {
        if engine.child(importLabel).regular { try verifyLocal(engine) } else { try checkPins(engine) }
    } else {
        guard paths["--support"] != nil else { throw usage }
        try requireScratch(root)
        guard mode == "--prepare" else { throw usage }
        if engine.child(importLabel).regular { try verifyLocal(engine) } else { try checkPins(engine) }
        let lock = try LaunchLock(root)
        try withExtendedLifetime(lock) {
            try run.install()
            try run.preservePicture()
        }
    }
    FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject: run.environment(), options: [.sortedKeys]))
    print("")
}

func dialog(_ message: String, _ detail: String, _ buttons: [String]) -> Int {
    NSApp.activate(ignoringOtherApps: true)
    let a = NSAlert()
    a.messageText = message
    a.informativeText = detail
    buttons.forEach { a.addButton(withTitle: $0) }
    return a.runModal().rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
}

func idle() throws {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
    process.arguments = ["-fi", "[w]inmac[.]exe.*--execute|[g]ame_scarlett_master[.]exe|tools/macos/[r]epro-native[.]sh"]
    process.standardOutput = FileHandle.nullDevice
    try process.run()
    process.waitUntilExit()
    guard process.terminationReason == .exit && process.terminationStatus == 1 else {
        throw Issue("请先退出其他正在运行的 Silvex 游戏，再打开 V24。", "Quit any running Silvex game before opening V24.")
    }
}


// This is a private worker. Only Silvex starts a session. Opening the worker itself
// or passing a malformed diagnostic command cannot start a game.
func hostedGame() throws -> URL {
    let app = try embeddedHost()
    var path = [CChar](repeating:0, count:4096)
    let env = ProcessInfo.processInfo.environment
    guard proc_pidpath(getppid(), &path, UInt32(path.count)) > 0,
          String(cString:path) == app.child("Contents/MacOS/Silvex").path,
          let raw = env["SILVEX_GAME_FILE"], raw.hasPrefix("/"),
          let game = locateGame(URL(fileURLWithPath:raw)),
          game.child(titleExe).physical.path == URL(fileURLWithPath:raw).physical.path else { throw missingGame }
    let exe = game.child(titleExe)
    let info = try fm.attributesOfItem(atPath:exe.path)
    guard let inode = info[.systemFileNumber] as? NSNumber, let size = info[.size] as? NSNumber,
          let when = try exe.resourceValues(forKeys:[.contentModificationDateKey]).contentModificationDate,
          env["SILVEX_FILE_ID"] == "\(inode):\(size):\(when.timeIntervalSince1970.bitPattern)" else {
        throw Issue("游戏文件已改变。请重新选择。", "The game file changed. Select it again in Silvex.")
    }
    return game
}

func hostPlan() throws -> SessionPlan {
    _ = try hostedGame()
    _ = try verifiedArchive(embeddedHost())
    return try Planning.resolve(checkComputer())
}

func checkRoute() throws {
    let plan = try hostPlan()
    let standard = try Bundle(url: embeddedHost())?.bundleIdentifier == silvexIdentifier
    let saves = supportBase.child(standard ? "Silvex/Saves" : "Silvex-V24-Fork/session/Saves")
    guard Runtime.sessionRoot(for: defaultSupport).child("Saves").path == saves.path else {
        throw Issue("存档目录与应用不匹配。", "The save directory does not match the host application.")
    }
    guard let resources = Bundle.main.resourceURL else { throw CocoaError(.fileNoSuchFile) }
    let hashes = try JSONDecoder().decode(Profile.self, from: Data(contentsOf:resources.child("manifest.json")))
    guard Set(hashes.keys) == Set(runtimeFiles + ["profile.json"]) else { throw CocoaError(.fileReadCorruptFile) }
    let profile = try JSONDecoder().decode(Profile.self, from: checked(resources.child("profile.json"), hashes["profile.json"]!))
    guard profile.count == 92, profile["WINMAC_FRAME_RATE"] == "24", profile["WINMAC_METALFX_FG"] == "0",
          profile["WINMAC_RENDER_SIZE"] == "1920x1080" else { throw CocoaError(.fileReadCorruptFile) }
    for name in appLibraries {
        _ = try checked(Bundle.main.bundleURL.child("Contents/Frameworks").child((name as NSString).lastPathComponent), hashes[name]!)
    }
    try Planning.printJSON(plan)
    print("Play route OK · Silvex 2.4.1 (41) · 1.3-20 · Metal · 1080p / 24 FPS target")
}

func hostedPlay() throws -> Int32 {
    let game = try hostedGame()
    let options = ProcessInfo.processInfo.environment
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    guard let expected = options["SILVEX_SESSION_PLAN"] else { throw Planning.changed }
    let original = try JSONDecoder().decode(SessionPlan.self, from:Data(expected.utf8))
    let gpu = try checkComputer()
    let plan = try Planning.resolve(gpu)
    try Planning.check(original, plan)
    try idle()
    let lock = try LaunchLock(defaultSupport)
    return try withExtendedLifetime(lock) {
        if gpu.memoryGiB < 16 {
            let ok = dialog(tr("可用内存较少", "Limited memory"),
                            tr("这台 Mac 的内存不足 16 GB，游戏可能卡顿或退出。","This Mac has less than 16 GB. The game may stutter or exit."),
                            [tr("继续", "Continue"), tr("取消", "Cancel")])
            if ok != 0 { return 0 }
        }
        guard let engine = try prepareEngine(force:false) else { return 0 }
        try Planning.recheck(plan)
        _ = try hostedGame()
        let run = try Runtime(root:defaultSupport, engine:engine, game:game, plan:plan, options:options)
        try run.install()
        try run.preservePicture(resetCounter:true)
        try run.applyControllerMap(options["SILVEX_BUTTONS"] ?? "ABXYLR")
        let cacheName = defaultSupport.child("active-metal-cache.txt")
        try validate(cacheName, folder:false)
        try Data(run.metalCache.lastPathComponent.utf8).write(to:cacheName, options:.atomic)
        try run.recheck()
        try initializeWine(run)
        guard try run.prepareForPlay(showWindow:true, force:false) else { return 0 }
        try idle()
        _ = try hostedGame()
        // Keep Silvex's live samples, log and Stop button on the original session pipe.
        try run.recheck()
        let gameTask = try run.process(FileHandle.standardOutput)
        print("Metal · \(gpu.label) · 1920 × 1080 · 24 FPS")
        fflush(stdout)
        try gameTask.run()
        gameTask.waitUntilExit()
        return gameTask.terminationReason == .exit ? gameTask.terminationStatus : 1
    }
}

umask(0o077)
let arguments = Array(CommandLine.arguments.dropFirst())
do {
    if arguments == ["--host-plan"] { try Planning.printJSON(hostPlan()) }
    else if arguments == ["--silvex-check"] { try checkRoute() }
    else if arguments == ["--silvex-session"] { exit(try hostedPlay()) }
    else { try offline(arguments) }
} catch {
    FileHandle.standardError.write(Data(("Error: " + error.localizedDescription + "\n").utf8))
    exit(1)
}
