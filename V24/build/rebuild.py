#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Verify the selected Silvex 2.4.1 bridge or rebuild the optimized libraries."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import struct
import subprocess
import sys
import tempfile


HERE = Path(__file__).resolve()
SOURCE = HERE.parents[1] / "bridge-src"
BRIDGE = "tools/macos/metal-bridge.sh"
LIBS = {"x86_64": "x86_64-unix/winmac_metal.so", "arm64": "arm64-unix/winmac_metal.dylib"}
# Original signed libraries in the official engine 1.3-20 archive.
STOCK = {
    "x86_64": "e2edbd2b849d52dc5af3a56f0f908f8162b1394e9d4377557fab518bf8dfab9a",
    "arm64": "67ed5adfe60b4d63ae6adca5ff32b63df5c47b908907ff99d629c2e4b917d7cf",
}
# Silvex 2.4.1 (engine 1.3-20), crates/winmac-gpu/src/metal/bridge.rs.
# Wine dispatches by index. The old 31-entry table is incompatible.
ABI = 42
ENTRIES = (
    "init_ct", "nop_ct", "make_layer_ct", "present_ct", "wrap_ct", "release_handle_ct",
    "make_pipeline_ct", "submit_ct", "wait_serial_ct", "make_texture_ct", "make_sampler_ct",
    "texture_region_ct", "make_graphics_ct", "make_depth_ct", "make_view_ct", "make_buffer_view_ct",
    "make_buffer_ct", "resident_ct", "panel_ct", "set_thread_qos", "memory", "placed",
    "structure", "poll_mouse", "flush_archive", "wm_dualsense_call", "archive_stats",
    "bridge_vm_remap", "vm_detach", "host_memory", "hdr_display", "memory_writable",
)
# The ad-hoc signatures and Mach-O contents can change with a different SDK or compiler.
REFERENCE = {
    "x86_64": "8865edea434af70c142e4b934a2d873dcc1e72a2d1783cf0569b3b07c6d989b6",
    "arm64": "17ab9abc9a5eb3a50c54ba87fcb825e408483020ae989e77a445aa627221b024",
}
FRAMEWORKS = ("IOKit", "CoreAudio", "GameController", "CoreHaptics", "Metal", "MetalFX",
              "QuartzCore", "Foundation", "AppKit")
