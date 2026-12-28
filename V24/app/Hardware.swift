// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import IOKit
import IOKit.ps
import Metal
import MetalFX

// Keep diagnostics, transient limits and the user's choices separate from the
// renderer inputs. Only settings should reach the graphics environment.
struct SessionPlan: Codable {
    let hardware: Hardware
    let chip: Hardware.Chip
    let cooling: Hardware.Cooling
    let capabilities: [String:Bool]
    let recommended: [String:String]
    let manual: [String:String]
    let settings: [String:String]
    let reasons: [String]
    let blocked: String?
    let optimized: Bool
    let prewarmJobs: Int
}

// Dispatch reports transitions, not a quantity of available RAM. As in the
// host, track whether a warning has been observed and clear it on recovery.
// The queue stays responsive during synchronous installation and warmup.
private final class MemoryWatch {
    static let shared = MemoryWatch()
    private let source = DispatchSource.makeMemoryPressureSource(
        eventMask: [.normal, .warning, .critical], queue: DispatchQueue(label: "Silvex.memory"))
    private let lock = NSLock()
    private var level = Hardware.Pressure.normal
    var value: Hardware.Pressure { lock.withLock { level } }
    private init() {
        source.setEventHandler { [weak self] in
            guard let self else { return }
            let event = self.source.data
            self.lock.withLock {
                self.level = event.contains(.critical) ? .critical : event.contains(.warning) ? .warning : .normal
            }
        }
        source.activate()
    }
}

struct Hardware: Codable {
    enum Chip: String, Codable { case base, pro, max, ultra, unknown }
    enum Cooling: String, Codable { case active, fanless, unknown }
    enum Power: String, Codable { case ac, battery, unknown }
    enum Thermal: String, Codable { case nominal, fair, serious, critical, unknown }
    enum Pressure: String, Codable { case normal, warning, critical, unknown }

    let name: String
    let family: Int
    let unified, metal4, rayQueries, temporal, spatial, fx4: Bool
    let memoryGiB, osMajor: Int

    // Optional for older snapshots. Missing evidence never selects the most
    // aggressive schedule and does not imply absence of a graphics API.
    var model: String? = nil
    var power: Power? = nil
    var lowPower: Bool? = nil
    var thermal: Thermal? = nil
    var pressure: Pressure? = nil
    var interpolation: Bool? = nil
    var interpolation4: Bool? = nil

    var chip: Chip {
        let words = name.split(whereSeparator: { $0.isWhitespace })
        guard (2...3).contains(words.count), words[0] == "Apple", words[1].first == "M",
              let generation = UInt(words[1].dropFirst()), generation > 0,
              words[1] == "M\(generation)" else { return .unknown }
        if words.count == 2 { return .base }
        switch words[2] {
        case "Pro": return .pro
        case "Max": return .max
        case "Ultra": return .ultra
        default: return .unknown
        }
    }

    var cooling: Cooling {
        // Examples include "MacBook Pro (14-inch, M5)" and "MacBook Air".
        // A product label is not a chip tier or a measurement of fan speed.
        guard var text = model?.trimmingCharacters(in: .whitespacesAndNewlines.union(.controlCharacters))
        else { return .unknown }
        if let suffix = text.range(of: " ("), text.hasSuffix(")") { text = String(text[..<suffix.lowerBound]) }
        switch text {
        case "MacBook Air": return .fanless
        case "MacBook Pro", "Mac mini", "iMac", "iMac Pro", "Mac Studio", "Mac Pro": return .active
        default: return .unknown
        }
    }

    private static func productName() -> String? {
        let product = IORegistryEntryFromPath(kIOMainPortDefault, "IODeviceTree:/product")
        guard product != 0 else { return nil }
        defer { IOObjectRelease(product) }
        let raw = IORegistryEntryCreateCFProperty(product, "product-name" as CFString, nil, 0)?.takeRetainedValue()
        if let data = raw as? Data {
            return String(data: data, encoding: .utf8)?.trimmingCharacters(in: .controlCharacters)
        }
        return raw as? String
    }

