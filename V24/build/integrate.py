#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Build Silvex 2.4.1 from a release engine directory or a separate V24 test app from local inputs."""
import argparse
import json
import os
from pathlib import Path
import plistlib
import struct
import subprocess
import sys
import tempfile
import zipfile

BUILD = Path(__file__).resolve().parent
ROOT = BUILD.parents[1]
SWIFT = ROOT / "Silvex"
sys.dont_write_bytecode = True
sys.path.insert(0, str(BUILD))
import package
import rebuild

APP = "Silvex.app"
TEST_APP = "Silvex 2.4.1 V24.app"
IDENTIFIER = "io.github.texasforever48.silvex.v24"
OFFICIAL = {
    "Engine.tar.xz": package.ENGINE_SHA256,
    # The release workflow runs grep -v '^source=' Silvex/Engine/release.txt.
    "Engine.txt": "8d3dad797702bb18e74ea8ec4015e33d4a438b3d688675783257bad9d11e28e1",
    "Silvex.icns": "d177a50cae2c6af1bbb0e69ee7ff7075e9b33ddbbf781c4e9bb7ae403037dfb1",
}
# Keep the file list and executable bits in sync with Silvex/build.sh. These
# files come from the fork, including changes to the launcher and engine scripts.
SCRIPTS = ("Play Silvex.command", "install.zsh", "engine.zsh")
RESOURCES = SCRIPTS + (
    "stack.zsh", "wasd.patch", "wasd-v1.1.patch", "shader-progress.patch",
    "managed.patch", "studio.patch", "metal-cache.patch", "performance.patch",
    "audio.patch", "smooth.patch", "NOTICE", "LICENSE",
)
ASSETS = ("Assets/Languages.txt", "Assets/ZidhuXD.png")
HELPER_RESOURCES = ("V24Metal.icns", "Source.zip", "manifest.json", "engine-pins.json",
                    "profile.json", "LICENSE", "NOTICE", "NOTICE-Silvex", "CHANGES.md")


def require(condition, error):
    if not condition:
        raise ValueError(error)


def command(*args):
    subprocess.run(args, cwd=SWIFT, env=rebuild.ENV, check=True)


def verify_signature(bundle):
    command("/usr/bin/codesign", "--verify", "--deep", "--strict", bundle)


def regular(path):
    require(path.is_file() and path.resolve() == path and path.stat().st_size > 0,
            f"Missing, empty or redirected file: {path.name}")
    return path


def copy_file(source, target, executable=False):
    # Copy only file bytes. Finder metadata and resource forks stay on the host.
    target.parent.mkdir(parents=True, exist_ok=True)
    target.write_bytes(regular(source).read_bytes())
    target.chmod(0o755 if executable else 0o644)


def check_program(path):
    with regular(path).open("rb") as file:
        header = file.read(16)
    require(len(header) == 16 and struct.unpack("<II4xI", header) == (0xFEEDFACF, 0x0100000C, 2)
            and os.access(path, os.X_OK), f"Expected an arm64 executable: {path.name}")


def copy_official(app, resources):
    info = plistlib.loads(regular(app / "Contents/Info.plist").read_bytes())
    require((info["CFBundleIdentifier"], info["CFBundleShortVersionString"], info["CFBundleVersion"])
            == ("io.github.zidhuship.Silvex", "2.4.1", "41"), "Select Silvex 2.4.1 (41).")
    verify_signature(app)
    copy_release_files(app / "Contents/Resources", resources, OFFICIAL)


def copy_release_files(directory, resources, names):
    for name in names:
        target = resources / name
        copy_file(directory / name, target)
        require(rebuild.digest(target) == OFFICIAL[name], f"Unexpected official resource: {name}")


def build_release_helper(engine, resources, work):
    # The release workflow supplies the upstream archive and source separately.
    # Always build this branch's worker and never borrow another build's products.
    copy_release_files(engine, resources, ("Engine.tar.xz", "Engine.txt"))
    rebuild.toolchain()
    archive = resources / "Engine.tar.xz"
    if rebuild.optimized():
        source = regular(engine / f"engine-{package.ENGINE}-source.tar.gz")
        command(sys.executable, "-I", "-B", package.BASE / "prepare.py", "--ensure", source)
        archive = None
    stage = work / "worker-build"
    stage.mkdir()
    return package.package(stage, engine_archive=archive)


def embed_helper(helper, dest):
    verify_signature(helper)
    programs = {"MacOS/V24Metal"} | {"Frameworks/" + Path(n).name for n in rebuild.LIBS.values()}
    files = programs | {"Info.plist", "_CodeSignature/CodeResources"}
    files.update("Resources/" + name for name in HELPER_RESOURCES)
    contents = dest / "Contents"
    for name in sorted(files):
        copy_file(helper / "Contents" / name, contents / name, name in programs)
    # Never re-sign the helper. The copied seal must verify with just these files.
    verify_signature(dest)
    info = plistlib.loads((contents / "Info.plist").read_bytes())
    for key in ("CFBundleIdentifier", "CFBundleExecutable", "CFBundleVersion", "CFBundleShortVersionString",
                "LSMinimumSystemVersion"):
        require(info[key] == package.PLIST[key], "Select the V24 Metal helper built from this fork.")
    check_program(contents / "MacOS/V24Metal")
    resources = contents / "Resources"
    for name in ("profile.json", "engine-pins.json"):
        require((resources / name).read_bytes() == (package.BASE / "app" / name).read_bytes(),
                f"Helper differs from the current fork: {name}")
    with zipfile.ZipFile(resources / "Source.zip") as source:
        names = package.source_files()
        prefix = "V24-Metal-Source/"
        require(source.namelist() == [prefix + name for name in names], "Unexpected source archive contents")
        for name in names:
            require(source.read(prefix + name) == regular(package.BASE / name).read_bytes(),
                    f"Rebuild V24 Metal after changing {name}.")
    hashes = package.helper_hashes()
    hashes["profile.json"] = rebuild.digest(resources / "profile.json")
    for arch, name in rebuild.LIBS.items():
        hashes[name] = rebuild.verify_library(contents / "Frameworks" / Path(name).name, arch)
    require(hashes == json.loads((resources / "manifest.json").read_bytes()), "Invalid helper manifest")