# Ignore unrelated include paths and linker flags in the user's shell.
ENV = {k: os.environ[k] for k in ("HOME", "TMPDIR", "DEVELOPER_DIR") if k in os.environ}
ENV["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin"


def digest(file):
    return hashlib.sha256(file.read_bytes()).hexdigest()


def optimized():
    # One reviewed source of truth for the compiler, the package and the session.
    # A missing or malformed selector must never choose a different renderer.
    mode = HERE.parents[1] / "app/BridgeMode.swift"
    if mode.resolve() != mode:
        raise ValueError("Redirected BridgeMode.swift")
    source = re.sub(r"//[^\n]*", "", mode.read_text(encoding="utf-8"))
    match = re.fullmatch(r"\s*enum\s+BridgeMode\s*\{\s*static\s+let\s+optimized"
                         r"\s*(?::\s*Bool\s*)?=\s*(true|false)\s*\}\s*", source)
    if not match:
        raise ValueError("BridgeMode.swift must contain a single literal optimized flag.")
    return match[1] == "true"


def check_host_paths(data, name, *paths):
    # The upstream release anonymizes its own source prefix in these two signed
    # libraries. Exempt only the exact placeholder in byte-identical stock files.
    if hashlib.sha256(data).hexdigest() in STOCK.values():
        data = data.replace(b"/Users/________/", b"")
    if any(marker in data for marker in (b"/Users/", b"/private/var/folders/", *map(os.fsencode, paths))):
        raise ValueError(f"Local build path in {name}")


def checked_sources():
    # Check both directory roots before traversing or reading generated files.
    tools = SOURCE / "tools"
    if SOURCE.is_symlink() or tools.is_symlink() or not tools.is_dir():
        raise ValueError("Missing or redirected bridge inputs. Run V24/prepare.py first.")
    header = SOURCE / "winmac-family.h"
    if header.is_symlink() or not header.is_file():
        raise ValueError("Missing or redirected GPU-family header")
    files = list(tools.rglob("*"))
    if any(p.is_symlink() or not (p.is_file() or p.is_dir()) for p in files):
        raise ValueError("Unexpected entry in bridge source tree")

    base = HERE.parents[1]
    changes = json.loads((base / "patches/manifest.json").read_bytes())
    original = json.loads((base / "build/winmac-inputs.json").read_bytes())
    sources = {**changes["sources"], **{k: v for k, v in original.items() if k.startswith("tools/")}}
    if (not changes["sources"] or changes["sources"].keys() != changes["original"].keys()
            or digest(base / "patches/render.patch") != changes["patch"]):
        raise ValueError("Check the rendering patch")
    if digest(header) != original["target/metal/winmac-family.h"]:
        raise ValueError("Unexpected GPU-family header")
    actual = {p.relative_to(SOURCE).as_posix() for p in files if p.is_file()}
    if set(sources) != actual or set(original).intersection(changes["sources"]):
        raise ValueError("The modified and unchanged source lists must cover the bridge exactly once.")
    for name, expected in sources.items():
        if digest(SOURCE / name) != expected:
            raise ValueError("Bridge source mismatch: " + name)
    return sources


def bridge_source():
    if not optimized():
        raise ValueError("The stock configuration must use the pinned engine archive.")
    # Extract the upstream Objective-C here document without executing any shell code.
    script = (SOURCE / BRIDGE).read_text(encoding="utf-8")
    start = script.index("<<'OBJC'\n") + len("<<'OBJC'\n")
    native = script[start:script.index("\nOBJC\n", start) + 1]
    abi = re.findall(r"^#define\s+ABI\s+(\d+)\s*$", native, re.MULTILINE)
    table = re.search(r"__wine_unix_call_funcs\[\]\s*=\s*\{([^}]*)\};", native)
    entries = () if not table else tuple(name.strip() for name in table[1].split(",") if name.strip())
    if abi != [str(ABI)] or entries != ENTRIES:
        raise ValueError("Silvex 2.4.1 requires ABI 42 with the 32 ordered Wine entries.")
    family = script.split("<<'HEADER'\n", 1)[1].split("\nHEADER\n", 1)[0] + "\n"
    if family.encode() != (SOURCE / "winmac-family.h").read_bytes():
        raise ValueError("The bundled GPU family header differs from the bridge source.")
    return native.encode()


def toolchain():
    if sys.platform != "darwin":
        raise ValueError("Building V24 requires macOS and Apple Command Line Tools.")
    sdk = subprocess.check_output(["/usr/bin/xcrun", "--no-cache", "--sdk", "macosx",
                                   "--show-sdk-version"], env=ENV, text=True).strip()
    if int(sdk.split(".")[0]) < 26:
        raise ValueError("Metal 4 requires a macOS 26 or newer SDK.")
    clang = subprocess.check_output(["/usr/bin/clang", "--version"], env=ENV, text=True)
    return sdk, clang.splitlines()[0]


def verify_library(binary, arch, verify_reference=False):
    if binary.resolve() != binary or not binary.is_file():
        raise ValueError(f"Missing or redirected {arch} bridge")
    data = binary.read_bytes()
    # Each bridge is a thin, little-endian MH_DYLIB, including the Wine .so.
    cpu = {"x86_64": 0x01000007, "arm64": 0x0100000C}[arch]
    if len(data) < 32 or struct.unpack_from("<II4xI", data) != (0xFEEDFACF, cpu, 6):
        raise ValueError(f"Expected a {arch} Mach-O dynamic library")
    sha = hashlib.sha256(data).hexdigest()
    if (sha == STOCK[arch]) == optimized():
        raise ValueError(f"Unexpected {arch} bridge for this BridgeMode.swift")
    if verify_reference and sha != REFERENCE[arch]:
        raise ValueError(f"{arch} SHA-256 differs from the V24 Metal reference.")
    subprocess.run(["/usr/bin/codesign", "--verify", "--strict", binary], env=ENV, check=True)
    symbols = subprocess.check_output(["/usr/bin/nm", "-gU", binary], env=ENV)
    if b"___wine_unix_call_funcs" not in symbols.split():
        raise ValueError(f"Missing Wine entry points in {arch}.")
    return sha


def compile_library(work, arch, name, verify_reference):
    bridge = Path("tools/metal/bridge")
    binary = work / "metal" / name
    binary.parent.mkdir(parents=True)
    flags = ["/usr/bin/clang", "-include", "winmac-family.h", "-arch", arch,
             "-mmacosx-version-min=15.0", "-O2", "-fobjc-arc", "-fvisibility=hidden",
             "-iquote", bridge.parent / "frame-replay", "-iquote", bridge, "-I", bridge,
             "-I", ".", "-Wall", "-Wno-unused-function", "-DWM_USB_AUDIO_TRIAL"]
    subprocess.run(flags + ["-dynamiclib", "-install_name", "@rpath/" + binary.name, "-o",
                            binary, bridge / "dualsense.m", work / "bridge.m"] +
                   [arg for fw in FRAMEWORKS for arg in ("-framework", fw)], cwd=SOURCE, env=ENV, check=True)
    subprocess.run(["/usr/bin/codesign", "-s", "-", "-f", "--timestamp=none", binary], env=ENV, check=True)
    return verify_library(binary, arch, verify_reference)


def compile_bridges(work, verify_reference=False):
    checked_sources()
    (work / "bridge.m").write_bytes(bridge_source())
    for arch, name in LIBS.items():
        sha = compile_library(work, arch, name, verify_reference)
        print(f"{arch} Metal bridge SHA-256 {sha}", flush=True)
    return work / "metal"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", required=True, type=Path, help="New directory for the two bridge libraries.")
    parser.add_argument("--verify-reference", action="store_true",
                        help="Require byte-for-byte agreement with the published V24 libraries.")
    args = parser.parse_args()
    if not optimized():
        parser.error("Package the stock bridges with package.py --engine-archive.")
    os.umask(0o077)
    output = args.output.expanduser()
    if os.path.lexists(output):
        raise ValueError("Choose a new output directory.")
    output = output.resolve()
    if SOURCE in output.parents or any((p / ".winmac-root").exists() or
                                      (p / ".silvex-prebuilt").exists() for p in output.parents):
        raise ValueError("Build outside the source and engine directories.")
    sdk, compiler = toolchain()
    print(f"{compiler}, macOS SDK {sdk}", flush=True)
    output.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=output.parent, prefix=".v24-") as tmp:
        new = compile_bridges(Path(tmp), args.verify_reference)
        new.rename(output)
    print(f"V24 libraries ready in {output}")


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        sys.exit(f"V24 rebuild failed: {error}")
