#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Build V24 Metal for Silvex 2.4.1 with both bridge libraries and their source."""
import argparse
import hashlib
import io
import json
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import struct
import sys
import tarfile
import tempfile
import zipfile

BASE = Path(__file__).resolve().parents[1]
sys.dont_write_bytecode = True
sys.path.insert(0, str(BASE / "build"))
import rebuild

NAME = "V24 Metal"
EXECUTABLE = "V24Metal"
ICON = EXECUTABLE + ".icns"
ARCHIVE = "V24-Metal-for-Silvex-2.4.1-arm64.zip"
PLIST = dict(
    CFBundleName=NAME, CFBundleDisplayName=NAME, CFBundleExecutable=EXECUTABLE,
    CFBundleIdentifier="io.github.texasforever48.v24-metal-silvex", CFBundlePackageType="APPL",
    CFBundleVersion="24", CFBundleShortVersionString="24.0", CFBundleIconFile=ICON,
    CFBundleDevelopmentRegion="en", CFBundleLocalizations=["en", "zh-Hans", "zh-Hant"],
    LSApplicationCategoryType="public.app-category.utilities", LSMinimumSystemVersion="26.4",
    LSUIElement=True, NSHighResolutionCapable=True,
    NSHumanReadableCopyright="V24 · 2026 Texasforever48 and upstream contributors · GPL-3.0-or-later",
    NSDownloadsFolderUsageDescription="Read the game, Silvex app or Apple Game Porting Toolkit disk image you selected in Downloads.",
    NSDocumentsFolderUsageDescription="Read the game, Silvex app or Apple Game Porting Toolkit disk image you selected in Documents.",
    NSDesktopFolderUsageDescription="Read the game, Silvex app or Apple Game Porting Toolkit disk image you selected on the Desktop.",
    NSRemovableVolumesUsageDescription="Read the game, Silvex app or Apple Game Porting Toolkit disk image you selected on this drive.",
)
HELPERS = ("gpu-family", "winmac-family.h", "x86_64-unix/dualsense-volume",
           "x86_64-unix/winmac-msc-worker", "x86_64-windows/winmac_metal.dll")
ENGINE = "1.3-20"
ENGINE_SHA256 = "bb0b25455b6eb849b7d725de00ac29ee63961811720e3a3d97af8bc76df13a23"
PROFILE_SHA256 = "99ab69443814ad9b0131d946fe0dbe6d230193ea154f338b8765f3779ba79292"


def command(*args):
    subprocess.run(args, cwd=BASE, check=True, env=rebuild.ENV)


SWIFT = ("app/BridgeMode.swift", "app/Hardware.swift", "app/Planning.swift", "app/Runtime.swift",
         "app/Provision.swift", "app/Toolkit.swift", "app/Setup.swift", "app/Warmup.swift", "app/main.swift")
PUBLIC = ("LICENSE","README.md","Start Here.txt","notices/NOTICE","notices/NOTICE-Silvex","notices/CHANGES.md",
          "app/README.md","app/profile.json","app/engine-pins.json","build/package.py","build/rebuild.py",
          "build/Icon.swift","build/winmac-inputs.json","build/integrate.py","PORTING.md",
          "tests/verify_install.py","tests/HardwareMatrix.swift","tests/Air.swift","tests/policy.sh",
          "tests/test_routes.py","tests/test_session.py")


def helper_hashes():
    preset = BASE / "app/profile.json"
    profile = json.loads(preset.read_bytes())
    if (rebuild.digest(preset) != PROFILE_SHA256 or len(profile) != 92
            or profile.get("WINMAC_CONSOLE") != "series-x"):
        raise ValueError("Expected the 92-entry Series X base profile")
    releases = json.loads((BASE / "app/engine-pins.json").read_bytes())
    if set(releases) != {ENGINE}:
        raise ValueError("Expected only the engine bundled with Silvex 2.4.1")
    release = releases[ENGINE]
    if (release["version"], release["silvex"], release["build"], release["archive"]) != (
            ENGINE, "2.4.1", "41", ENGINE_SHA256):
        raise ValueError("Incorrect Silvex 2.4.1 build or engine archive")
    inputs = json.loads((BASE / "build/winmac-inputs.json").read_bytes())
    for arch, name in rebuild.LIBS.items():
        if release["pins"].get("target/metal/" + name) != rebuild.STOCK[arch]:
            raise ValueError("Unexpected stock bridge in the engine pins")
    hashes = {}
    for name in HELPERS:
        key = "target/metal/" + name
        if not inputs.get(key) or release["pins"].get(key) != inputs[key]:
            raise ValueError("Engine and bridge inputs disagree for " + name)
        hashes[name] = inputs[key]
    return hashes


def optimized_sources():
    sources = rebuild.checked_sources()
    rebuild.bridge_source()  # Also check the ABI before reusing prebuilt libraries.
    inputs = ["prepare.py", "patches/README.md", "patches/manifest.json", "patches/render.patch",
              "bridge-src/README.md", "bridge-src/winmac-family.h", "tests/batch.c", "tests/policy.c",
              "tests/rt_plan.c", "tests/metal/README.md", "tests/metal/positions.h",
              "tests/metal/positions.c", "tests/metal/positions.m", "tests/metal/run.py"]
    return inputs + ["bridge-src/" + key for key in sources]


