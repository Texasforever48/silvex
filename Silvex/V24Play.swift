// SPDX-License-Identifier: GPL-3.0-or-later
// Local Silvex fork, Texasforever48, 2026-12-28.
import Foundation

extension Library {
    // Only the title supported by the renderer uses the new path. Never redirect a
    // linked profile, and never fall back to a stock launch after a failed import.
    var usesMetalRuntime: Bool {
        guard automatic, V24Play.available, let game = current, !game.linked else { return false }
        return URL(fileURLWithPath: game.path).lastPathComponent.lowercased() == "game_scarlett_master.exe"
    }

    var sessionMetalCache: URL? {
        let marker = Self.directory.appendingPathComponent("active-metal-cache.txt")
        guard let attr = try? marker.resourceValues(forKeys:[.isRegularFileKey,.fileSizeKey]),
              attr.isRegularFile == true, attr.fileSize == 27,
              let name = try? String(contentsOf:marker,encoding:.utf8),
              name.range(of:"^MetalCache-[a-f0-9]{16}$",options:.regularExpression) != nil else { return nil }
        let url = Self.session.appendingPathComponent(name,isDirectory:true)
        return url.resolvingSymlinksInPath().path == url.path ? url : nil
    }
}

enum V24Play {
    static let installed: Bool = {
        guard let identifier = Bundle.main.bundleIdentifier,
              identifier == "io.github.zidhuship.Silvex" || identifier == "io.github.texasforever48.silvex.v24"
        else { return false }
        return Bundle.main.object(forInfoDictionaryKey:"SilvexSeriesX") as? Bool == true
    }()
    static let engineDirectory = Library.isFork ? "Silvex-V24-Runtime-1.3-20" : "Silvex-SeriesX-Runtime-1.3-20"
    static let host = Bundle.main.bundleURL.resolvingSymlinksInPath()
    static let worker = host.appendingPathComponent("Contents/Helpers/V24 Metal.app/Contents/MacOS/V24Metal")
    // On older systems keep the host and its supported stock launch script.
    // A damaged integrated app is still integrated, so a missing worker fails closed.
    static var available: Bool {
        guard #available(macOS 26.4, *) else { return false }
        return installed || host.pathExtension != "app"
    }
    static let play = "--silvex-session"
    static let check = "--silvex-check"

    static func job(_ library: Library, checkOnly: Bool, mods: URL?) throws -> Job {
        guard library.usesMetalRuntime, let game = library.current,
              installed,
              Bundle.main.executableURL?.resolvingSymlinksInPath().path == host.appendingPathComponent("Contents/MacOS/Silvex").path,
              worker.resolvingSymlinksInPath().path == worker.path, FileManager.default.isExecutableFile(atPath:worker.path)
        else { throw Problem("The built-in engine is missing. Reinstall the complete Silvex app.") }
        let file = try GameFile.inspect(URL(fileURLWithPath:game.path))
        let folder = file.url.deletingLastPathComponent()
        guard !file.url.path.hasPrefix(host.path + "/"),
              !file.url.path.hasPrefix(Library.directory.path + "/"),
              !["Silvex-V24-Runtime", engineDirectory].contains(where: {
                  file.url.path.hasPrefix(Library.directory.deletingLastPathComponent().appendingPathComponent($0).path + "/")
              }),
              ["shaders.rpf","appdata0.rpf"].allSatisfy({ regular(folder.appendingPathComponent($0)) }),
              ["MicrosoftGame.Config","MicrosoftGame.config"].contains(where:{ regular(folder.appendingPathComponent($0)) })
        else { throw Problem("Select the complete game folder with the main .exe, MicrosoftGame.Config, shaders.rpf and appdata0.rpf.") }
        // Keep game paths out of the command line, including when other tools check
        // whether the game is running. The worker checks file identity again.
        var env = library.options.environment
        env.merge(library.input.environment) { _, selected in selected }
        env["SILVEX_GAME_FILE"] = file.url.path
        env["SILVEX_FILE_ID"] = "\(file.inode):\(file.size):\(file.modified.timeIntervalSince1970.bitPattern)"
        env["SILVEX_FULLSCREEN"] = library.options.fullscreen == true ? "1" : "0"
        env["SILVEX_MOTION_BLUR"] = library.options.sessionMotionBlur == true ? "1" : "0"
        env["SILVEX_PICTURE"] = library.hidesScene == true ? nil : "1"
        env["SILVEX_MODS"] = mods?.path
        return Job(script:worker, arguments:[checkOnly ? check : play], environment:env, native:true)
    }

    struct Summary: Decodable {
        let settings: [String:String]
        let reasons: [String]
        var note: String {
            let keys = ["WINMAC_CONSOLE","WINMAC_RENDER_SIZE","WINMAC_OUTPUT","WINMAC_FRAME_RATE","WINMAC_METALFX_FG",
                        "RAYS","WINMAC_METAL4_CMD","WINMAC_FIDELITYFX_METALFX","WINMAC_NATIVE_AA","WINMAC_NATIVE_RT_BATCH"]
            return (keys.compactMap { key in settings[key].map { key + "=" + $0 } } + reasons).joined(separator:" · ")
        }
    }

