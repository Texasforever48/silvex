// SPDX-License-Identifier: GPL-3.0-or-later
// Import only the fixed Silvex release and the owner's local Apple graphics.
// No program from either input runs during validation or extraction.
import Foundation
import CryptoKit

let silvexIdentifier = "io.github.zidhuship.Silvex"
let integratedIdentifier = "io.github.texasforever48.silvex.v24"

// A renamed or moved outer app is fine. Never search Launch Services for a donor.
private func parentBundle() -> URL? {
    let helper = Bundle.main.bundleURL.standardizedFileURL
    let host = helper.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    guard host.pathExtension == "app", helper.path == helper.physical.path,
          host.child("Contents/Helpers/V24 Metal.app").path == helper.path,
          Bundle.main.bundleIdentifier == "io.github.texasforever48.v24-metal-silvex",
          Bundle.main.executableURL?.physical.path == helper.child("Contents/MacOS/V24Metal").path else { return nil }
    return host
}

// Determine the storage layout from the enclosing application. Neither a
// saved preference nor a path supplied by a caller selects the public saves.
let usesStandardLibrary: Bool = {
    guard let host = parentBundle(), let info = Bundle(url:host) else { return false }
    return info.bundleIdentifier == silvexIdentifier && info.object(forInfoDictionaryKey:"SilvexSeriesX") as? Bool == true
}()

func embeddedHost() throws -> URL {
    guard let host = parentBundle(), let info = Bundle(url:host),
          info.bundleIdentifier == silvexIdentifier || info.bundleIdentifier == integratedIdentifier,
          info.object(forInfoDictionaryKey:"SilvexSeriesX") as? Bool == true else { throw wrongVersion }
    _ = try silvexRelease(host)
    return host
}
let importLabel = ".v24-silvex-241-import.json"
private let wineLib = "target/wine-cx/lib"
private let appleMarker = "target/wine-cx/.apple-added"
private let d3dFramework = "external/D3DMetal.framework"
private let wrongVersion = Issue(
    "仅支持 Silvex 2.4.1（构建 41）及其内置引擎 1.3-20。请勿混用其他版本。",
    "Use Silvex 2.4.1 (build 41) and its bundled engine 1.3-20. Other versions cannot be mixed.")
private let invalidGraphics = Issue(
    "Apple 图形组件不完整或路径异常。请重新选择 Apple 工具包磁盘映像，或已完成设置的 Silvex 2.4.1 引擎。",
    "Incomplete or redirected graphics files. Choose the Apple toolkit image or a ready Silvex 2.4.1 engine.")

struct EngineRelease: Decodable {
    let version, silvex, build, archive: String
    let pins: Profile

    // Read from the signed launcher, never a manifest supplied by the donor.
    static let stable: Result<EngineRelease, Error> = Result {
        guard let url = Bundle.main.resourceURL?.child("engine-pins.json") else { throw CocoaError(.fileNoSuchFile) }
        let table = try JSONDecoder().decode([String:EngineRelease].self, from: checked(url, builtEnginePins))
        let required = ["tools/macos/sets/16gb.txt", "tools/macos/repro-native.sh", "tools/macos/native-bridge.sh",
                        "tools/macos/host-banner.sh", "tools/macos/metal-bridge.sh", "tools/macos/rays-compute.sh",
                        "tools/macos/play-main-mac.sh", "tools/macos/winmac.sh", "tools/macos/prewarm-metal.sh",
                        "tools/macos/rays.sh", "tools/macos/game-app.sh", "target/release/winmac",
                        "target/x86_64-pc-windows-gnullvm/release/winmac.exe", "target/wine-cx/bin/wine",
                        "target/wine-cx/bin/wineserver", "target/wine-cx/lib/wine/x86_64-unix/ntdll.so",
                        "target/dxc-d3dmetal"] + helpers.map { "target/metal/" + $0 }
        guard table.count == 1, let item = table["1.3-20"], item.version == "1.3-20",
              item.silvex == "2.4.1", item.build == "41",
              item.archive == "bb0b25455b6eb849b7d725de00ac29ee63961811720e3a3d97af8bc76df13a23",
              Set(required).isSubset(of: item.pins.keys),
              item.pins.allSatisfy({ key, value in
                  !key.components(separatedBy: "/").contains(where: { ["", ".", ".."].contains($0) })
                      && value.utf8.count == 64 && value.allSatisfy({ $0.isHexDigit })
              }) else { throw CocoaError(.fileReadCorruptFile) }
        return item
    }
}