def source_files():
    files = list(PUBLIC) + list(SWIFT)
    if rebuild.optimized():
        files += optimized_sources()
    if {p.name for p in (BASE / "app").glob("*.swift")} != {Path(n).name for n in SWIFT}:
        raise ValueError("Check the worker's Swift compilation and source archive list")
    notice = (BASE / "notices/NOTICE").read_text(encoding="utf-8")
    credit = ("Contains code from WinMac by sahib453 and the WinMac contributors\n"
              "https://github.com/sahib453/WinMac")
    if credit not in notice:
        raise ValueError("Restore the two-line credit in the upstream NOTICE")
    return sorted(files)


def source_archive(file):
    with zipfile.ZipFile(file, "x") as out:
        for name in source_files():
            path = BASE / name
            if not path.is_file() or path.resolve() != path or not path.is_relative_to(BASE):
                raise ValueError(name)
            data = path.read_bytes()
            data.decode("utf-8")
            if str(BASE).encode() in data or str(Path.home()).encode() in data:
                raise ValueError("Local file path in " + name)
            add_file(out, "V24-Metal-Source/" + name, data, bool(path.stat().st_mode & 0o111))


def add_file(bundle, name, data, executable=False):
    item = zipfile.ZipInfo(name, (2026, 12, 28, 0, 0, 0))
    item.create_system = 3
    item.external_attr = (0o100755 if executable else 0o100644) << 16
    bundle.writestr(item, data, compress_type=zipfile.ZIP_DEFLATED, compresslevel=7)


def make_icon(iconset, output):
    def chunk(key, payload):
        return key.encode() + struct.pack(">I", 8+len(payload)) + payload
    body = b""
    for side, a, b in [(16,"icp4","ic11"),(32,"icp5","ic12"),(128,"ic07","ic13"),
                       (256,"ic08","ic14"),(512,"ic09","ic10")]:
        for field, suffix, scale in ((a, "", 1), (b, "@2x", 2)):
            data = (iconset / f"icon_{side}x{side}{suffix}.png").read_bytes()
            if struct.unpack(">II", data[16:24]) != (side*scale,)*2:
                raise ValueError("Icon dimensions")
            body += chunk(field, data)
    output.write_bytes(chunk("icns", body))


def stock_bridges(archive, work):
    # The pinned archive has exactly one library per architecture. Read those
    # two regular members only, never unpacking paths or executing its scripts.
    if not archive.is_file() or archive.stat().st_size != 49_177_716:
        raise ValueError("Expected the official engine 1.3-20 archive")
    data = archive.read_bytes()
    if hashlib.sha256(data).hexdigest() != ENGINE_SHA256:
        raise ValueError("Invalid engine 1.3-20 archive hash")
    wanted = {"target/metal/" + name: arch for arch, name in rebuild.LIBS.items()}
    seen = set()
    with tarfile.open(fileobj=io.BytesIO(data), mode="r|xz") as engine:
        for member in engine:
            key = member.name.removeprefix("./")
            if key not in wanted:
                continue
            arch = wanted[key]
            if key in seen or not member.isfile():
                raise ValueError("Invalid stock bridge member")
            target = work / "metal" / rebuild.LIBS[arch]
            target.parent.mkdir(parents=True)
            target.write_bytes(engine.extractfile(member).read())
            target.chmod(0o755)
            digest = rebuild.verify_library(target, arch)
            print(f"Stock {arch} Metal bridge SHA-256 {digest}", flush=True)
            seen.add(key)
    if seen != wanted.keys():
        raise ValueError("The stock engine must provide both Metal libraries")
    return work / "metal"


