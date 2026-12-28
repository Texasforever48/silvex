// SPDX-License-Identifier: GPL-3.0-or-later
// Synthetic session plans only. No device, game, or renderer is opened.
import CryptoKit
import Foundation

private typealias Settings = [String: String]
private let absent = "<unset>"
private let optimized = BridgeMode.optimized

// A fixture declares its own expected path. The ordinary path retains
// hardware RT and the full geometry pool without Apple10 batching.
private enum Workload { case noRT, ordinary, full }
private struct Target {
    let workload: Workload
    var limited = false
    var queue = true
    var unified = true
    var fx = "temporal"
    var fx4 = true
    var blocked = false
    var jobs = 2

    func settings(os: Int, family: Int) -> Settings {
        let rays = workload != .noRT
        let heavy = optimized && workload == .full
        let temporal = fx == "temporal"
        let metal4FX = queue && temporal && fx4
        let batch = heavy ? "1" : "0"
        return [
            "WINMAC_CONSOLE": "series-x",
            "WINMAC_RENDER_SIZE": "1920x1080", "WINMAC_OUTPUT": "1920x1080",
            "WINMAC_FRAME_RATE": "24", "WINMAC_FRAME_HZ": "24", "WINMAC_METALFX_FG": "0", "WINMAC_FSR4": "0",
            "WINMAC_MATERIAL_AF": "8", "WINMAC_DRAW_SCALE": "0.55", "WINMAC_POM_QUALITY": "2",
            "WINMAC_METAL4_CMD": queue ? "1" : "0", "WINMAC_MTL4_QUEUE_RECOVERY": queue ? "1" : "0",
            "WINMAC_MTL4_PRESENT_WHEN_DONE": queue ? "1" : "0",
            "WINMAC_METAL_MTL4_COMPILER": !queue || os == 26 ? "0" : absent,
            "WINMAC_NATIVE_ATOMICS": queue && family >= 10 ? absent : "0",
            "WINMAC_FIDELITYFX_METALFX": fx, "WINMAC_UPSCALER": fx == "0" ? "own" : "metalfx",
            "WINMAC_METALFX_PREWARM": temporal ? "1920x1080,1920x1080" : absent,
            "WINMAC_MTL4_FX": metal4FX ? absent : "0",
            "WINMAC_NATIVE_AA": optimized && metal4FX ? "1" : "0",
            "WINMAC_METAL_NATIVE_LOD_BIAS": queue && family >= 10 ? absent : "0",
            "WINMAC_CPU_BATCH": optimized && unified && queue ? "1" : "0",
            "WINMAC_NATIVE_RT_BATCH": batch, "WINMAC_RT_PACK": batch, "WINMAC_RT_FLOAT3": batch,
            // In the optimized bridge an unset SHORT_STREAM enables the path.
            "WINMAC_SHORT_STREAM": heavy ? absent : "0", "WINMAC_DRAW_RUNS": heavy ? absent : "0",
            "WINMAC_POSITION_FIT": heavy ? absent : (optimized ? "1" : "0"),
            "WINMAC_METAL_BOUNDS": heavy ? absent : "1",
            "WINMAC_METAL_IR_YIELD": heavy ? absent : (family >= 9 ? "1" : "0"),
            "WINMAC_MTL4_CLAMP_BARRIER": heavy ? "0" : "1",
            "WINMAC_WAIT_FOR_CULL": family == 9 ? "1" : absent,
            "RAYS": rays ? "1" : "0", "WINMAC_RAY_QUERIES": rays ? "1" : "0",
            "WINMAC_AMBIENT": rays ? "" : "estimate", "WINMAC_ALPHA_LIGHT": rays ? "" : "0",
            "WINMAC_RAY_SKIP": rays ? "0" : "activate,shadow", "WINMAC_METAL_RT": rays ? "only" : absent,
            "WINMAC_METAL_RT_ORDERED": rays ? "1" : absent,
            "WINMAC_METAL_RT_POSITIONS_MB": rays ? "512" : absent,
            "WINMAC_METAL_RT_OVERLAP": heavy ? "1" : (rays ? "0" : absent),
            "WINMAC_METAL_RT_FAST_TRACE": heavy ? "2" : (rays ? "0" : absent),
            "WINMAC_METAL_RT_TOP_REFIT": heavy ? "12" : (rays ? "0" : absent),
            "WINMAC_SET": limited ? "16gb" : absent, "WINMAC_KEPT_MIPS_MB": limited ? "320" : absent,
            "WINMAC_METAL_GOVERNOR": limited ? "1" : absent, "WINMAC_METAL_BUF_HEAP_MB": limited ? "64" : absent,
            "WINMAC_DSTORAGE_MEMCACHE_MB": limited ? "256" : absent, "WINMAC_SPILL_SHADERS": limited ? "1" : absent,
            "WINMAC_GRAPHICS_BUDGET_MS": limited ? "500" : absent, "WINMAC_COMPUTE_BUDGET_MS": limited ? "500" : absent
        ]
    }
}