private func plainFile(_ file: URL) -> Bool {
    file.regular && file.physical.path == file.path
}

func engineRelease(_ engine: URL) throws -> EngineRelease {
    let release = try EngineRelease.stable.get()
    // This marker is checked before touching any executable or graphics in an installed tree.
    let marker = engine.child(".silvex-prebuilt")
    guard plainFile(marker), let version = try? String(contentsOf: marker, encoding: .utf8),
          version.trimmingCharacters(in: .whitespacesAndNewlines) == release.version else { throw wrongVersion }
    return release
}

func silvexRelease(_ app: URL) throws -> EngineRelease {
    let release = try EngineRelease.stable.get()
    let plist = app.child("Contents/Info.plist")
    let archive = app.child("Contents/Resources/Engine.tar.xz")
    guard plainFile(plist), let data = try? Data(contentsOf: plist),
          let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
          let id = info["CFBundleIdentifier"] as? String,
          (id == silvexIdentifier || (id == integratedIdentifier && app.path == parentBundle()?.path)),
          info["CFBundleShortVersionString"] as? String == release.silvex,
          info["CFBundleVersion"] as? String == release.build,
          plainFile(archive), try archive.resourceValues(forKeys: [.fileSizeKey]).fileSize == 49_177_716
          else { throw wrongVersion }
    // The app ships five lines: version, minimum OS, file count, unpacked size and archive digest.
    _ = try checked(app.child("Contents/Resources/Engine.txt"),
                    "8d3dad797702bb18e74ea8ec4015e33d4a438b3d688675783257bad9d11e28e1")
    return release
}

func verifySilvex(_ app: URL) throws -> URL {
    _ = try silvexRelease(app)
    return app.child("Contents/Resources/Engine.tar.xz")
}

func verifiedArchive(_ app: URL) throws -> Data {
    let release = try silvexRelease(app)
    return try checked(app.child("Contents/Resources/Engine.tar.xz"), release.archive)
}

func checkPins(_ engine: URL) throws {
    let release = try engineRelease(engine)
    for (name, hash) in release.pins { _ = try checked(engine.child(name), hash) }
}

// Capture only the graphics overlay. Different Apple toolkit builds can provide different
// bytes. Compare the files copied on this Mac with that same input and retain no source path.
private struct Graphics {
    let root: URL
    let files: Profile
    let overlays: [String]