def package(work, verify=False, cached=None, engine_archive=None):
    optimized = rebuild.optimized()
    if optimized and engine_archive is not None:
        raise ValueError("An optimized build cannot import stock bridges.")
    if not optimized and (engine_archive is None or verify or cached is not None):
        raise ValueError("Stock mode requires --engine-archive and rejects optimized bridge options.")
    if cached:
        # These reference binaries are valid only for the original renderer.
        # Normal source builds accept new, internally consistent patch manifests.
        if (rebuild.digest(BASE / "patches/manifest.json") !=
                "62137b2b5ceccb352094002ad8f8f51e09c383ead361b99dcd5ae323ac8e4475"
                or rebuild.digest(BASE / "build/winmac-inputs.json") !=
                "fd2b537266b61d0de554bc897f72eaab5ba64196e9b16c275fe9915fb364b997"):
            raise ValueError("Bridge inputs changed. Build from source without --verified-metal.")
    hashes = helper_hashes()
    package = work / (NAME + ".app")
    contents = package / "Contents"
    frameworks, resources, executable = (contents / k for k in ("Frameworks", "Resources", "MacOS"))
    for directory in (frameworks, resources, executable):
        directory.mkdir(parents=True)
    # Reject missing or changed inputs before invoking a compiler.
    source_archive(resources / "Source.zip")
    if optimized:
        metal = cached or rebuild.compile_bridges(work, verify)
    else:
        metal = stock_bridges(engine_archive, work)
    (contents / "Info.plist").write_bytes(plistlib.dumps(PLIST))
    shutil.copyfile(BASE / "LICENSE", resources / "LICENSE")
    for name in ("NOTICE", "NOTICE-Silvex", "CHANGES.md"):
        shutil.copyfile(BASE / "notices" / name, resources / name)
    shutil.copyfile(BASE / "app/profile.json", resources / "profile.json")
    shutil.copyfile(BASE / "app/engine-pins.json", resources / "engine-pins.json")
    hashes["profile.json"] = rebuild.digest(resources / "profile.json")
    for arch, name in rebuild.LIBS.items():
        file = frameworks / Path(name).name
        if cached:
            rebuild.verify_library(metal / name, arch, verify_reference=True)
        shutil.copyfile(metal / name, file)
        file.chmod(0o755)
        hashes[name] = rebuild.verify_library(file, arch, verify or cached is not None)
    (resources / "manifest.json").write_text(json.dumps(hashes, sort_keys=True, indent=2) + "\n")
    swift = ["/usr/bin/swiftc", "-swift-version", "5", "-j", "1", "-whole-module-optimization", "-num-threads", "1", "-Osize", "-target", "arm64-apple-macosx26.4",
             "-module-cache-path", work / "swift-cache", "-file-prefix-map", str(BASE) + "=."]
    iconset = work / (EXECUTABLE + ".iconset")
    iconset.mkdir()
    # The artwork tool runs on the builder. Only the embedded runtime needs 26.4.
    artwork = ["arm64-apple-macosx15.0" if arg == "arm64-apple-macosx26.4" else arg for arg in swift]
    command(*artwork, "build/Icon.swift", "-o", work / "icon")
    command(work / "icon", iconset)
    make_icon(iconset, resources / ICON)
    # Bind the verified products to this build. Different SDKs may emit
    # different code, but a changed library and edited manifest must fail.
    pin = work / "BuildManifest.swift"
    digest = rebuild.digest(resources / "manifest.json")
    engine_pin = rebuild.digest(resources / "engine-pins.json")
    pin.write_text(f'let builtManifest = "{digest}"\nlet builtEnginePins = "{engine_pin}"\n')
    command(*swift, *SWIFT, pin, "-file-prefix-map", str(work) + "=.",
            "-framework", "IOKit", "-o", executable / EXECUTABLE)
    command("/usr/bin/codesign", "--force", "--sign", "-", "--timestamp=none", package)
    command("/usr/bin/codesign", "--verify", "--strict", "--deep", package)
    return package


def archive(app, output):
    # Only regular files built above. No resource forks, host paths or Finder metadata.
    with zipfile.ZipFile(output, "x", compression=zipfile.ZIP_DEFLATED, compresslevel=9) as bundle:
        add_file(bundle, "Start Here.txt", (BASE / "Start Here.txt").read_bytes())
        for path in sorted(app.rglob("*")):
            if path.is_symlink():
                raise ValueError("Unexpected symlink")
            if path.is_dir():
                continue
            data = path.read_bytes()
            rebuild.check_host_paths(data, path.name, BASE)
            name = path.relative_to(app.parent).as_posix()
            add_file(bundle, name, data, path.parent.name in ("MacOS", "Frameworks"))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path, required=True, help="New directory for the app and ZIP")
    parser.add_argument("--verify-reference", action="store_true", help="Require the reference V24 Metal bridge hashes.")
    parser.add_argument("--verified-metal", type=Path, help="Local smoke only. Require both optimized reference libraries.")
    parser.add_argument("--engine-archive", type=Path, help="Stock mode only. Official engine 1.3-20 Engine.tar.xz.")
    args = parser.parse_args()
    if os.path.lexists(args.output):
        parser.error("Choose a new output directory.")
    out = args.output.resolve()
    if any((p / ".winmac-root").exists() or (p / "game_scarlett_master.exe").exists() for p in out.parents):
        parser.error("Build outside the engine and game.")
    rebuild.toolchain()
    out.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=out.parent, prefix=".package-") as tmp:
        work = Path(tmp)
        app = package(work, args.verify_reference, args.verified_metal.resolve() if args.verified_metal else None,
                      args.engine_archive.expanduser().resolve(strict=True) if args.engine_archive else None)
        finish = work / "finished"
        finish.mkdir()
        archive(app, finish / ARCHIVE)
        app.rename(finish / app.name)
        finish.rename(out)
    print(f"Packaged {out / ARCHIVE}")


if __name__ == "__main__":
    try:
        main()
    except (OSError, KeyError, ValueError, tarfile.TarError, subprocess.CalledProcessError) as error:
        sys.exit(f"Worker packaging failed: {error}")