    private static func powerSource() -> Power {
        guard let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let source = IOPSGetProvidingPowerSourceType(snapshot)?.takeUnretainedValue() else { return .unknown }
        switch source as String {
        case kIOPMACPowerKey: return .ac
        case kIOPMBatteryPowerKey: return .battery
        default: return .unknown
        }
    }

    static func detect() -> Self? {
        let watch = MemoryWatch.shared
        guard let d = MTLCreateSystemDefaultDevice() else { return nil }
        let process = ProcessInfo.processInfo
        let heat: Thermal
        switch process.thermalState {
        case .nominal: heat = .nominal
        case .fair: heat = .fair
        case .serious: heat = .serious
        case .critical: heat = .critical
        @unknown default: heat = .unknown
        }
        let tier = [(10, MTLGPUFamily.apple10), (9, .apple9), (8, .apple8), (7, .apple7)]
            .first(where: { d.supportsFamily($0.1) })?.0 ?? 0
        let temporal = MTLFXTemporalScalerDescriptor.supportsDevice(d)
        return Hardware(name: d.name, family: tier, unified: d.hasUnifiedMemory,
                        metal4: d.supportsFamily(.metal4), rayQueries: d.supportsRaytracing,
                        temporal: temporal, spatial: MTLFXSpatialScalerDescriptor.supportsDevice(d),
                        fx4: temporal && MTLFXTemporalScalerDescriptor.supportsMetal4FX(d),
                        memoryGiB: Int(process.physicalMemory >> 30),
                        osMajor: process.operatingSystemVersion.majorVersion,
                        model: productName(), power: powerSource(), lowPower: process.isLowPowerModeEnabled,
                        thermal: heat, pressure: watch.value,
                        interpolation: MTLFXFrameInterpolatorDescriptor.supportsDevice(d),
                        interpolation4: MTLFXFrameInterpolatorDescriptor.supportsMetal4FX(d))
    }

    var usesRayQueries: Bool { family >= 9 && rayQueries }
    var usesMetal4: Bool { family >= 9 && metal4 }
    // The standard MetalFX presenter also accepts interpolation. The Metal 4
    // presenter needs the separate interpolator capability in addition to
    // temporal scaler support.
    var canInterpolate: Bool { supportsInterpolation(metal4FX: usesMetal4 && fx4) }
    private func supportsInterpolation(metal4FX: Bool) -> Bool {
        temporal && interpolation == true && (!metal4FX || interpolation4 == true)
    }
    // mtl4-cmd-submit.h also requires winmac_family(device) == 1010.
    var fastBatch: Bool {
        family == 10 && unified && usesMetal4 && usesRayQueries && memoryGiB >= 24 &&
        [.pro, .max, .ultra].contains(chip) && cooling == .active &&
        thermal == .nominal && pressure == .normal && lowPower == false
    }
    var mode: String { fastBatch ? "Apple10" : (usesRayQueries ? "RT-compatible" : "compatibility") }
    var label: String {
        let queue = usesMetal4 ? "Metal 4" : "Metal 3"
        let lighting = usesRayQueries ? "RT capable" : "RT unavailable"
        let fx = temporal ? "MetalFX" : (spatial ? "MetalFX Spatial" : "Native")
        return "\(name)  ·  \(memoryGiB) GB  ·  \(queue)  ·  \(lighting)  ·  \(fx)"
    }

    func resolve(_ base: [String:String]) -> [String:String] {
        plan(base).settings
    }

    private var tightMemory: Bool { memoryGiB <= 16 || pressure == .warning || pressure == .critical }

