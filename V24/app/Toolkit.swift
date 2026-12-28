// SPDX-License-Identifier: GPL-3.0-or-later
// Direct local import. No Silvex setup or Wine process is needed to read the Apple toolkit.
import Foundation

private func systemTool(_ executable: String, _ arguments: [String]) throws -> Bool {
    let task = Process()
    task.executableURL = URL(fileURLWithPath: "/usr/bin/" + executable)
    task.arguments = arguments
    task.standardInput = FileHandle.nullDevice
    task.standardOutput = FileHandle.nullDevice
    task.environment = ["PATH":"/usr/bin:/bin:/usr/sbin:/sbin", "HOME":home.path,
                        "TMPDIR":fm.temporaryDirectory.path]
    try task.run()
    task.waitUntilExit()
    return task.terminationReason == .exit && task.terminationStatus == 0
}

// Apple's outer toolkit image need not be signed. Verify the copied code itself
// before committing either source of graphics to the private runtime.
func verifyAppleGraphics(_ lib: URL) throws {
    for (file, id) in [("D3DMetal.framework", "D3DMetal"), ("libd3dshared.dylib", "libd3dshared")] {
        let code = lib.child("external").child(file)
        guard code.path == code.physical.path,
              try systemTool("codesign", ["--verify", "--strict",
                                          "-R=anchor apple and identifier \"com.apple.\(id)\"", code.path])
        else {
            throw Issue("Apple 图形组件签名验证失败。请用 Apple 提供的原始工具包重试。",
                        "The Apple graphics signature check failed. Use an original toolkit from Apple.")
        }
    }
}

private let toolkitError = Issue("请选择 Apple 的 Game Porting Toolkit 磁盘映像，其中应有一个 Evaluation 环境。",
                                  "Select Apple's Game Porting Toolkit disk image containing one Evaluation environment.")

private func mounted(_ image: URL, read: (URL) throws -> Void) throws {
    guard image.pathExtension.lowercased() == "dmg", image.regular, image.physical.path == image.path else { throw toolkitError }
    let point = fm.temporaryDirectory.physical.child("v24-toolkit-\(UUID().uuidString)")
    try fm.createDirectory(at: point, withIntermediateDirectories: false, attributes: [.posixPermissions:0o700])
    // Never walk or recursively delete a mountpoint, including on a failed detach.
    defer { _ = rmdir(point.path) }
    guard try systemTool("hdiutil", ["attach","-readonly","-nobrowse","-noautoopen","-mountpoint",point.path,image.path])
        else { throw toolkitError }
    let result = Result { try read(point) }
    for delay in [0.0, 0.3, 1.0] {
        if delay != 0 { Thread.sleep(forTimeInterval: delay) }
        if (try? systemTool("hdiutil", ["detach", point.path])) == true {
            return try result.get()
        }
    }
    throw Issue("工具包仍处于只读挂载状态，请在访达中推出。\n\(point.path)",
                "The read-only toolkit is still mounted. Eject it in Finder.\n\(point.path)")
}

enum GraphicsSource {
    case installed(URL)
    case toolkit(URL)

    func withImport(app: URL, work: (LocalImport) throws -> Void) throws {
        switch self {
        case .installed(let location):
            try work(LocalImport(app: app, engine: location.physical))
        case .toolkit(let dmg):
            // Reject an incompatible app before mounting anything.
            _ = try verifySilvex(app)
            try mounted(dmg.physical) { volume in
                let files = try fm.contentsOfDirectory(at: volume, includingPropertiesForKeys: nil)
                let images = files.filter { $0.lastPathComponent.hasPrefix("Evaluation") && $0.pathExtension.lowercased() == "dmg" }
                guard images.count == 1, let evaluation = images.first else { throw toolkitError }
                try mounted(evaluation) { inner in
                    let lib = inner.child("redist/lib")
                    guard lib.physical.path == lib.path else { throw toolkitError }
                    try work(LocalImport(app: app, graphics: lib))
                }
            }
        }
    }
}