    init(_ lib: URL, toolkit: Bool = false) throws {
        guard lib.physical.path == lib.path else { throw invalidGraphics }
        if toolkit {
            // Only the read-only inner Evaluation image, never an arbitrary Wine lib folder.
            let values = try lib.resourceValues(forKeys: [.volumeURLKey, .volumeIsReadOnlyKey])
            guard values.volumeIsReadOnly == true,
                  values.volume?.physical.child("redist/lib").path == lib.path else { throw invalidGraphics }
        }
        let framework = lib.child(d3dFramework)
        guard framework.physical.path == framework.path else { throw invalidGraphics }
        let links = ["D3DMetal": "Versions/Current/D3DMetal", "Resources": "Versions/Current/Resources",
                     "Versions/Current": "A"]
        var hashes = Profile()
        func inspect(_ name: String, link: String? = nil) throws {
            let file = lib.child(name)
            guard file.deletingLastPathComponent().physical.path == file.deletingLastPathComponent().path
                else { throw invalidGraphics }
            if let target = try? fm.destinationOfSymbolicLink(atPath: file.path) {
                guard link == target, file.physical.inside(lib), fm.fileExists(atPath: file.path)
                    else { throw invalidGraphics }
                hashes[name] = "link:" + target
            } else {
                guard plainFile(file) else { throw invalidGraphics }
                let data = try Data(contentsOf: file, options: .mappedIfSafe)
                guard !data.isEmpty else { throw invalidGraphics }
                hashes[name] = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            }
        }

        var failure: Error?
        guard let walk = fm.enumerator(at: framework, includingPropertiesForKeys: [.isSymbolicLinkKey, .isDirectoryKey],
                                      errorHandler: { _, error in failure = error; return false }) else { throw invalidGraphics }
        for case let file as URL in walk {
            let flags = try file.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey])
            if flags.isDirectory == true && flags.isSymbolicLink != true { continue }
            let rel = String(file.path.dropFirst(framework.path.count + 1))
            try inspect(d3dFramework + "/" + rel, link: links[rel])
        }
        if let error = failure { throw error }
        for (rel, target) in links where hashes[d3dFramework + "/" + rel] != "link:" + target {
            throw invalidGraphics
        }
        for rel in ["D3DMetal", "Resources/Info.plist", "Resources/libdxcompiler.dylib", "Resources/libmetalirconverter.dylib"] {
            guard hashes[d3dFramework + "/Versions/A/" + rel] != nil else { throw invalidGraphics }
        }

        var names = ["external/libd3dshared.dylib"]
        try inspect(names[0])
        for key in ["atidxx64", "d3d10", "d3d11", "d3d12", "d3d12core", "dxgi", "nvapi64", "nvngx-on-metalfx"] {
            for name in ["wine/x86_64-unix/\(key).so", "wine/x86_64-windows/\(key).dll"] {
                let path = lib.child(name).path
                if fm.fileExists(atPath: path) || (try? fm.destinationOfSymbolicLink(atPath: path)) != nil {
                    try inspect(name, link: name.hasSuffix(".so") ? "../../external/libd3dshared.dylib" : nil)
                    names.append(name)
                } else if key == "dxgi" || key == "d3d12" { throw invalidGraphics }
            }
        }
        root = lib
        files = hashes
        overlays = names
    }

    func install(into engine: URL) throws -> Profile {
        let dst = engine.child(wineLib)
        guard dst.physical.path == dst.path else { throw invalidGraphics }
        try fm.createDirectory(at: dst.child("external"), withIntermediateDirectories: true)
        try fm.copyItem(at: root.child(d3dFramework), to: dst.child(d3dFramework))
        for name in overlays {
            let file = dst.child(name)
            guard file.deletingLastPathComponent().physical.path == file.deletingLastPathComponent().path
                else { throw invalidGraphics }
            if fm.fileExists(atPath: file.path) {
                // Only overwrite WinMac defaults in the new, verified staging tree.
                guard plainFile(file) else { throw invalidGraphics }
                try fm.removeItem(at: file)
            }
            try fm.copyItem(at: root.child(name), to: file)
        }
        let local = try Graphics(dst).files
        guard files.allSatisfy({ local[$0.key] == $0.value }) else { throw invalidGraphics }
        try verifyAppleGraphics(dst)
        try Data().write(to: engine.child(appleMarker), options: .withoutOverwriting)
        return local
    }
}

private struct ImportRecord: Codable {
    let version, archive: String
    let graphics: Profile

    static func read(_ engine: URL) throws -> ImportRecord {
        let file = engine.child(importLabel)
        let release = try EngineRelease.stable.get()
        try validate(file, folder: false)
        guard plainFile(file), let bytes = try? Data(contentsOf: file),
              let stamp = try? JSONDecoder().decode(Self.self, from: bytes),
              stamp.version == release.version, stamp.archive == release.archive, !stamp.graphics.isEmpty else {
            throw Issue("缺少匹配的 V24 导入记录。请保留该目录并检查其来源。",
                        "Missing matching V24 import record. Keep the folder and check its origin.")
        }
        return stamp
    }
}

func verifyLocal(_ url: URL) throws {
    try validate(url, folder: true)
    try validate(url.child("target"), folder: true)
    try validate(url.child("target/wineprefix-play"), folder: true)
    let stamp = try ImportRecord.read(url)
    try verifyEngine(url)
    try checkPins(url)
    guard plainFile(url.child(appleMarker)), try Graphics(url.child(wineLib)).files == stamp.graphics
        else { throw invalidGraphics }
    guard fm.isWritableFile(atPath: url.child("target").path) else {
        throw Issue("V24 运行目录不可写。", "The V24 runtime is not writable.")
    }
}

// The official Engine.txt counts every non-directory entry and the bytes of non-links.
// Check this before adding local graphics or a marker to the fresh extraction.
private func verifyExtraction(_ root: URL) throws {
    var count = 0, size: Int64 = 0
    var failure: Error?
    guard let walk = fm.enumerator(at: root, includingPropertiesForKeys: nil,
                                   errorHandler: { _, error in failure = error; return false }) else {
        throw CocoaError(.fileReadCorruptFile)
    }
    for case let file as URL in walk {
        var info = stat()
        guard lstat(file.path, &info) == 0 else { throw CocoaError(.fileReadCorruptFile) }
        switch info.st_mode & S_IFMT {
        case S_IFDIR: continue
        case S_IFREG: size += info.st_size
        case S_IFLNK:
            guard file.physical.inside(root) else { throw CocoaError(.fileReadCorruptFile) }
        default: throw CocoaError(.fileReadCorruptFile)
        }
        count += 1
    }
    if let error = failure { throw error }
    guard count == 1_990, size == 356_288_328,
          !fm.fileExists(atPath: root.child("target/wineprefix-play").path)
          else { throw CocoaError(.fileReadCorruptFile) }
}

