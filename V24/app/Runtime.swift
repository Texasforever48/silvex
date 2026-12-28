// SPDX-License-Identifier: GPL-3.0-or-later
// V24 Metal for Silvex 2.4.1, 2026-12-28. The two bridges are loaded from the private
// metal tree next to the matching Silvex engine helpers.
import Foundation
import CryptoKit

let fm = FileManager.default
let home = fm.homeDirectoryForCurrentUser
let supportBase = home.appendingPathComponent("Library/Application Support").physical
let defaultSupport = supportBase.child(usesStandardLibrary ? "Silvex" : "Silvex-V24-Fork")
// Each release owns its immutable engine and Wine prefix. Keep older builds intact.
let privateEngine = supportBase.child(usesStandardLibrary ? "Silvex-SeriesX-Runtime-1.3-20" : "Silvex-V24-Runtime-1.3-20")
// Silvex 2.4.1's engine.zsh still uses this directory. Never run or update it.
// A matching installation is optional when importing from the Apple toolkit.
let defaultEngine = supportBase.appendingPathComponent("Silvex/Engines/WinMac-1.3")
let titleExe = "game_scarlett_master.exe"
let isChinese = Locale.preferredLanguages.first?.hasPrefix("zh") == true
func tr(_ zh: String, _ en: String) -> String { isChinese ? zh : en }

struct Issue: LocalizedError {
    let message: String
    init(_ zh: String, _ en: String) { message = tr(zh, en) }
    var errorDescription: String? { message }
}

