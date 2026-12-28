// SPDX-License-Identifier: GPL-3.0-or-later
// Offline policy checks. All devices and power transitions are fixtures.
import Foundation

@main enum Air {
    private static func machine(_ ram: Int = 16, name: String = "Apple M5",
                                model: String = "MacBook Air (13-inch, M5)") -> Hardware {
        Hardware(name: name, family: 10, unified: true, metal4: true, rayQueries: true,
                 temporal: true, spatial: true, fx4: true, memoryGiB: ram, osMajor: 27,
                 model: model, power: .ac, lowPower: false, thermal: .nominal, pressure: .normal,
                 interpolation: true, interpolation4: true)
    }

    static func main() throws {
        let decoder = JSONDecoder()
        let data = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))
        let base = try decoder.decode([String:String].self, from: data)
        let pro = machine(48, name: "Apple M5 Pro", model: "MacBook Pro (14-inch, M5 Pro)")
        let optimized = BridgeMode.optimized
        let full = pro.plan(base)
        precondition(full.prewarmJobs == 2 && full.optimized == optimized)
        if optimized { precondition(full.settings == base && base.count == 92) }

        // Compare all keys, including those absent from the signed profile.
        // Only scheduling and reusable allocations may vary by memory or chassis.
        let schedule = Set(["NATIVE_RT_BATCH","RT_PACK","RT_FLOAT3","SHORT_STREAM","DRAW_RUNS",
                            "METAL_RT_OVERLAP","METAL_RT_FAST_TRACE","METAL_RT_TOP_REFIT",
                            "POSITION_FIT","METAL_BOUNDS","METAL_IR_YIELD","MTL4_CLAMP_BARRIER",
                            "SET","KEPT_MIPS_MB","METAL_GOVERNOR","METAL_BUF_HEAP_MB",
                            "DSTORAGE_MEMCACHE_MB","SPILL_SHADERS","GRAPHICS_BUDGET_MS","COMPUTE_BUDGET_MS"]
            .map { "WINMAC_" + $0 })
        let picture = full.settings.filter { !schedule.contains($0.key) }
        for ram in [16, 24, 32] {
            var air = machine(ram)
            precondition(air.cooling == .fanless && air.chip == .base)
            precondition(!air.fastBatch && air.prewarmJobs == 1)
            let healthy = air.plan(base)
            precondition(healthy.blocked == nil && healthy.settings == healthy.recommended)
            precondition(healthy.settings["WINMAC_CPU_BATCH"] == (optimized ? "1" : "0"))
            precondition(healthy.settings["WINMAC_NATIVE_AA"] == (optimized ? "1" : "0"))
            precondition(healthy.settings["WINMAC_METAL_RT_POSITIONS_MB"] == "512")
            precondition(healthy.settings["WINMAC_METAL_TEX_MIP_DROP"] == "0")
            precondition(healthy.settings["WINMAC_SET"] == (ram == 16 ? "16gb" : nil))
            for power in [Hardware.Power.ac, .battery, .unknown] {
                air.power = power
                for low in [true, false, nil] as [Bool?] {
                    air.lowPower = low
                    for heat in [Hardware.Thermal.nominal, .fair, .serious, .critical, .unknown] {
                        air.thermal = heat
                        for pressure in [Hardware.Pressure.normal, .warning, .critical, .unknown] {
                            air.pressure = pressure
                            let plan = air.plan(base)
                            precondition(plan.prewarmJobs == 1 && !plan.reasons.isEmpty)
                            precondition((plan.blocked != nil) == (heat == .critical || pressure == .critical))
                            precondition(plan.settings.filter { !schedule.contains($0.key) } == picture)
                            precondition(plan.settings["WINMAC_NATIVE_RT_BATCH"] == "0")
                            precondition(plan.settings["WINMAC_METAL_RT_OVERLAP"] == "0")
                        }
                    }
                }
            }
            precondition(machine(ram).plan(base).settings == healthy.settings)
        }

        let air = machine()
        let choices = ["RAYS":"0", "WINMAC_FRAME_RATE":"30", "WINMAC_RENDER_SIZE":"1280x720",
                       "WINMAC_CPU_BATCH":"0", "WINMAC_NATIVE_RT_BATCH":"1", "WINMAC_NATIVE_AA":"1",
                       "WINMAC_CONSOLE":"series-s", "DYLD_INSERT_LIBRARIES":"bad"]
        let custom = air.plan(base, manual: choices)
        precondition(custom.manual["WINMAC_NATIVE_RT_BATCH"] == "1" && custom.settings["WINMAC_NATIVE_RT_BATCH"] == "0")
        precondition(custom.manual["WINMAC_CONSOLE"] == nil && custom.settings["WINMAC_CONSOLE"] == "series-x")
        precondition(custom.settings["DYLD_INSERT_LIBRARIES"] == nil && custom.manual["DYLD_INSERT_LIBRARIES"] == nil)
        precondition(custom.settings["WINMAC_CPU_BATCH"] == "0" && custom.settings["WINMAC_NATIVE_AA"] == "0")
        precondition(custom.settings["WINMAC_METALFX_PREWARM"] == "1280x720,1920x1080")
        precondition(custom.settings["WINMAC_FRAME_HZ"] == "30" && custom.settings["WINMAC_METAL_RT"] == nil)
        precondition(custom.recommended == air.resolve(base) && custom.recommended["RAYS"] == "1")
        let off = air.plan(base, manual: ["RAYS":"0"])
        precondition(off.settings["RAYS"] == "0" && off.settings["WINMAC_RAY_QUERIES"] == "0")
        let on = air.plan(off.settings, manual: ["RAYS":"1"])
        precondition(on.settings["RAYS"] == "1" && on.settings["WINMAC_METAL_RT"] == "only")
        let standard = Hardware(name: "Apple M2 Max", family: 8, unified: true, metal4: false,
                                rayQueries: false, temporal: true, spatial: true, fx4: false,
                                memoryGiB: 32, osMajor: 26, interpolation: true, interpolation4: false)
        let unsupported = standard.plan(base, manual: ["RAYS":"1"])
        precondition(unsupported.manual["RAYS"] == "1" && unsupported.settings["RAYS"] == "0")
        precondition(unsupported.settings["WINMAC_METAL_RT"] == nil)
        var noFG = air
        noFG.interpolation4 = false
        let fg = ["WINMAC_METALFX_FG":"1"]
        precondition(air.canInterpolate && standard.canInterpolate && !noFG.canInterpolate)
        precondition(air.plan(base, manual: fg).settings["WINMAC_METALFX_FG"] == "1")
        precondition(standard.plan(base, manual: fg).settings["WINMAC_METALFX_FG"] == "1")
        precondition(noFG.plan(base, manual: fg).settings["WINMAC_METALFX_FG"] == "0")
        let fallback = noFG.plan(base, manual: ["WINMAC_METALFX_FG":"1", "WINMAC_MTL4_FX":"0"])
        precondition(fallback.settings["WINMAC_METALFX_FG"] == "1")

        let old = #"{"name":"Apple M5 Pro","family":10,"unified":true,"metal4":true,"rayQueries":true,"temporal":true,"spatial":true,"fx4":true,"memoryGiB":48,"osMajor":27}"#
        let legacy = try decoder.decode(Hardware.self, from: Data(old.utf8))
        precondition(legacy.cooling == .unknown && !legacy.fastBatch && legacy.prewarmJobs == 1)
        precondition(legacy.plan(base).settings["RAYS"] == "1")
        precondition(machine(name: "Apple M5 Pro Max").chip == .unknown)
        precondition(machine(model: "MacBook Airliner").cooling == .unknown)
        let stock = pro.plan(base, manual: ["WINMAC_CPU_BATCH":"1", "WINMAC_NATIVE_AA":"1"], optimized: false)
        precondition(!stock.optimized && stock.settings["WINMAC_CPU_BATCH"] == "0" && stock.settings["WINMAC_NATIVE_AA"] == "0")
        precondition(pro.plan(base, optimized: true).optimized == optimized)
        print("Fanless policy passed 540 simulated power, thermal and memory combinations plus manual and legacy checks")
    }
}