private struct Sample: Encodable {
    let hardware: Hardware
    let chip: Hardware.Chip
    let cooling: Hardware.Cooling
    let why: String
    let expected: Settings
    let expectBlocked: Bool
    let expectPrewarmJobs: Int
    let fastBatchEligible: Bool
    let prewarmJobs: Int
    let settings: Settings
    let reasons: [String]
    let blocked: String?
    let failures: [String]
}

private struct Report: Encodable {
    let simulated = true
    let optimized: Bool
    let profileSHA256: String
    var cases = [String: Sample]()
    var combinations = [String: Sample]()
}

@main enum HardwareMatrix {
    // Bits 0...5 toggle unified memory, Metal 4, ray queries, temporal,
    // spatial and Metal 4 FX independently, including inconsistent inputs.
    private static func device(_ chip: String = "Apple M5 Pro", model: String? = "MacBook Pro",
                               ram: Int = 48, family: Int = 10, bits: Int = 63, os: Int = 27,
                               power: Hardware.Power = .ac, lowPower: Bool? = false,
                               thermal: Hardware.Thermal = .nominal, pressure: Hardware.Pressure = .normal) -> Hardware {
        Hardware(name: chip, family: family, unified: bits & 1 != 0, metal4: bits & 2 != 0,
                 rayQueries: bits & 4 != 0, temporal: bits & 8 != 0, spatial: bits & 16 != 0,
                 fx4: bits & 32 != 0, memoryGiB: ram, osMajor: os, model: model, power: power,
                 lowPower: lowPower, thermal: thermal, pressure: pressure)
    }