struct LocalImport {
    let app: URL
    private enum Source { case installed(URL), toolkit(URL) }
    private let source: Source

    init(app: URL, engine: URL) { self.app = app; source = .installed(engine) }
    init(app: URL, graphics: URL) { self.app = app; source = .toolkit(graphics.physical) }

    private func input() throws -> (Data, Graphics) {
        let bytes = try verifiedArchive(app)
        switch source {
        case .installed(let engine):
            _ = try engineRelease(engine)
            guard plainFile(engine.child(".silvex-ready")), plainFile(engine.child(appleMarker)) else {
                throw Issue("请先在 Silvex 2.4.1 中完成设置，或选择 Apple 工具包磁盘映像。",
                            "Finish Silvex 2.4.1 setup or choose the Apple toolkit disk image.")
            }
            try verifyEngine(engine)
            try checkPins(engine)
            return (bytes, try Graphics(engine.child(wineLib)))
        case .toolkit(let lib):
            return (bytes, try Graphics(lib, toolkit: true))
        }
    }

    // --check-inputs has no destination. Validate the source signatures instead.
    func payload() throws -> Data {
        let (bytes, graphics) = try input()
        try verifyAppleGraphics(graphics.root)
        return bytes
    }

    func install(to destination: URL, replace: Bool = false) throws {
        let parent = destination.deletingLastPathComponent()
        let old = fm.fileExists(atPath: destination.path)
        let origin: URL
        switch source {
        case .installed(let engine): origin = engine
        case .toolkit(let lib): origin = lib
        }
        try validate(destination, folder: true)
        guard parent.physical.path == parent.path, destination.physical.path == destination.path,
              !destination.inside(origin), !origin.inside(destination),
              !destination.inside(app), !app.inside(destination) else { throw CocoaError(.fileWriteInvalidFileName) }
        if old {
            guard replace, destination.path == privateEngine.path else {
                throw Issue("已有目录不会被覆盖。\n\(destination.path)", "Existing folder left untouched.\n\(destination.path)")
            }
            _ = try ImportRecord.read(destination)
        }
        let (bytes, graphics) = try input()
        let release = try EngineRelease.stable.get()
        try fm.createDirectory(at: parent, withIntermediateDirectories: true)
        let staging = parent.child(".v24-stage-" + UUID().uuidString)
        try fm.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: staging) }
        let tarball = staging.child("Engine.tar.xz")
        let build = staging.child("Engine")
        try fm.createDirectory(at: build, withIntermediateDirectories: false)
        try bytes.write(to: tarball, options: .withoutOverwriting)
        let tar = Process()
        tar.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        tar.environment = ["PATH":"/usr/bin:/bin:/usr/sbin:/sbin"]
        tar.arguments = ["-xJf", tarball.path, "-C", build.path]
        tar.standardInput = FileHandle.nullDevice
        try tar.run()
        tar.waitUntilExit()
        guard tar.terminationReason == .exit && tar.terminationStatus == 0 else {
            throw Issue("解包失败，请检查可用磁盘空间。", "Could not extract the local engine. Check disk space.")
        }
        try verifyExtraction(build)
        try Data((release.version + "\n").utf8).write(to: build.child(".silvex-prebuilt"), options: .withoutOverwriting)
        try checkPins(build)
        let local = try graphics.install(into: build)
        if case .installed(let sourceEngine) = source {
            _ = try engineRelease(sourceEngine)
            guard plainFile(sourceEngine.child(".silvex-ready")) else { throw wrongVersion }
        }
        let record = ImportRecord(version: release.version, archive: release.archive, graphics: local)
        try JSONEncoder().encode(record).write(to: build.child(importLabel), options: .withoutOverwriting)
        // Never import a prefix or claim to have initialized Wine.
        try verifyLocal(build)
        let backup = parent.child(destination.lastPathComponent + ".backup-" + UUID().uuidString)
        if old { try fm.moveItem(at: destination, to: backup) }
        do {
            try fm.moveItem(at: build, to: destination)
        } catch {
            if old { try fm.moveItem(at: backup, to: destination) }
            throw error
        }
    }
}