    // Use the same signed picture profile for all cooling classes. Reduce
    // parallel work during preparation, never a frame rate or a detail level.
    var prewarmJobs: Int {
        if tightMemory || cooling != .active || chip == .unknown || lowPower != false ||
            thermal != .nominal || pressure != .normal || power != .ac { return 1 }
        return 2
    }

    func plan(_ base: [String:String], manual: [String:String] = [:],
              optimized: Bool = BridgeMode.optimized) -> SessionPlan {
        let enhanced = BridgeMode.optimized && optimized
        let requested = manual.filter { Self.allowed($0.key, $0.value) }
        let defaults = render(base, manual: [:], optimized: enhanced)
        let chosen = requested.isEmpty ? defaults : render(base, manual: requested, optimized: enhanced)
        let capabilities = ["metal4": usesMetal4, "rayQueries": usesRayQueries, "temporal": temporal,
                            "spatial": spatial, "fx4": fx4, "unified": unified,
                            "interpolation": interpolation == true, "interpolation4": interpolation4 == true]
        var reasons = ["\(chip.rawValue) chip, \(cooling.rawValue) cooling, \(memoryGiB) GiB",
                       "Power \(power?.rawValue ?? "unknown"), low power \(lowPower.map { $0 ? "on" : "off" } ?? "unknown")",
                       "Thermal state \(thermal?.rawValue ?? "unknown"), memory pressure \(pressure?.rawValue ?? "unknown")",
                       prewarmJobs == 1 ? "Limit concurrent shader preparation to one job" : "Use two shader preparation jobs",
                       enhanced ? "Optimized bridge available" : "Base bridge only"]
        if !usesRayQueries { reasons.append("No supported hardware ray queries. Use estimated lighting.") }
        if !usesMetal4 { reasons.append("Use the Metal 3 queue.") }
        if !temporal { reasons.append(spatial ? "Use spatial MetalFX." : "Use the game's upscaler.") }
        if chosen["WINMAC_NATIVE_RT_BATCH"] == "1" {
            reasons.append("Use Apple10 RT batching on a cooled, unconstrained device.")
        } else if chosen["RAYS"] == "1" {
            reasons.append("Use ordinary RT scheduling with the full position pool.")
        }
        if tightMemory { reasons.append("Use smaller reusable heaps and a disk-backed shader cache.") }
        if !requested.isEmpty {
            reasons.append("Apply manual settings within the device and bridge capabilities.")
            let limited = requested.keys.filter { chosen[$0] != requested[$0] }.sorted()
            if !limited.isEmpty { reasons.append("Unavailable settings include " + limited.joined(separator: ", ")) }
        }
        let blocked: String?
        if thermal == .critical {
            blocked = "The Mac is at critical thermal pressure. Let it cool before starting."
        } else if pressure == .critical {
            blocked = "Memory pressure is critical. Free memory before starting."
        } else { blocked = nil }
        if let blocked { reasons.append(blocked) }
        return SessionPlan(hardware: self, chip: chip, cooling: cooling, capabilities: capabilities,
                           recommended: defaults, manual: requested, settings: chosen, reasons: reasons,
                           blocked: blocked, optimized: enhanced, prewarmJobs: prewarmJobs)
    }