    // Use the same allowlisted environment before backup, first setup and Play.
    // Only the verified helper can resolve the automatic renderer settings.
    static func preflight(_ job: inout Job) throws -> String? {
        guard available, installed,
              job.native || job.script == Job.resources.appendingPathComponent("Play Silvex.command") else { return nil }
        guard regular(worker), FileManager.default.isExecutableFile(atPath:worker.path) else {
            throw Problem("Reinstall Silvex. The built-in hardware planner is missing.")
        }
        let p = job.process()
        p.executableURL = worker
        p.arguments = [job.native ? "--host-plan" : "--shell-plan"]
        p.currentDirectoryURL = worker.deletingLastPathComponent()
        let pipe = Pipe()
        p.standardOutput = pipe
        let errors = Pipe()
        p.standardError = errors
        try p.run()
        pipe.fileHandleForWriting.closeFile()
        errors.fileHandleForWriting.closeFile()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        let detail = String(decoding:errors.fileHandleForReading.readDataToEndOfFile(),as:UTF8.self)
        p.waitUntilExit()
        guard p.terminationReason == .exit, p.terminationStatus == 0, data.count <= 65536 else {
            throw Problem(detail.isEmpty ? "Hardware check failed. Wait a moment and try Play again." : detail)
        }
        let text = String(decoding:data,as:UTF8.self).trimmingCharacters(in:.newlines)
        if job.native {
            let summary = try JSONDecoder().decode(Summary.self,from:data)
            guard summary.settings["WINMAC_CONSOLE"] == "series-x" else { throw Problem("Invalid console profile.") }
            job.environment["SILVEX_SESSION_PLAN"] = text
            return summary.note
        }
        guard text.components(separatedBy:"\n").contains("WINMAC_CONSOLE=series-x") else {
            throw Problem("Invalid console profile.")
        }
        job.environment["SILVEX_EXPECTED_PLAN"] = text
        let reasons = detail.components(separatedBy:.newlines).filter { !$0.isEmpty && !$0.contains("/") }
        return (text.components(separatedBy:"\n") + reasons).joined(separator:" · ")
    }

    static func regular(_ url: URL) -> Bool {
        url.path == url.resolvingSymlinksInPath().path && (try? url.resourceValues(forKeys:[.isRegularFileKey]).isRegularFile) == true
    }

    // CLI never starts the game. Use the same library import and job selection as the UI.
    static func inspect(_ arguments: [String]) throws {
        let saveExample = arguments.count == 6 && arguments[4] == "--new-library"
        guard (arguments.count == 4 || saveExample), arguments[2] == "--game" else {
            throw Problem("Usage: Silvex --check-v24 --game <game folder or executable>")
        }
        var library = Library()
        try library.add(URL(fileURLWithPath:arguments[3]))
        library.automatic = true
        guard library.usesMetalRuntime else { throw Problem("This game is not supported by the built-in profile.") }
        let expected = Library.isFork ? "Silvex-V24-Fork/session/Saves" : "Silvex/Saves"
        guard installed, Library.saves.path.hasSuffix("/" + expected) else {
            throw Problem("The host identity and save directory do not match.")
        }
        var live = try Job.make(library,check:false)
        var probe = try Job.make(library,check:true)
        // Only offline inspection can propagate a temporary test home.
        let env = ProcessInfo.processInfo.environment
        if let home = env["CFFIXED_USER_HOME"], home == env["HOME"] {
            live.environment["CFFIXED_USER_HOME"] = home
            probe.environment["CFFIXED_USER_HOME"] = home
        }
        guard live.native, probe.native, live.script == worker, live.arguments == [play],
              probe.script == worker, probe.arguments == [check], live.environment == probe.environment else {
            throw Problem("The Play and diagnostic routes disagree.")
        }
        var planned = live
        _ = try preflight(&planned)
        guard planned.environment["SILVEX_SESSION_PLAN"] != nil else { throw Problem("No session plan.") }
        let task = probe.process()
        guard task.executableURL == worker, task.arguments == [check] else { throw Problem("Unexpected diagnostic process.") }
        try task.run()
        task.waitUntilExit()
        guard task.terminationReason == .exit, task.terminationStatus == 0 else { throw Problem("Built-in engine check failed.") }
        // Optional first-run rehearsal. Emit only a new library in temporary storage.
        // Never adjust the real library, game, trust approvals or engine in this mode.
        if saveExample {
            let output = URL(fileURLWithPath:arguments[5]).standardizedFileURL
            let tmp = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().path
            guard output.lastPathComponent == "Library.json",
                  output.deletingLastPathComponent().resolvingSymlinksInPath().path.hasPrefix(tmp + "/")
                  else { throw Problem("Provide a new Library.json inside a temporary subdirectory.") }
            library.format = 2
            try JSONEncoder().encode(library).write(to:output,options:.withoutOverwriting)
            let saved = try Library.load(from:output)
            guard saved.usesMetalRuntime, saved.current?.path == library.current?.path, saved.engine.isEmpty else {
                throw Problem("Unexpected library contents.")
            }
        }
    }
}
