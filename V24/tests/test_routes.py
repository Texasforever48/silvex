#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Exercise the two Silvex preset paths through the real WinMac 1.3-20 shell scripts.

Run with the unpacked 1.3-20 release as the sole argument. Only pinned text is
read from that directory. All commands run in a new tree with an empty title,
a simulated planner and a recorder in place of the Wine/build entry point.
"""
import argparse
import hashlib
import json
from pathlib import Path
import plistlib
import subprocess
import tempfile


ROOT = Path(__file__).resolve().parents[2]
ENGINE = "1.3-20"
SCRIPTS = ("repro-native.sh", "play-main-mac.sh", "rays.sh", "rays-compute.sh", "sets/16gb.txt")
STOP = "#!/bin/sh\nexit 98\n"
RECORD = r'''#!/bin/bash
set -euC
out="$TMPDIR/record.${WINMAC_PREWARM:-0}"
printf '%s\0' "$@" > "$out.args"
for key in RAYS WINE WINEPREFIX WINEDLLPATH "${!WINMAC_@}" "${!SILVEX_@}"; do
    printf '%s=%s\0' "$key" "${!key-}"
done > "$out.env"
[[ "${WINMAC_PREWARM:-0}" != "${FAIL_STAGE:-none}" ]] || exit 42
'''
PLANNER = r'''#!/bin/sh
set -eu
[ "$#" = 1 ] && [ "$1" = --shell-plan ] || exit 97
printf '%s %s\n' "${SILVEX_RAYS:-0}" "${SILVEX_FG:-preset}" >> "$TMPDIR/requests"
if [ -f "$TMPDIR/blocked" ]; then echo 'Session blocked' >&2; exit 1; fi
if [ -f "$TMPDIR/record.recent.args" ] && [ -f "$TMPDIR/after" ]; then
    cat "$TMPDIR/after"
else
    cat "$TMPDIR/plan"
fi
'''
LIGHT = """WINMAC_CONSOLE=series-x
RAYS=0
WINMAC_METAL4_CMD=0
WINMAC_MTL4_FX=0
WINMAC_FIDELITYFX_METALFX=spatial
WINMAC_SET=16gb
WINMAC_METAL_RT_POSITIONS_MB=
SILVEX_FANLESS=1
WINMAC_PREWARM_JOBS=1
WINMAC_KEPT_MIPS_MB=0
WINMAC_METALFX_FG=0
WINMAC_NATIVE_ATOMICS=0"""
TRACING = """WINMAC_CONSOLE=series-x
RAYS=1
WINMAC_METAL4_CMD=1
WINMAC_MTL4_FX=1
WINMAC_FIDELITYFX_METALFX=temporal
WINMAC_SET=
WINMAC_METAL_RT_POSITIONS_MB=512
SILVEX_FANLESS=0
WINMAC_PREWARM_JOBS=2
WINMAC_METAL_RT_OVERLAP=1
WINMAC_METAL_RT_FAST_TRACE=2
WINMAC_METAL_RT_TOP_REFIT=0"""
TRACING_16 = """WINMAC_CONSOLE=series-x
RAYS=1
WINMAC_METAL4_CMD=1
WINMAC_MTL4_FX=1
WINMAC_FIDELITYFX_METALFX=temporal
WINMAC_SET=16gb
WINMAC_METAL_RT_POSITIONS_MB=512
SILVEX_FANLESS=1
WINMAC_PREWARM_JOBS=1
WINMAC_KEPT_MIPS_MB=0
WINMAC_METAL_RT_OVERLAP=0
WINMAC_METAL_RT_FAST_TRACE=0
WINMAC_SPILL_SHADERS=1
WINMAC_GRAPHICS_BUDGET_MS=500
WINMAC_COMPUTE_BUDGET_MS=500
WINMAC_METAL_RT_TOP_REFIT=0"""
STALE = dict(WINMAC_CONSOLE="series-s", WINMAC_SET="16gb", RAYS="1", WINMAC_RAY_QUERIES="1",
             WINMAC_METAL_RT="only", WINMAC_METAL_RT_FAST_TRACE="2", WINMAC_METAL_RT_OVERLAP="1",
             WINMAC_METAL_RT_TOP_REFIT="12", WINMAC_METAL_RT_POSITIONS_MB="512",
             WINMAC_RT_PACK="1", WINMAC_NATIVE_RT_BATCH="1", WINMAC_RT_FLOAT3="1",
             WINMAC_ALPHA_LIGHT="", WINMAC_AMBIENT="", WINMAC_RAY_SKIP="0")


def require(condition, message):
    if not condition:
        raise AssertionError(message)


def put(path, data=b"", executable=False):
    path.parent.mkdir(parents=True, exist_ok=True)
    with path.open("xb") as stream:
        stream.write(data.encode() if isinstance(data, str) else data)
    path.chmod(0o700 if executable else 0o600)


def inputs(engine):
    pins = json.loads((ROOT / "V24/app/engine-pins.json").read_bytes())[ENGINE]["pins"]
    result = {}
    for name in SCRIPTS:
        rel = "tools/macos/" + name
        data = (engine / rel).read_bytes()
        require(hashlib.sha256(data).hexdigest() == pins[rel], "Unexpected launch script " + rel)
        result[rel] = data
    return result


def records(path):
    raw = path.read_bytes()
    require(raw.endswith(b"\0"), "Incomplete handoff")
    return raw[:-1].decode().split("\0")


class Fixture:
    def __init__(self, root, scripts, modern=True, plan=None, engine=None, identifier=None):
        self.root = root
        self.engine = engine or root / "Local Engine"
        self.exe = root / "Local Folder/Test.exe"
        self.host = root / "Test Silvex.app/Contents"
        self.launcher = self.host / "Resources/Play Silvex.command"
        self.helper = self.host / "Helpers/V24 Metal.app/Contents/MacOS/V24Metal"
        if identifier is not None:
            put(self.host / "Info.plist", plistlib.dumps({"CFBundleIdentifier": identifier}))
        put(self.launcher, (ROOT / self.launcher.name).read_bytes())
        put(self.launcher.parent / "stack.zsh", (ROOT / "stack.zsh").read_bytes())
        put(self.exe)
        if plan is not None:
            put(self.helper, PLANNER, True)
            put(root / "plan", plan)
        for rel, data in scripts.items():
            put(self.engine / rel, data, rel.endswith(".sh"))
        put(self.engine / ".winmac-root")
        put(self.engine / ".silvex-prebuilt", ENGINE + "\n")
        if modern:
            put(self.engine / ".silvex-next")
        put(self.engine / "tools/macos/winmac.sh", RECORD, True)
        put(self.engine / "tools/macos/saves-folder.sh", STOP if engine else
            '#!/bin/sh\nmkdir -p "$HOME/Saves"\necho "$HOME/Saves"\n', True)
        put(self.engine / "target/metal/gpu-family", "#!/bin/sh\necho 1010\n", True)
        put(self.engine / "target/metal/x86_64-unix/winmac_metal.so",
            "SILVEX_SHADER_STATUS SILVEX_BINARY_ARCHIVE SILVEX_PRESENT_HZ")
        put(self.engine / "target/metal/x86_64-windows/winmac_metal.dll")
        put(self.engine / "target/metal/arm64-unix/winmac_metal.dylib")
        put(self.engine / "target/x86_64-pc-windows-gnullvm/release/winmac.exe")
        (self.engine / "target/wine-cx/lib/external/D3DMetal.framework").mkdir(parents=True)
        for name in ("target/wine-cx/bin/wine", "target/release/winmac"):
            put(self.engine / name, STOP, True)

    def run(self, label, choice="2", stages=("0",), error=None, **settings):
        env = dict(HOME=str(self.root), TMPDIR=str(self.root), LANG="C", PATH="/usr/bin:/bin:/usr/sbin:/sbin",
                   WINMAC_ROOT=str(self.engine), WINMAC_METAL_CACHE=str(self.root / "Metal Cache"),
                   WINMAC_SUPPORT_DIR=str(self.root / "Support"), SILVEX_FREE_KB="9000000",
                   SILVEX_PREPARE="0", SILVEX_PRESENT_HZ="0", WINMAC_PREWARM="0")
        env.update(settings)
        require(self.exe.stat().st_size == 0 and not self.exe.stat().st_mode & 0o111, "Expected empty title")
        require((self.engine / "tools/macos/winmac.sh").read_text() == RECORD, "Missing final recorder")
        for old in self.root.glob("record.*"):
            old.unlink()
        result = subprocess.run(["/bin/zsh", "-f", self.launcher, choice, self.exe], cwd=self.root,
                                stdin=subprocess.DEVNULL, env=env, capture_output=True, timeout=25, text=True)
        require(result.returncode == 0 if not error else result.returncode > 0 and error in result.stderr,
                f"{label} returned {result.returncode}\n{result.stdout}\n{result.stderr}")
        found = {p.name.split(".")[1] for p in self.root.glob("record.*.args")}
        require(set(stages) == found, f"{label} unexpected stages {found}")
        first = None
        for stage in stages:
            args = records(self.root / f"record.{stage}.args")
            expected = ["run", "--execute", "Z:" + str(self.exe).replace("/", "\\"), "--console", "series-x"]
            require(args == expected, f"{label}/{stage} unexpected argv {args}")
            values = dict(row.split("=", 1) for row in records(self.root / f"record.{stage}.env"))
            require(values["WINMAC_CONSOLE"] == "series-x" and values["WINMAC_GPU"] == "metal", label)
            stock = self.engine / "target/metal"
            require(Path(values["WINEDLLPATH"].split(":")[0]).resolve() == stock and
                    Path(values["WINMAC_METAL_DYLIB"]).resolve() == stock / "arm64-unix/winmac_metal.dylib",
                    "Manual launch must use both engine libraries")
            if stage != "0" and "WINMAC_PREWARM_JOBS" in values:
                jobs = values["WINMAC_PREWARM_JOBS"]
                require(values["WINMAC_METAL_COMPILER_JOBS"] == jobs, "Compiler budget lost")
                require(jobs != "1" or values["WINMAC_MSC_WORKERS"] == "1", "Worker budget lost")
            if stage == "0":
                require("WINMAC_METAL_COMPILER_JOBS" not in values and "WINMAC_MSC_WORKERS" not in values,
                        "Warmup-only overrides leaked into play")
            preparation = {"WINMAC_PREWARM", "WINMAC_PREWARM_WINDOW", "WINMAC_METAL_COMPILER_JOBS", "WINMAC_MSC_WORKERS"}
            comparable = {k: v for k, v in values.items() if k not in preparation}
            if first is not None:
                diff = {k: (first.get(k), comparable.get(k)) for k in first.keys() | comparable.keys()
                        if first.get(k) != comparable.get(k)}
                require(not diff, f"{label} changed between {stages[0]} and {stage}: {diff}")
            first = comparable
        require(not (self.engine / "target/wineprefix-play").exists(), "Wine prefix unexpectedly created")
        print("PASS", label, " ".join(stages) if stages else "rejected before startup")
        return first


def check_lighting(values, tracing):
    expected = dict(RAYS="1", WINMAC_RAY_QUERIES="1", WINMAC_METAL_RT="only", WINMAC_RAY_SKIP="0",
                    WINMAC_ALPHA_LIGHT="", WINMAC_AMBIENT="") if tracing else dict(
        RAYS="0", WINMAC_RAY_QUERIES="0", WINMAC_RAY_SKIP="activate,shadow",
        WINMAC_ALPHA_LIGHT="0", WINMAC_AMBIENT="estimate")
    require(expected.items() <= values.items() and values["WINMAC_WATER_FIX"] == "1", "Lighting mismatch")
    if not tracing:
        # WINMAC_METAL_RT_COMPRESS is render-target compression, independent of ray tracing.
        require(not any(k.startswith("WINMAC_METAL_RT") and k != "WINMAC_METAL_RT_COMPRESS"
                        for k in values), "A hardware ray option leaked into estimated lighting")
        for name in ("WINMAC_NATIVE_RT_BATCH", "WINMAC_RT_PACK", "WINMAC_RT_FLOAT3"):
            require(values.get(name, "0") == "0", name + " remained enabled")


def check_managed(root, scripts, identifier, official):
    # Give every host the same bundle filename. Only its identifier selects a library.
    support = root / "Library/Application Support" / ("Silvex" if official else "Silvex-V24-Fork")
    session = support if official else support / "session"
    engine = support / "Engines" / ("WinMac-1.3" if official else "WinMac-" + ENGINE)
    fixture = Fixture(root, scripts, engine=engine, identifier=identifier, plan=LIGHT)
    previous = support / "Engines/WinMac-1.2"
    put(previous / "target/wineprefix-play/original", "untouched")
    if not official:
        put(support / "Engines/WinMac-1.3/.silvex-prebuilt", "earlier build")
    put(session / "Saves/original", "untouched")
    label = "managed " + (identifier or "no bundle identifier")
    # The app supplies an absolute path. Direct invocation must resolve the same one.
    for selection in (str(engine), ""):
        result = fixture.run(label + (" explicit" if selection else " default"),
                             WINMAC_ROOT=selection, SILVEX_OLD_ENGINE=str(previous),
                             WINMAC_SAVES_FOLDER="1", WINMAC_DATA_DIR="stale", SILVEX_BUTTONS="BAXYLR")
        data = "Z:" + str(session / "Saves").replace("/", "\\")
        expected = dict(WINMAC_SUPPORT_DIR=str(session), WINMAC_METAL_CACHE=str(support / "MetalCache"),
                        WINMAC_CACHE_DIR=str(session / "Cache-series-x-m0-spatial-r0"),
                        WINMAC_DATA_DIR=data, WINMAC_CONTROLS_FILE=data + "\\controls.ini", WINMAC_SAVES_FOLDER="0",
                        WINE=str(engine / "target/wine-cx/bin/wine"), WINEPREFIX=str(engine / "target/wineprefix-play"))
        require(expected.items() <= result.items(), f"{label} selected the wrong runtime directories")
    require((session / "Saves/controls.ini").is_file(), "Controls missing from the selected library")
    require((session / "Saves/original").read_text() == "untouched"
            and (previous / "target/wineprefix-play/original").read_text() == "untouched",
            "Managed saves changed")
    other = support.with_name("Silvex-V24-Fork" if official else "Silvex")
    require(not other.exists(), "Touched another library")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("engine", type=Path, help=f"Unpacked official {ENGINE} prebuilt release")
    scripts = inputs(parser.parse_args().engine)
    with tempfile.TemporaryDirectory(prefix="Silvex routes ") as folder:
        tmp = Path(folder).resolve()
        check_managed(tmp / "official", scripts, "io.github.zidhuship.Silvex", True)
        check_managed(tmp / "private", scripts, "io.github.texasforever48.silvex.v24", False)
        check_managed(tmp / "standalone", scripts, None, False)
        old = Fixture(tmp / "legacy", scripts, modern=False)
        check_lighting(old.run("older preset and empty console", WINMAC_CONSOLE=""), False)
        check_lighting(old.run("restored older preset", "3", SILVEX_SAVED_ID="1", **STALE), False)
        cli = Fixture(tmp / "cli", scripts)
        check_lighting(cli.run("plain CLI"), False)
        saved = dict(SILVEX_SAVED_ID="1", SILVEX_PREPARE="all", SILVEX_FG="0", SILVEX_SCALE="58",
                     SILVEX_DRAW="63", SILVEX_OUTPUT="1664x936", SILVEX_WATER="1")
        warm = ("pipelines", "recent", "0")
        first = cli.run("first preparation", "8", warm, **saved, **STALE)
        again = cli.run("cached preparation", "8", ("recent", "0"), **saved, **STALE)
        require(first == again, "Cache hit changed the play environment")
        check_lighting(first, False)
        require(first["WINMAC_SET"] == "16gb" and first["WINMAC_METAL_BUF_HEAP_MB"] == "64", "16gb lost")
        require(first["WINMAC_OUTPUT"] == "1664x936" and first["WINMAC_DRAW_SCALE"] == "0.63"
                and first["WINMAC_UPSCALER_MODE"] == "58%" and first["WINMAC_WATER_WAVES"] == "2",
                "Manual choices lost")
        cli.run("invalid ray request", stages=(), error="Invalid ray tracing", SILVEX_RAYS="2")
        cli.run("shader failure fallback", stages=("recent", "0"), FAIL_STAGE="recent", SILVEX_PREPARE="1")

        light = Fixture(tmp / "light", scripts, plan=LIGHT)
        low = light.run("unsupported manual RT and stale S", "7", warm, **saved, **STALE, SILVEX_RAYS="1")
        check_lighting(low, False)
        require(low["WINMAC_KEPT_MIPS_MB"] == "0" and low["WINMAC_METAL4_CMD"] == "0"
                and low["WINMAC_FIDELITYFX_METALFX"] == "spatial" and low["WINMAC_METALFX_FG"] == "0"
                and low["WINMAC_PREWARM_JOBS"] == "1",
                "16gb or downstream defaults overrode the plan")
        require((light.root / "requests").read_text().splitlines() == ["1 0", "1 0"],
                "Initial planning and the post-warmup check must use the same manual choices")
        compact = Fixture(tmp / "16gb", scripts, plan=TRACING_16)
        stable = compact.run("16 GiB with supported RT", "7", warm, **saved, SILVEX_RAYS="1",
                             SILVEX_EXPECTED_PLAN=TRACING_16, WINMAC_KEPT_MIPS_MB="320")
        check_lighting(stable, True)
        require(stable["WINMAC_METAL_RT_POSITIONS_MB"] == "512" and stable["WINMAC_SET"] == "16gb"
                and stable["WINMAC_KEPT_MIPS_MB"] == "320" and stable["WINMAC_METAL_BUF_HEAP_MB"] == "64"
                and stable["WINMAC_PREWARM_JOBS"] == "1", "16 GiB budget changed RT, concurrency or manual mip limit")
        require(stable["WINMAC_METAL_RT_OVERLAP"] == stable["WINMAC_METAL_RT_FAST_TRACE"] == "0"
                and stable["WINMAC_GRAPHICS_BUDGET_MS"] == stable["WINMAC_COMPUTE_BUDGET_MS"] == "500"
                and stable["WINMAC_SPILL_SHADERS"] == "1", "Stale RT settings or 16gb budgets replaced the plan")
        compact.run("drift since host preflight", stages=(), error="changed", SILVEX_EXPECTED_PLAN=LIGHT)
        full = Fixture(tmp / "full", scripts, plan=TRACING)
        rt = full.run("capable manual RT", "7", warm, **saved, **STALE, SILVEX_RAYS="1")
        check_lighting(rt, True)
        require(not rt.get("WINMAC_SET") and rt["WINMAC_PREWARM_JOBS"] == "2"
                and rt["WINMAC_METAL_RT_POSITIONS_MB"] == "512"
                and rt["WINMAC_METAL_RT_OVERLAP"] == "1" and rt["WINMAC_METAL_RT_FAST_TRACE"] == "2"
                and rt["WINMAC_METAL_RT_TOP_REFIT"] == "0", "Forced RT refit or stale memory set")
        put(full.root / "after", LIGHT)
        full.run("changed after preparation", "7", ("recent",), error="changed", **saved, SILVEX_RAYS="1")
        put(full.root / "blocked")
        full.run("blocked planner", stages=(), error="Session blocked")
        for i, invalid in enumerate((LIGHT.replace("series-x", "series-s"), LIGHT + "\nRAYS=1",
                                     LIGHT + "\nPATH=/tmp", LIGHT.replace("RAYS=0\n", ""))):
            bad = Fixture(tmp / f"bad{i}", scripts, plan=invalid)
            bad.run(f"invalid helper reply {i+1}", stages=(), error="Invalid hardware plan")


if __name__ == "__main__":
    main()
