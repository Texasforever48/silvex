// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import CryptoKit

// The parent carries a decision across setup. Its environment never supplies the
// settings used by the engine. Recompute from signed inputs and reject drift.
enum Planning {
    static let changed = Issue("硬件状态已改变，准备已暂停。请稍后再点播放。",
                               "Hardware conditions changed. Preparation paused. Click Play again when ready.")
    static func base() throws -> Profile {
        guard let dir = Bundle.main.resourceURL else { throw CocoaError(.fileNoSuchFile) }
        let hashes = try JSONDecoder().decode(Profile.self, from: checked(dir.child("manifest.json"), builtManifest))
        guard Set(hashes.keys) == Set(runtimeFiles + ["profile.json"]),
              hashes["profile.json"] == "99ab69443814ad9b0131d946fe0dbe6d230193ea154f338b8765f3779ba79292"
        else { throw CocoaError(.fileReadCorruptFile) }
        _ = try EngineRelease.stable.get()
        for name in appLibraries {
            let path = Bundle.main.bundleURL.child("Contents/Frameworks").child((name as NSString).lastPathComponent)
            _ = try checked(path, hashes[name]!)
        }
        let base = try JSONDecoder().decode(Profile.self, from: checked(dir.child("profile.json"), hashes["profile.json"]!))
        guard base.count == 92, base["WINMAC_CONSOLE"] == "series-x" else { throw CocoaError(.fileReadCorruptFile) }
        return base
    }

    static func resolve(_ hardware: Hardware, manual: Profile = [:],
                        optimized: Bool = BridgeMode.optimized) throws -> SessionPlan {
        let decision = hardware.plan(try base(), manual: manual, optimized: optimized)
        if let reason = decision.blocked { throw Issue(reason, reason) }
        guard decision.settings["WINMAC_CONSOLE"] == "series-x" else { throw CocoaError(.fileReadCorruptFile) }
        return decision
    }

    static func check(_ first: SessionPlan, _ next: SessionPlan) throws {
        guard first.hardware.name == next.hardware.name, first.hardware.family == next.hardware.family,
              first.optimized == next.optimized, first.settings == next.settings,
              first.prewarmJobs == next.prewarmJobs, next.blocked == nil else { throw changed }
    }

    static func recheck(_ first: SessionPlan) throws {
        guard let device = Hardware.detect() else { throw changed }
        try check(first, resolve(device, manual: first.manual))
    }

    static func printJSON<T: Encodable>(_ value: T) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        print(String(decoding: try encoder.encode(value), as: UTF8.self))
    }

    // Manual profiles still own the user's graphics preferences. Relay only
    // decisions that the stock script consumes, never executable shell syntax.
    static func shell(_ gpu: Hardware, _ options: Profile) throws {
        var manual = ["RAYS":options["SILVEX_RAYS"] == "1" ? "1" : "0"]
        if let fg = options["SILVEX_FG"], ["1","0"].contains(fg) { manual["WINMAC_METALFX_FG"] = fg }
        // Play Silvex.command loads the engine's stock libraries. Only the
        // automatic worker stages the matching pair of optimized libraries.
        let plan = try resolve(gpu, manual: manual, optimized: false)
        var env = plan.settings
        env["SILVEX_FANLESS"] = gpu.cooling == .fanless ? "1" : "0"
        env["WINMAC_MTL4_FX"] = env["WINMAC_MTL4_FX"] ?? (gpu.fx4 && env["WINMAC_METAL4_CMD"] == "1" ? "1" : "0")
        env["WINMAC_PREWARM_JOBS"] = String(plan.prewarmJobs)
        let required = ["WINMAC_PREWARM_JOBS","WINMAC_CONSOLE","RAYS","WINMAC_METAL4_CMD","WINMAC_MTL4_FX","WINMAC_FIDELITYFX_METALFX",
                        "WINMAC_SET","WINMAC_METAL_RT_POSITIONS_MB","SILVEX_FANLESS"]
        let optional = ["WINMAC_KEPT_MIPS_MB","WINMAC_METAL_RT_TOP_REFIT","WINMAC_NATIVE_ATOMICS",
                        "WINMAC_METAL_GOVERNOR","WINMAC_METAL_BUF_HEAP_MB","WINMAC_DSTORAGE_MEMCACHE_MB",
                        "WINMAC_METAL_RT_OVERLAP","WINMAC_METAL_RT_FAST_TRACE","WINMAC_SPILL_SHADERS",
                        "WINMAC_GRAPHICS_BUDGET_MS","WINMAC_COMPUTE_BUDGET_MS"]
        let keys = required + optional.filter { env[$0] != nil }
        for key in keys { print(key + "=" + (env[key] ?? "")) }
        if (!gpu.canInterpolate || (manual["WINMAC_METALFX_FG"] == "1" && env["WINMAC_METALFX_FG"] != "1")) {
            print("WINMAC_METALFX_FG=0")
        }
        for reason in plan.reasons { FileHandle.standardError.write(Data((reason + "\n").utf8)) }
    }
}

extension Runtime {
    func recheck() throws {
        guard let plan else { throw Planning.changed }
        try Planning.recheck(plan)
    }

    // Capture the production process descriptors. Never spawn them in this mode.
    func inspect() throws {
        guard let plan else { throw Planning.changed }
        var stages: [String:Profile] = [:]
        var arguments: [String:[String]] = [:]
        for stage in Stage.allCases.map(Optional.some) + [nil] {
            let name = stage?.rawValue ?? "play"
            let p = try process(FileHandle.nullDevice, preparing:stage)
            guard p.executableURL?.path == "/bin/bash", let env = p.environment,
                  env["WINMAC_CONSOLE"] == "series-x", !p.isRunning else { throw Planning.changed }
            arguments[name] = p.arguments
            stages[name] = env.filter { $0.key.hasPrefix("WINMAC_") || ["BRIDGE_DIR","RAYS","SILVEX_GAME_MODE"].contains($0.key) }
        }
        let key = try cacheKey()
        let hit = try Stage.allCases.allSatisfy { stage in
            let stamp = cache.child("v24-" + stage.rawValue + ".stamp")
            try validate(stamp, folder:false)
            return (try? Data(contentsOf:stamp)) == key && evidence(stage)
        }
        struct Report: Encodable {
            let plan: SessionPlan
            let stages: [String:Profile]
            let arguments: [String:[String]]
            let key: Data
            let hit: Bool
        }
        try Planning.printJSON(Report(plan:plan, stages:stages, arguments:arguments, key:key, hit:hit))
    }
}