typealias Profile = [String: String]
extension URL {
    func child(_ name: String) -> URL { appendingPathComponent(name) }
    // Foundation can spell the same directory as /var or /private/var depending
    // on whether the final component exists. Keep Wine and POSIX paths identical.
    var physical: URL {
        if let resolved = realpath(path, nil) {
            defer { free(resolved) }
            return URL(fileURLWithPath: String(cString: resolved))
        }
        let parent = deletingLastPathComponent()
        return parent.path == path ? self : parent.physical.child(lastPathComponent)
    }
    var regular: Bool {
        (try? resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
    }
    func inside(_ parent: URL) -> Bool { pathComponents.starts(with: parent.pathComponents) }
    var wine: String { "Z:" + path.replacingOccurrences(of: "/", with: "\\") }
}
func relativePath(_ destination: URL, from origin: URL) -> String {
    let src = origin.pathComponents, dst = destination.pathComponents
    let same = zip(src, dst).prefix(while: { $0 == $1 }).count
    return (Array(repeating: "..", count: src.count - same) + dst.dropFirst(same)).joined(separator: "/")
}
func checked(_ file: URL, _ hash: String) throws -> Data {
    guard file.regular, file.physical.path == file.path else {
        throw Issue("缺少文件或路径被重定向\n\(file.path)", "Missing or redirected file\n\(file.path)")
    }
    let data = try Data(contentsOf: file)
    let actual = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    guard hash == actual else {
        throw Issue("文件版本不匹配。请核对 V24 Metal 和 Silvex 2.4.1。\n\(file.path)",
                    "File mismatch. Check V24 Metal and Silvex 2.4.1.\n\(file.path)")
    }
    return data
}

// A missing path is fine. A symlink (including a broken one) or a shared
// mutable file in the launcher-managed tree is not.
func validate(_ url: URL, folder: Bool) throws {
    var st = stat()
    if lstat(url.path, &st) == -1, errno == ENOENT { return }
    let type = st.st_mode & S_IFMT
    guard (folder ? type == S_IFDIR : (type == S_IFREG && st.st_nlink == 1)) else {
        throw Issue("无法使用此路径，请检查链接或文件类型。\n\(url.path)",
                    "Check links and file types at \(url.path).")
    }
}

func locateGame(_ selected: URL) -> URL? {
    var base = selected.physical
    if base.lastPathComponent.lowercased() == titleExe && base.regular { base.deleteLastPathComponent() }
    for folder in [base, base.child("Game").physical] {
        if [titleExe, "shaders.rpf", "appdata0.rpf"].allSatisfy({ folder.child($0).regular })
            && ["MicrosoftGame.Config", "MicrosoftGame.config"].contains(where: { folder.child($0).regular }) {
            return folder
        }
    }
    return nil
}

let missingGame = Issue("请选择含有游戏主程序、appdata0.rpf、shaders.rpf 和 MicrosoftGame.Config 的 Game 文件夹，或它的上一级目录。",
                        "Choose Game or its parent. The game executable, appdata0.rpf, shaders.rpf and MicrosoftGame.Config are required.")

func verifyEngine(_ engine: URL) throws {
    _ = try engineRelease(engine)
    guard [".silvex-ready",importLabel].map({ engine.child($0) }).contains(where: {
        $0.regular && $0.physical.path == $0.path
    }) else {
        throw Issue("请使用已就绪的 Silvex 2.4.1 引擎，或从 Apple 工具包导入。",
                    "Use an initialized Silvex 2.4.1 engine or import from the Apple toolkit.")
    }
    for name in ["tools/macos/repro-native.sh", "tools/macos/play-main-mac.sh",
                 "tools/macos/winmac.sh", "tools/macos/prewarm-metal.sh", "target/release/winmac", "tools/macos/rays.sh", "tools/macos/game-app.sh",
                 "tools/macos/native-bridge.sh", "tools/macos/sets/16gb.txt", "target/metal/gpu-family",
                 "target/x86_64-pc-windows-gnullvm/release/winmac.exe", "target/wine-cx/bin/wine",
                 "target/wine-cx/bin/wineserver", "target/wine-cx/lib/wine/x86_64-unix/ntdll.so",
                 "target/dxc-d3dmetal", "target/wine-cx/lib/external/libd3dshared.dylib",
                 "target/wine-cx/lib/external/D3DMetal.framework/Versions/A/D3DMetal",
                 "target/wine-cx/lib/external/D3DMetal.framework/Versions/A/Resources/libdxcompiler.dylib",
                 "target/wine-cx/lib/external/D3DMetal.framework/Versions/A/Resources/libmetalirconverter.dylib"] {
        let file = engine.child(name)
        guard file.regular && file.physical.path == file.path && (!(name == "tools/macos/winmac.sh" || name == "target/release/winmac" ||
               name.hasSuffix("/wine") || name.hasSuffix("/wineserver") || name.hasSuffix("/play-main-mac.sh") || name.hasSuffix("/dxc-d3dmetal") || name.hasSuffix("/gpu-family"))
              || fm.isExecutableFile(atPath: file.path)) else {
            throw Issue("请在 Silvex 完成引擎和图形组件安装。缺少可用的 \(name)",
                        "Finish engine and graphics setup in Silvex. Missing or unusable \(name)")
        }
    }
}

struct Paths: Codable {
    let engine: String
    let game: String
    static func load(_ root: URL) -> Paths? {
        let file = root.child("paths.json")
        guard (try? validate(root, folder: true)) != nil, (try? validate(file, folder: false)) != nil,
              let data = try? Data(contentsOf: file), let p = try? JSONDecoder().decode(Self.self, from: data),
              p.engine.hasPrefix("/"), p.game.hasPrefix("/") else { return nil }
        return p
    }
}

let wineBridge = "x86_64-unix/winmac_metal.so"
let nativeBridge = "arm64-unix/winmac_metal.dylib"
let appLibraries = [wineBridge, nativeBridge]
let helpers = ["gpu-family", "winmac-family.h", "x86_64-unix/dualsense-volume",
               "x86_64-unix/winmac-msc-worker", "x86_64-windows/winmac_metal.dll"]
let runtimeFiles = appLibraries + helpers
struct Runtime {
    let root, engine, game: URL
    let hashes: Profile
    // Only the installed standard host uses the standard saves. Disposable
    // inspections and the side-by-side build have their own session subtree.
    static func sessionRoot(for support: URL) -> URL {
        if usesStandardLibrary && support.path == defaultSupport.path { return support }
        return support.child("session")
    }
    var session: URL { Self.sessionRoot(for: root) }
    private var folders: [String] {
        let shared = session.path == root.path
        var paths = ["Logs", "Backups", "metal", "metal/arm64-unix", "metal/x86_64-unix", "metal/x86_64-windows"]
        if !shared { paths.append("session") }
        let children = ["Saves", "Saves/7952987A", "Saves/7952987A/saves",
                        "Saves/7952987A/storage", "Saves/7952987A/temp",
                        cache.lastPathComponent, metalCache.lastPathComponent]
        return paths + children.map { shared ? $0 : "session/" + $0 }
    }
    var stage: URL { root.child("metal") }
    var settings: URL { session.child("Saves/7952987A/settings.ini") }
    let profile: Profile
    let plan: SessionPlan?
    let options: Profile
    let cacheID: String
    // Runtime budgets and telemetry never change shader or pipeline contents.
    static func variant(_ plan: SessionPlan, _ hashes: Profile, _ release: String) throws -> String {
        let runtimeOnly: Set<String> = ["WINMAC_LOG","WINMAC_METAL_FPS_OVERLAY","WINMAC_NATIVE_SIZE_LOG",
            "WINMAC_METAL_GOVERNOR","WINMAC_METAL_BUF_HEAP_MB","WINMAC_KEPT_MIPS_MB",
            "WINMAC_DSTORAGE_MEMCACHE_MB","WINMAC_METAL_RT_POSITIONS_MB","WINMAC_COMPUTE_BUDGET_MS",
            "WINMAC_GRAPHICS_BUDGET_MS","WINMAC_METAL_COMPILER_JOBS","WINMAC_PREWARM_JOBS","WINMAC_MSC_WORKERS"]
        var fields = plan.settings.filter { !runtimeOnly.contains($0.key) }
        fields["device"] = plan.hardware.name
        fields["family"] = String(plan.hardware.family)
        fields["os"] = String(plan.hardware.osMajor)
        fields["engine"] = release
        for name in appLibraries { fields[name] = hashes[name] }
        let bytes = try JSONSerialization.data(withJSONObject:fields, options:[.sortedKeys])
        return "-" + SHA256.hash(data:bytes).prefix(8).map { String(format:"%02x", $0) }.joined()
    }
    var cache: URL { session.child("Cache" + cacheID) }
    var metalCache: URL { session.child("MetalCache" + cacheID) }