    // Only rendering choices cross this boundary. In particular a saved
    // preset cannot replace the console, driver, executable or cache paths.
    private static func allowed(_ key: String, _ value: String) -> Bool {
        switch key {
        case "RAYS", "WINMAC_METAL4_CMD", "WINMAC_MTL4_FX", "WINMAC_CPU_BATCH", "WINMAC_NATIVE_AA",
             "WINMAC_NATIVE_RT_BATCH", "WINMAC_RT_PACK", "WINMAC_RT_FLOAT3", "WINMAC_SHORT_STREAM",
             "WINMAC_DRAW_RUNS", "WINMAC_METALFX_FG", "WINMAC_METALFX_FG_FILL", "WINMAC_FG_AHEAD",
             "WINMAC_METALFX_FG_SETTLE", "WINMAC_METALFX_FG_PROJECT", "WINMAC_MOTION_BLUR",
             "WINMAC_DEPTH_OF_FIELD", "WINMAC_HEAT_HAZE", "WINMAC_VIGNETTE", "WINMAC_DARK_EDGES":
            return value == "0" || value == "1"
        case "WINMAC_FG_MULTIPLIER": return ["2", "3", "4"].contains(value)
        case "WINMAC_FG_TARGET": return value == "40"
        case "WINMAC_FRAME_RATE", "WINMAC_FRAME_HZ": return ["15","20","24","30","40","60"].contains(value)
        case "WINMAC_METALFX_SHARPNESS": return Double(value).map { (0...1).contains($0) } == true
        case "WINMAC_DRAW_SCALE": return Double(value).map { (0.2...1.5).contains($0) } == true
        case "WINMAC_TRAFFIC_DENSITY", "WINMAC_CROWD_DENSITY":
            return Double(value).map { (0...1.5).contains($0) } == true
        case "WINMAC_OUTPUT": return ["1280x720","1664x936","1920x1080"].contains(value)
        case "WINMAC_RENDER_SIZE":
            let size = value.split(separator: "x", omittingEmptySubsequences: false)
            guard size.count == 2, let w = Int(size[0]), let h = Int(size[1]) else { return false }
            return value == "\(w)x\(h)" && (1...1920).contains(w) && (1...1080).contains(h)
        case "WINMAC_FIDELITYFX_METALFX": return ["temporal", "spatial", "0"].contains(value)
        case "WINMAC_METAL_PRESENT_FILTER": return ["edge", "metalfx", "linear"].contains(value)
        default: return false
        }
    }

