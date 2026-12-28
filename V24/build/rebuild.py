#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Verify the selected Silvex 2.4.1 bridge libraries."""
import hashlib
import os
from pathlib import Path
import re
import struct
import subprocess
import sys


HERE = Path(__file__).resolve()
LIBS = {"x86_64": "x86_64-unix/winmac_metal.so", "arm64": "arm64-unix/winmac_metal.dylib"}
# Original signed libraries in the official engine 1.3-20 archive.
STOCK = {
    "x86_64": "e2edbd2b849d52dc5af3a56f0f908f8162b1394e9d4377557fab518bf8dfab9a",
    "arm64": "67ed5adfe60b4d63ae6adca5ff32b63df5c47b908907ff99d629c2e4b917d7cf",
}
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


def toolchain():
    if sys.platform != "darwin":
        raise ValueError("Building V24 requires macOS and Apple Command Line Tools.")
    sdk = subprocess.check_output(["/usr/bin/xcrun", "--no-cache", "--sdk", "macosx",
                                   "--show-sdk-version"], env=ENV, text=True).strip()
    if int(sdk.split(".")[0]) < 26:
        raise ValueError("Metal 4 requires a macOS 26 or newer SDK.")
    clang = subprocess.check_output(["/usr/bin/clang", "--version"], env=ENV, text=True)
    return sdk, clang.splitlines()[0]


def verify_library(binary, arch):
    if binary.resolve() != binary or not binary.is_file():
        raise ValueError(f"Missing or redirected {arch} bridge")
    data = binary.read_bytes()
    # Each bridge is a thin, little-endian MH_DYLIB, including the Wine .so.
    cpu = {"x86_64": 0x01000007, "arm64": 0x0100000C}[arch]
    if len(data) < 32 or struct.unpack_from("<II4xI", data) != (0xFEEDFACF, cpu, 6):
        raise ValueError(f"Expected a {arch} Mach-O dynamic library")
    sha = hashlib.sha256(data).hexdigest()
    if optimized() or sha != STOCK[arch]:
        raise ValueError(f"Expected the official 1.3-20 {arch} Metal bridge")
    subprocess.run(["/usr/bin/codesign", "--verify", "--strict", binary], env=ENV, check=True)
    symbols = subprocess.check_output(["/usr/bin/nm", "-gU", binary], env=ENV)
    if b"___wine_unix_call_funcs" not in symbols.split():
        raise ValueError(f"Missing Wine entry points in {arch}.")
    return sha