    init(root: URL, engine: URL, game: URL, plan: SessionPlan? = nil, options: Profile = [:]) throws {
        self.plan = plan
        self.options = options
        self.root = root
        self.engine = engine.physical
        guard let found = locateGame(game) else { throw missingGame }
        self.game = found
        try verifyEngine(self.engine)
        for dir in [root, self.engine, found] where dir.path.rangeOfCharacter(from: CharacterSet(charactersIn: "\\:\n\r")) != nil {
            throw Issue("Wine 不支持此路径。\n\(dir.path)", "Wine cannot map this path.\n\(dir.path)")
        }
        for path in [self.engine, found] where root.inside(path) || path.inside(root) {
            throw Issue("V24 数据目录必须与游戏和引擎分开。", "Keep V24 data separate from the game and engine.")
        }
        guard let resources = Bundle.main.resourceURL else { throw CocoaError(.fileNoSuchFile) }
        hashes = try JSONDecoder().decode(Profile.self, from: Data(contentsOf: resources.child("manifest.json")))
        guard Set(hashes.keys) == Set(runtimeFiles + ["profile.json"]) else {
            throw Issue("请重新下载完整的 V24。", "Download a fresh copy of V24.")
        }
        let base = try JSONDecoder().decode(Profile.self, from: checked(resources.child("profile.json"), hashes["profile.json"]!))
        guard base.count == 92, base["WINMAC_FRAME_RATE"] == "24", base["WINMAC_FRAME_HZ"] == "24",
              base["WINMAC_RENDER_SIZE"] == "1920x1080" else {
            throw Issue("V24 预设不完整。", "The V24 preset is incomplete.")
        }
        guard base == (try Planning.base()) else { throw CocoaError(.fileReadCorruptFile) }
        profile = plan?.settings ?? base
        if let plan {
            cacheID = try Self.variant(plan, hashes, engineRelease(self.engine).archive)
        } else {
            cacheID = "" // --check and --prepare retain their base-resource contract.
        }
        try validateTree()
        for name in runtimeFiles { _ = try checked(source(name), hashes[name]!) }
    }

    func source(_ name: String) -> URL {
        if appLibraries.contains(name) {
            return Bundle.main.bundleURL.child("Contents/Frameworks").child((name as NSString).lastPathComponent)
        }
        return engine.child("target/metal").child(name)
    }

    func validateTree() throws {
        try validate(root, folder: true)
        for name in folders {
            try validate(root.child(name), folder: true)
        }
        for name in ["pipelines", "shader-containers", "images", "shaders"] {
            try validate(cache.child(name), folder: true)
        }
        for file in [root.child("launch.lock"), root.child("paths.json"), session.child("Saves/controls.ini"), settings] {
            try validate(file, folder: false)
        }
        for name in runtimeFiles { try validate(stage.child(name), folder: false) }
        // native-bridge.sh would replace the validated dylib with an unverified
        // third copy if this optional, unsupported architecture were present.
        let other = stage.child("aarch64-unix")
        var st = stat()
        guard lstat(other.path, &st) == -1, errno == ENOENT else {
            throw Issue("V24 的 Metal 目录中有意外的桥接文件。", "Unexpected bridge in the V24 Metal directory.")
        }
    }