    static func main() throws {
        guard CommandLine.arguments.count == 2 else {
            FileHandle.standardError.write(Data("Usage: matrix profile.json | --bridge\n".utf8))
            exit(2)
        }
        if CommandLine.arguments[1] == "--bridge" {
            print(optimized ? "optimized" : "base")
            return
        }
        let data = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))
        let base = try JSONDecoder().decode(Settings.self, from: data)
        // Anchor the quality comparison to V, even if the input and the
        // generated manifest are accidentally changed together.
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        precondition(base.count == 92 && digest == "99ab69443814ad9b0131d946fe0dbe6d230193ea154f338b8765f3779ba79292")
        // Compare the Pro and Air to the same independent image baseline.
        // A change to both profiles at once must also fail this check.
        let image = [
            "CROWD_DENSITY", "DARK_EDGES", "DEPTH_OF_FIELD", "FOG_FIX", "GLASS_SMOOTH",
            "HEAT_HAZE", "IMPOSTER_QUALITY", "LIGHTING_QUALITY", "LONG_SHADOWS", "MOTION_BLUR",
            "METALFX_CALM", "METALFX_CALM_EDGES", "METALFX_RIM", "METALFX_SHARPNESS",
            "METALFX_SOFT_LIGHT", "METALFX_TEMPORAL_CLAMP", "METAL_DISPLAY_SYNC", "METAL_PRESENT_FILTER",
            "METAL_TEX_MIP_DROP", "PACE_32", "SEE_THROUGH_SHADOWS", "TEXTURE_BACK", "TIMECYCLE_QUALITY",
            "TITLE_SET", "TRAFFIC_DENSITY", "TREE_QUALITY", "UPSCALER_MODE", "VIGNETTE", "WATER_FIX"
        ] + (optimized ? ["NATIVE_DAYLIGHT", "NATIVE_DETAIL", "NATIVE_SKY"] : [])
        let chips: [String: Hardware.Chip] = [
            "Apple M1": .base, "Apple M2 Max": .max, "Apple M3 Pro": .pro, "Apple M4 Max": .max,
            "Apple M5": .base, "Apple M5 Pro": .pro, "Apple M5 Max": .max, "Apple M5 Ultra": .ultra,
            "Apple M6": .base
        ]
        let models: [String: Hardware.Cooling] = ["MacBook Air": .fanless, "MacBook Pro": .active]
        var report = Report(optimized: optimized, profileSHA256: digest)
        var failed = 0

        func check(_ id: String, _ hw: Hardware, _ want: Target, _ why: String, sweep: Bool = false) {
            var expected = want.settings(os: hw.osMajor, family: hw.family)
            if !optimized {
                for key in ["NATIVE_DETAIL", "NATIVE_SKY", "NATIVE_DAYLIGHT", "NATIVE_SIZE_LOG", "METAL_SINGLE_CLAMP"] {
                    expected["WINMAC_" + key] = "0"
                }
            }
            if !sweep && want.workload != .noRT && want.queue && want.fx == "temporal" && want.fx4 {
                for key in image { expected["WINMAC_" + key] = base["WINMAC_" + key]! }
            }
            let plan = hw.plan(base, manual: [:], optimized: optimized)
            let s = plan.settings
            var errors = [String]()
            if plan.chip != (chips[hw.name] ?? .unknown) || plan.cooling != (models[hw.model ?? ""] ?? .unknown) {
                errors.append("unexpected chip tier or cooling")
            }
            if plan.prewarmJobs != want.jobs {
                errors.append("expected \(want.jobs) preparation jobs, found \(plan.prewarmJobs)")
            }
            for key in expected.keys.sorted() {
                let value = expected[key]!
                if s[key] != (value == absent ? nil : value) {
                    errors.append("\(key) expected \(value), found \(s[key] ?? absent)")
                }
            }
            if want.workload == .noRT && s.keys.contains(where: { $0.hasPrefix("WINMAC_METAL_RT") }) {
                errors.append("RT-only settings survived compatibility lighting")
            }
            let capabilities = [
                "metal4": want.queue, "rayQueries": want.workload != .noRT, "unified": want.unified,
                "temporal": want.fx == "temporal", "spatial": hw.spatial, "fx4": hw.fx4
            ]
            if hw.usesRayQueries != (hw.family >= 9 && hw.rayQueries) || hw.usesMetal4 != want.queue ||
                capabilities.contains(where: { plan.capabilities[$0.key] != $0.value }) {
                errors.append("hardware capability conflated with recommendation")
            }
            if hw.fastBatch != (want.workload == .full) { errors.append("unexpected fast batch eligibility") }
            if plan.optimized != optimized || !plan.manual.isEmpty || plan.recommended != s {
                errors.append("unexpected bridge or manual override")
            }
            if (plan.blocked != nil) != want.blocked || plan.blocked?.isEmpty == true || plan.reasons.isEmpty ||
                plan.blocked.map({ !plan.reasons.contains($0) }) == true {
                errors.append("unexpected launch status or missing explanation")
            }
            if hw.plan(s, manual: [:], optimized: optimized).settings != s {
                errors.append("session settings changed on second resolution")
            }
            if hw.resolve(base) != s || hw.resolve(s) != s {
                errors.append("legacy resolution disagrees with the session")
            }
            if optimized && want.workload == .full && hw.osMajor == 27 && want.fx4 && want.fx == "temporal" && s != base {
                errors.append("native quality differs from V")
            }
            if !errors.isEmpty {
                failed += 1
                if failed <= 12 {
                    FileHandle.standardError.write(Data(("\(id) \(errors.joined(separator: ", "))\n").utf8))
                }
            }
            let row = Sample(hardware: hw, chip: plan.chip, cooling: plan.cooling, why: why,
                             expected: expected, expectBlocked: want.blocked, expectPrewarmJobs: want.jobs,
                             fastBatchEligible: hw.fastBatch, prewarmJobs: plan.prewarmJobs,
                             settings: s, reasons: plan.reasons, blocked: plan.blocked, failures: errors)
            if sweep { report.combinations[id] = row } else { report.cases[id] = row }
        }

        // Change one factor from the reference at a time. Keep each side
        // explicit so a changed threshold cannot move the fixtures with it.
        let full = Target(workload: .full), ordinary = Target(workload: .ordinary)
        let off = Target(workload: .noRT), low = Target(workload: .ordinary, limited: true, jobs: 1)
        let serial = Target(workload: .ordinary, jobs: 1)
        check("m5-pro-48", device(), full, "Active cooling, full API support and normal power")
        check("m5-pro-os26", device(os: 26), full, "Disable only the OS 26 Metal 4 compiler")
        check("m5-pro-battery", device(power: .battery), Target(workload: .full, jobs: 1),
              "Limit shader preparation on battery without forcing Low Power Mode")
        check("m5-pro-power-unknown", device(power: .unknown), Target(workload: .full, jobs: 1),
              "Reduce preparation concurrency when the power source is unavailable")
        check("m5-pro-low-power", device(lowPower: true), serial, "Low Power Mode")
        check("m5-pro-mode-unknown", device(lowPower: nil), serial, "Missing Low Power Mode reading")
        check("m5-pro-fair", device(thermal: .fair), serial, "Warm, disable aggressive geometry")
        check("m5-pro-serious", device(thermal: .serious), serial, "Serious thermal pressure")
        check("m5-pro-critical", device(thermal: .critical), Target(workload: .ordinary, blocked: true, jobs: 1),
              "Pause for cooling")
        check("m5-pro-thermal-unknown", device(thermal: .unknown), serial, "Missing thermal state")
        check("m5-pro-warning", device(pressure: .warning), low, "Memory pressure overrides installed capacity")
        check("m5-pro-memory-critical", device(pressure: .critical),
              Target(workload: .ordinary, limited: true, blocked: true, jobs: 1), "Pause until critical memory pressure clears")
        check("m5-pro-pressure-unknown", device(pressure: .unknown), serial, "Missing memory pressure")
        check("m5-pro-model-unknown", device(model: nil), serial, "Unconfirmed cooling")
        check("m5-pro-fanless", device(model: "MacBook Air"), serial, "Fanless even with a simulated Pro chip")
        check("m5-base-48", device("Apple M5"), ordinary, "The chassis name does not determine chip tier")
        check("m5-max-48", device("Apple M5 Max"), full, "Simulated Max with matching capabilities")
        check("m5-ultra-48", device("Apple M5 Ultra"), full, "Simulated Ultra with matching capabilities")
        check("m5-ultra-no-rt", device("Apple M5 Ultra", bits: 59), off, "Ultra cannot grant a missing API")
        check("unknown-chip", device("Apple M5 Professional"), serial, "Reject an ambiguous chip suffix")
        check("unknown-gpu", device("Unknown", family: 0), Target(workload: .noRT, queue: false, jobs: 1), "Unknown GPU family")
        check("future-family", device(family: 11), ordinary, "No Apple10 batch assumption on a synthetic later family")
        check("m5-pro-separate-memory", device(bits: 62), Target(workload: .ordinary, unified: false), "No unified memory")
        check("m5-pro-no-metal4", device(bits: 61), Target(workload: .ordinary, queue: false), "Metal 3 queue with RT")
        check("m5-pro-no-rt", device(bits: 59), off, "Keep Metal 4 and MetalFX without ray queries")
        check("m5-pro-no-temporal", device(bits: 55), Target(workload: .full, fx: "spatial"), "Spatial MetalFX only")
        check("m5-pro-no-spatial", device(bits: 47), full, "Temporal MetalFX without spatial support")
        check("m5-pro-no-fx4", device(bits: 31), Target(workload: .full, fx4: false), "Standard temporal MetalFX")
        check("m5-pro-no-fx", device(bits: 39), Target(workload: .full, fx: "0"), "Neither MetalFX scaler is usable")
        for (ram, target) in [(15, low), (16, low), (17, ordinary), (23, ordinary), (24, full), (25, full)] {
            check("m5-pro-\(ram)", device(ram: ram), target, "Pro memory boundary at 16 or 24 GiB")
        }
        for (ram, target) in [(16, low), (24, serial), (32, serial), (48, serial)] {
            check("m5-air-\(ram)", device("Apple M5", model: "MacBook Air", ram: ram), target,
                  "Higher capacity cannot supply active cooling")
        }
        for (ram, target) in [(16, low), (24, ordinary), (32, ordinary)] {
            check("m5-base-\(ram)", device("Apple M5", ram: ram), target, "Actively cooled peer of the M5 Air")
        }
        check("m1-air-16", device("Apple M1", model: "MacBook Air", ram: 16, family: 7, bits: 25),
              Target(workload: .noRT, limited: true, queue: false, jobs: 1), "Fanless without ray queries")
        check("m2-max-32", device("Apple M2 Max", ram: 32, family: 8, bits: 25),
              Target(workload: .noRT, queue: false), "Max without ray queries")
        check("m3-pro-36", device("Apple M3 Pro", ram: 36, family: 9, bits: 29),
              Target(workload: .ordinary, queue: false), "RT with a Metal 3 queue")
        check("m4-max-48", device("Apple M4 Max", family: 9, bits: 31),
              Target(workload: .ordinary, fx4: false), "Metal 4 with standard temporal MetalFX")

        // Retain the original 6 × 64 × 4 × 2 capability sweep.
        for (family, name) in [(0, "Unknown"), (7, "Apple M1"), (8, "Apple M2 Max"),
                               (9, "Apple M4 Max"), (10, "Apple M5 Pro"), (11, "Apple M6")] {
            for bits in 0..<64 {
                for ram in [8, 16, 24, 48] {
                    for os in [26, 27] {
                        let hw = device(name, ram: ram, family: family, bits: bits, os: os)
                        let rt = family >= 9 && bits & 4 != 0
                        let fast = family == 10 && bits & 7 == 7 && ram >= 24
                        let workload: Workload = fast ? .full : (rt ? .ordinary : .noRT)
                        let fx = bits & 8 != 0 ? "temporal" : (bits & 16 != 0 ? "spatial" : "0")
                        let target = Target(workload: workload, limited: ram <= 16, queue: family >= 9 && bits & 2 != 0,
                                            unified: bits & 1 != 0, fx: fx, fx4: bits & 32 != 0,
                                            jobs: ram <= 16 || family == 0 ? 1 : 2)
                        let why = ram <= 16 ? "Limited memory" : (fast ? "Apple10 geometry eligible" :
                                  (rt ? "Standard RT" : "No supported ray queries"))
                        check("f\(family)-b\(bits)-r\(ram)-os\(os)", hw, target, why, sweep: true)
                    }
                }
            }
        }
        precondition(report.combinations.count == 3072)
        if let path = ProcessInfo.processInfo.environment["MATRIX_JSON"], !path.isEmpty {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            try encoder.encode(report).write(to: URL(fileURLWithPath: path), options: .atomic)
        }
        if failed != 0 {
            FileHandle.standardError.write(Data("Failed \(failed) simulated hardware cases\n".utf8))
            exit(1)
        }
        print("Silvex 2.4.1 (41) / engine 1.3-20 policy passed \(report.combinations.count) simulated hardware configurations and \(report.cases.count) named cases")
    }
}