    private func render(_ base: [String:String], manual: [String:String], optimized: Bool) -> [String:String] {
        var e = base
        e.merge(manual) { _, chosen in chosen }
        e["WINMAC_CONSOLE"] = "series-x"
        if let rate = manual["WINMAC_FRAME_RATE"] { e["WINMAC_FRAME_HZ"] = rate }
        func off(_ keys: [String]) { for key in keys { e["WINMAC_" + key] = "0" } }
        let rays = usesRayQueries && e["RAYS"] != "0"
        let queue = usesMetal4 && e["WINMAC_METAL4_CMD"] != "0"
        let batch = optimized && unified && queue && e["WINMAC_CPU_BATCH"] == "1"
        let fast = batch && fastBatch && rays && e["WINMAC_NATIVE_RT_BATCH"] == "1"
        if !batch { off(["CPU_BATCH"]) }
        if !fast {
            off(["NATIVE_RT_BATCH", "RT_PACK", "RT_FLOAT3", "DRAW_RUNS", "SHORT_STREAM"])
            e["WINMAC_POSITION_FIT"] = optimized ? "1" : "0"
            e["WINMAC_METAL_BOUNDS"] = "1"
            e["WINMAC_METAL_IR_YIELD"] = family >= 9 ? "1" : "0"
            e["WINMAC_MTL4_CLAMP_BARRIER"] = "1"
            // Overlap is on when absent. play-main-mac.sh also defaults to
            // twelve refits on Apple10. Only explicit zeros suppress both.
            off(["METAL_RT_OVERLAP","METAL_RT_FAST_TRACE","METAL_RT_TOP_REFIT"])
            if family == 9 { e["WINMAC_WAIT_FOR_CULL"] = "1" }
        }
        if !optimized { off(["NATIVE_SIZE_LOG", "METAL_SINGLE_CLAMP"]) }
        if family < 10 || !queue { off(["METAL_NATIVE_LOD_BIAS", "NATIVE_ATOMICS"]) }
        if !queue {
            off(["METAL4_CMD", "MTL4_BLIT_COALESCE", "MTL4_PRESENT_WHEN_DONE", "MTL4_QUEUE_RECOVERY",
                 "METAL_FWD_PROGRESS", "METAL_CONTENTION_RELIEF"])
        }
        if !queue || osMajor <= 26 { off(["METAL_MTL4_COMPILER"]) }
        if !rays {
            for key in e.keys where key == "WINMAC_METAL_RT" || key.hasPrefix("WINMAC_METAL_RT_") { e[key] = nil }
            e["RAYS"] = "0"
            e["WINMAC_AMBIENT"] = "estimate"
            e["WINMAC_ALPHA_LIGHT"] = "0"
            e["WINMAC_RAY_SKIP"] = "activate,shadow"
            off(["RAY_QUERIES"])
        } else {
            e["RAYS"] = "1"
            e["WINMAC_RAY_QUERIES"] = "1"
            e["WINMAC_METAL_RT"] = "only"
            e["WINMAC_RAY_SKIP"] = "0"
            e["WINMAC_AMBIENT"] = ""
            e["WINMAC_ALPHA_LIGHT"] = ""
            // rays.sh records rejected geometry copies at 256 MiB for X.
            e["WINMAC_METAL_RT_POSITIONS_MB"] = "512"
        }
        if tightMemory {
            // 16gb.txt applies only unset defaults. Keep its texture reuse
            // allowance and spill cold containers. Shrink the re-readable
            // DirectStorage cache, never the RT geometry or texture detail.
            e["WINMAC_SET"] = "16gb"
            e["WINMAC_KEPT_MIPS_MB"] = "320"
            e["WINMAC_METAL_GOVERNOR"] = "1"
            e["WINMAC_METAL_BUF_HEAP_MB"] = "64"
            e["WINMAC_DSTORAGE_MEMCACHE_MB"] = "256"
            e["WINMAC_SPILL_SHADERS"] = "1"
            // Restore make.rs's ordinary half-second wait. Zero means no wait
            // and a shorter live budget can skip draws on a busy compiler.
            e["WINMAC_GRAPHICS_BUDGET_MS"] = "500"
            e["WINMAC_COMPUTE_BUDGET_MS"] = "500"
        }
        let requested = e["WINMAC_FIDELITYFX_METALFX"]
        let useTemporal = temporal && (requested == "temporal" || (requested == "spatial" && !spatial))
        if !useTemporal {
            let useSpatial = spatial && requested != "0"
            e["WINMAC_FIDELITYFX_METALFX"] = useSpatial ? "spatial" : "0"
            if !useSpatial { e["WINMAC_UPSCALER"] = "own" }
            e["WINMAC_METALFX_PREWARM"] = nil
        } else if let input = e["WINMAC_RENDER_SIZE"], let output = e["WINMAC_OUTPUT"] {
            e["WINMAC_FIDELITYFX_METALFX"] = "temporal"
            e["WINMAC_METALFX_PREWARM"] = "\(input),\(output)"
        }
        if !useTemporal || !queue || !fx4 { off(["MTL4_FX"]) }
        if !useTemporal || !supportsInterpolation(metal4FX: e["WINMAC_MTL4_FX"] != "0") {
            off(["METALFX_FG"])
        }
        if family != 10 || !queue {
            off(["METALFX_FG_PROJECT", "METALFX_FG_SPACING", "METALFX_FG_SETTLE"])
        }
        // The bridge separately checks the pixel format, CAS and actual
        // content extent. A request here does not prove native_finish ran.
        if !optimized || e["WINMAC_MTL4_FX"] == "0" || e["WINMAC_NATIVE_AA"] != "1" ||
            e["WINMAC_METALFX_FG"] != "0" || e["WINMAC_RENDER_SIZE"] != "1920x1080" ||
            e["WINMAC_OUTPUT"] != "1920x1080" {
            off(["NATIVE_AA", "NATIVE_DAYLIGHT", "NATIVE_DETAIL", "NATIVE_SKY"])
        }
        return e
    }
}