    func environment() -> Profile {
        var e = profile
        let saves = session.child("Saves")
        e["BRIDGE_DIR"] = relativePath(stage, from: engine.child("target"))
        e["WINMAC_METAL_DLL"] = stage.child("x86_64-windows/winmac_metal.dll").wine
        e["WINMAC_METAL_DYLIB"] = stage.child("arm64-unix/winmac_metal.dylib").path
        e["WINMAC_GAME_DIR"] = game.wine
        e["WINMAC_DATA_DIR"] = saves.wine
        e["WINMAC_CONTROLS_FILE"] = saves.child("controls.ini").wine
        e["WINMAC_SUPPORT_DIR"] = session.path
        e["WINMAC_CACHE_DIR"] = cache.path
        e["WINMAC_METAL_CACHE"] = metalCache.path
        return e
    }

    func install() throws {
        try validateTree()
        for folder in folders {
            try fm.createDirectory(at: root.child(folder), withIntermediateDirectories: true)
        }
        for name in runtimeFiles {
            let target = stage.child(name)
            if (try? checked(target, hashes[name]!)) == nil {
                let bytes = try checked(source(name), hashes[name]!)
                try validate(target, folder: false)
                try bytes.write(to: target, options: .atomic)
            }
            _ = try checked(target, hashes[name]!)
            if name != "winmac-family.h" && !fm.isExecutableFile(atPath: target.path) {
                try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: target.path)
            }
        }
        // Silvex checks the two mtimes before choosing the native shader compiler.
        // Repairing only the Wine twin must not accidentally force a Wine warmup.
        // Both files above were independently checked against the app's manifest.
        let native = stage.child(nativeBridge), wine = stage.child(wineBridge)
        var x = stat(), arm = stat()
        guard lstat(wine.path, &x) == 0, lstat(native.path, &arm) == 0 else {
            throw CocoaError(.fileReadUnknown)
        }
        let m = x.st_mtimespec, n = arm.st_mtimespec
        if m.tv_sec > n.tv_sec || (m.tv_sec == n.tv_sec && m.tv_nsec > n.tv_nsec) {
            let times = [arm.st_atimespec, m]
            guard utimensat(AT_FDCWD, native.path, times, AT_SYMLINK_NOFOLLOW) == 0 else {
                throw Issue("无法同步原生 Metal 桥。", "Could not synchronize the native Metal bridge.")
            }
        }
        let paths = Paths(engine: engine.path, game: game.path)
        try JSONEncoder().encode(paths).write(to: root.child("paths.json"), options: .atomic)
    }
}

final class LaunchLock {
    let fd: Int32
    init(_ root: URL) throws {
        try validate(root, folder: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        try validate(root.child("launch.lock"), folder: false)
        fd = open(root.child("launch.lock").path, O_WRONLY | O_NOFOLLOW | O_CREAT | O_NONBLOCK | O_EXLOCK | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw Issue("V24 已在运行或目录不可写。", "V24 is running or the folder is not writable.") }
    }
    deinit { close(fd) }
}

// Preserve controller and input preferences. Restore V24 picture defaults only
// if the in-game settings menu explicitly saved a conflicting override.
func sanitized(_ input: String, resetCounter: Bool = false) -> String {
    var picture = false
    let keys: Set<String> = ["upscaler","frame_generation","frame_generation_cleanup",
        "frame_generation_multiplier","present_filter","frame_rate","vignette","dark_edges",
        "depth_of_field","heat_haze","motion_blur","motion_blur_limit","motion_blur_scale"]
    return input.components(separatedBy: "\n").map { line in
        let text = line.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if text.hasPrefix("[") { picture = text == "[picture]" }
        if picture, let eq = text.firstIndex(of: "=") {
            let key = text[..<eq].trimmingCharacters(in: .whitespaces)
            if (keys.contains(key) || (resetCounter && key == "frame_counter")) &&
                text[text.index(after:eq)...].trimmingCharacters(in: .whitespaces) != "default" {
                return key + " = default" + (line.hasSuffix("\r") ? "\r" : "")
            }
        }
        return line
    }.joined(separator:"\n")
}

extension Runtime {
    func preservePicture(resetCounter: Bool = false) throws {
        try validateTree()
        guard fm.fileExists(atPath: settings.path) else { return }
        let before = try String(contentsOf: settings, encoding: .utf8)
        let after = sanitized(before, resetCounter: resetCounter)
        if before != after {
            let backup = root.child("Backups").child(UUID().uuidString + "-settings.ini")
            try fm.copyItem(at: settings, to: backup)
            try after.write(to: settings, atomically: true, encoding: .utf8)
        }
    }
}

extension Runtime {
    // Only the marked block belongs to Silvex. Keep any F10 bindings and
    // comments outside it, including their original line endings.
    func applyControllerMap(_ mapping: String) throws {
        let base = Array("ABXYLR")
        let buttons = mapping.utf8.sorted() == "ABXYLR".utf8.sorted() ? Array(mapping) : base
        let file = session.child("Saves/controls.ini")
        try validateTree()
        let exists = fm.fileExists(atPath: file.path)
        guard exists || buttons != base else { return }
        let before = exists ? try String(contentsOf: file, encoding: .utf8) : ""
        let begin = "; Silvex buttons", end = "; Silvex buttons end"
        var after = "", cursor = before.startIndex
        var start: String.Index?
        before.enumerateSubstrings(in: before.startIndex..<before.endIndex, options: .byLines) { line, _, whole, _ in
            if line == begin { start = whole.lowerBound }
            if line == end, let first = start {
                after += before[cursor..<first]
                cursor = whole.upperBound
                start = nil
            }
        }
        after += before[cursor...]
        if buttons != base {
            let newline = before.contains("\r\n") ? "\r\n" : "\n"
            if let last = after.last, !last.isNewline { after += newline }
            after += begin + newline
            // Silvex indexes by game action. The engine indexes by physical button.
            let names = ["a", "b", "x", "y", "lb", "rb"]
            for (action, physical) in buttons.enumerated() {
                guard let index = base.firstIndex(of: physical) else { continue }
                after += "pad_\(names[index]) = \(names[action].uppercased())" + newline
            }
            after += end + newline
        }
        if before != after {
            try validate(file, folder: false)
            try after.write(to: file, atomically: true, encoding: .utf8)
        }
    }