def write_info(contents, *, sideload):
    info = plistlib.loads(regular(SWIFT / "Info.plist").read_bytes())
    require((info["CFBundleShortVersionString"], info["CFBundleVersion"]) == ("2.4.1", "41"),
            "This build requires Silvex 2.4.1 (41).")
    # Keep the host's deployment floor. Only the embedded worker requires 26.4.
    require(info["LSMinimumSystemVersion"] == "15.0", "Check the Silvex host deployment target.")
    info["SilvexSeriesX"] = True
    if sideload:
        # A test install must coexist with Silvex and leave its save associations alone.
        info.update(CFBundleName="Silvex V24", CFBundleDisplayName="Silvex V24", CFBundleIdentifier=IDENTIFIER)
        for key in ("UTExportedTypeDeclarations", "CFBundleDocumentTypes"):
            info.pop(key, None)
    target = contents / "Info.plist"
    target.write_bytes(plistlib.dumps(info))
    command("/usr/bin/plutil", "-lint", target)


def build(official, helper, work, engine=None):
    app = work / (TEST_APP if engine is None else APP)
    contents = app / "Contents"
    resources = contents / "Resources"
    nested = contents / "Helpers/V24 Metal.app"
    binary = contents / "MacOS/Silvex"
    sources = sorted(regular(f).name for f in SWIFT.glob("*.swift") if not f.name.startswith("."))
    require({"App.swift", "V24Play.swift"}.issubset(sources), "Missing the V24 launch integration")
    if engine is None:
        copy_official(official, resources)
    else:
        helper = build_release_helper(engine, resources, work)
    embed_helper(helper, nested)
    write_info(contents, sideload=engine is None)
    for name in RESOURCES:
        copy_file(ROOT / name, resources / name, name in SCRIPTS)
    for name in ASSETS:
        copy_file(SWIFT / name, resources / name)
    binary.parent.mkdir()
    command("/usr/bin/swiftc", "-parse-as-library", "-swift-version", "5",
            "-O", "-whole-module-optimization", "-j1", "-num-threads", "1",
            "-target", "arm64-apple-macos15.0", "-module-cache-path", work / "ModuleCache",
            "-file-prefix-map", str(SWIFT) + "=.", *sources, "-o", binary)
    check_program(binary)
    if engine is not None:
        # Same non-game artwork mode as Silvex/build.sh. CI has no donor app.
        command(binary, "--artwork", work / "previews")
        command("/usr/bin/iconutil", "-c", "icns", work / "previews/Silvex.iconset",
                "-o", resources / "Silvex.icns")
        regular(resources / "Silvex.icns")
    # Only sign the outer app. --deep is reserved for verification.
    command("/usr/bin/codesign", "--force", "--sign", "-", "--timestamp=none", app)
    verify_signature(nested)
    verify_signature(app)
    for file in app.rglob("*"):
        require(not file.is_symlink(), "Unexpected symlink in app")
        if file.is_file():
            rebuild.check_host_paths(file.read_bytes(), file.name, ROOT, work)
    return app


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    inputs = parser.add_mutually_exclusive_group(required=True)
    inputs.add_argument("--official", type=Path, help="Official Silvex 2.4.1 (41) app for a separate V24 test build.")
    inputs.add_argument("--engine-dir", type=Path, help="CI release inputs. Build the worker from this checkout.")
    parser.add_argument("--helper", type=Path, help="Signed V24 Metal.app from this fork. Use with --official.")
    parser.add_argument("--output", type=Path, required=True, help="Directory for the integrated app")
    args = parser.parse_args()
    if bool(args.official) != bool(args.helper):
        parser.error("Use --official and --helper together, or --engine-dir alone.")
    official, helper, engine = (path.expanduser().resolve(strict=True) if path else None
                                for path in (args.official, args.helper, args.engine_dir))
    output = args.output.expanduser().resolve()
    target = output / (TEST_APP if engine is None else APP)
    require(not any(path.suffix.lower() == ".app" or path in (official, helper)
                    for path in (output, *output.parents)), "Choose an output directory outside any app.")
    require(not os.path.lexists(target), f"Choose a new output directory. Already exists: {target}")
    output.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix=".integrate-", dir=output) as staging:
        app = build(official, helper, Path(staging), engine)
        app.rename(target)
    print(f"Built {target}")


if __name__ == "__main__":
    try:
        main()
    except (OSError, KeyError, ValueError, zipfile.BadZipFile, subprocess.CalledProcessError) as error:
        sys.exit(f"Silvex V24 build failed: {error}")