    // Start with the game's prepared environment. Never inherit arbitrary
    // host variables, and keep these per-play choices out of the shader key.
    func applyHostOptions(to process: Process, options: [String: String]) throws {
        guard var env = process.environment else {
            throw Issue("缺少游戏启动环境。", "The game environment is missing.")
        }
        for key in ["WINMAC_MOUSE_PAD", "WINMAC_STEER_RAMP", "WINMAC_HOST_PADS",
                    "WINMAC_PAD_REARM", "WINMAC_PAD_RUMBLE", "WINMAC_METAL_FPS_OVERLAY"] {
            if let value = options[key], value == "0" || value == "1" { env[key] = value }
        }
        for (key, range) in [("WINMAC_MOUSE_SENS", 0.25...3.0), ("WINMAC_STICK_DEADZONE", 0.0...0.4)] {
            if let raw = options[key], let value = Double(raw), range.contains(value) {
                env[key] = String(value)
            }
        }
        if let prompts = options["WINMAC_PROMPTS"], ["auto", "xbox", "playstation", "keyboard"].contains(prompts) {
            env["WINMAC_PROMPTS"] = prompts
        }
        env["SDL_GAMECONTROLLER_ALLOW_STEAM_VIRTUAL_GAMEPAD"] = "1"
        env["WINMAC_ESC_MOUSE"] = "1"
        env["WINMAC_ONE_PAD"] = "1"
        env["WINMAC_KEYS"] = "" // Disable play-main-mac.sh's automatic Enter presses.
        let fullscreen = options["SILVEX_FULLSCREEN"] == "1"
        env["SILVEX_GAME_MODE"] = fullscreen ? "1" : "0"
        env["WINMAC_DISPLAY_GUARD"] = fullscreen ? "0" : "1"
        env["WINMAC_MOTION_BLUR"] = options["SILVEX_MOTION_BLUR"] == "1" ? "1" : "0"
        if options["SILVEX_METAL_HUD"] == "1" {
            env["MTL_HUD_ENABLED"] = "1"
            env["WINMAC_METAL_FPS_OVERLAY"] = "0"
        }
        try validate(root, folder: true)
        if options["SILVEX_PICTURE"] == "1" {
            let scene = root.child("Last scene.jpg")
            try validate(scene, folder: false)
            env["SILVEX_PICTURE"] = scene.path
        }
        if let path = options["SILVEX_MODS"], !path.isEmpty {
            let mods = root.child("Mods"), active = mods.child("On")
            try validate(mods, folder: true)
            try validate(active, folder: true)
            guard path == active.path, fm.fileExists(atPath: active.path) else {
                throw Issue("请在 Silvex 检查已启用的模组目录。", "Check the enabled mods folder in Silvex.")
            }
            env["WINMAC_MODS_DIR"] = active.wine
            // Silvex reads the loader's log entries to report each plugin's status.
            env["WINMAC_LOG"] = (env["WINMAC_LOG"] ?? "warn") + ",winmac::mods=info"
        }
        process.environment = env
    }
}
