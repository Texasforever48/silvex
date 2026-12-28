#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Verify a release or private Series X app and its staged session entirely offline."""
import argparse
import base64
import fcntl
import importlib.util
import json
from pathlib import Path
import shutil
import subprocess
import tempfile


def local(name, folder=Path(__file__).resolve().parent):
    spec = importlib.util.spec_from_file_location(name, folder / (name + ".py"))
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


v = local("verify_install")
r = local("test_routes")
rebuild = local("rebuild", Path(__file__).resolve().parents[1] / "build")
check = v.verify
DLL = "x86_64-windows/winmac_metal.dll"


def read_app(app, temp, flag, *args, reject=False, env=None):
    check(flag in {"--plan", "--inspect-session", "--shell-plan", "--host-plan", "--check-v24",
                   "--silvex-check", "--hardware"}, "offline commands only")
    name = "Silvex" if flag == "--check-v24" else "V24Metal"
    e = dict(WINMAC_CONSOLE="series-s", WINMAC_SET="16gb")
    e.update(env or {})
    e.update(v.offline_env(temp))
    exe = app / "Contents/MacOS" / name
    check(exe.is_file() and exe.resolve() == exe, "Missing or redirected verification executable")
    p = subprocess.run([exe, flag, *args], cwd=temp, env=e,
                       stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=60)
    if reject:
        check(p.returncode > 0, flag + " accepted a bad input or crashed")
    else:
        check(p.returncode == 0, flag + " failed " + p.stderr.strip())
    return p.stdout.strip()


def check_bridges(worker, engine, support, release, plan):
    # An internally consistent stock app must not pass the optimized suite.
    optimized = rebuild.optimized()
    check(plan["optimized"] is optimized, "Worker and checkout select different bridges")
    for name in (v.NATIVE_BRIDGE, v.WINE_BRIDGE):
        stock = release["pins"]["target/metal/" + name]
        staged = rebuild.digest(support / "metal" / name)
        check(rebuild.digest(engine / "target/metal" / name) == stock, "Modified engine library " + name)
        check(rebuild.digest(worker / "Contents/Frameworks" / Path(name).name) == staged,
              "Staged library differs from the signed worker " + name)
        check((staged != stock) == optimized, "Wrong bridge selected for " + name)
    check(rebuild.digest(support / "metal" / DLL) == release["pins"]["target/metal/" + DLL],
          "Windows bridge must come from the matching engine")
    caps = plan["capabilities"]
    native = optimized and caps["metal4"] and caps["temporal"] and caps["fx4"]
    check(plan["settings"]["WINMAC_NATIVE_AA"] == ("1" if native else "0"), "Unexpected native AA request")
    print("PASS automatic bridge pair, matching DLL and native AA policy", flush=True)


def record(temp, engine, support, game, report):
    # Mirror just the pinned routing scripts and inert placeholders. The only
    # executable at the final dispatch point is the recorder in test_routes.py.
    root = temp / "Routing"
    f = r.Fixture(root, r.inputs(engine))
    # The runtime's BRIDGE_DIR is relative to engine/target. Mirror that depth.
    check((f.engine / "tools/macos/winmac.sh").read_text() == r.RECORD, "Missing recorder")
    for name, values in report["stages"].items():
        check(report["arguments"][name] == ["tools/macos/repro-native.sh", str(game / v.GAME_FILES[0])],
              "Unexpected runtime argv")
        check((engine / "target" / values["BRIDGE_DIR"]).resolve() == support / "metal", "Wrong relative bridge")
        check(values["WINMAC_METAL_DYLIB"] == str(support / "metal" / v.NATIVE_BRIDGE), "Incorrect native bridge")
        check(values["WINMAC_METAL_DLL"] == "Z:" + str(support / "metal" / DLL).replace("/", "\\"),
              "Incorrect Windows bridge")
        v.check_session_paths(values, support)
        synthetic = f.engine / "target" / values["BRIDGE_DIR"]
        # Substitute a directory of inert files only. Never execute staged code.
        check(synthetic.resolve().is_relative_to(temp) and synthetic.resolve() == root / support.name / "metal", "Unsafe copy")
        if not synthetic.resolve().is_dir():
            shutil.copytree(f.engine / "target/metal", synthetic.resolve())
        opts = dict(values, WINE=str(f.engine / "target/wine-cx/bin/wine"))
        opts.update(v.offline_env(root))
        proc = subprocess.run(["/bin/bash", "tools/macos/repro-native.sh", f.exe], cwd=f.engine, env=opts,
                              capture_output=True, text=True, timeout=20, stdin=subprocess.DEVNULL)
        check(proc.returncode == 0, name + " recorder " + proc.stderr)
        stage = values["WINMAC_PREWARM"]
        args = r.records(root / ("record." + stage + ".args"))
        check(args == ["run", "--execute", "Z:" + str(f.exe).replace("/", "\\"), "--console", "series-x"],
              name + " incorrect final argv " + str(args))
        final = dict(x.split("=", 1) for x in r.records(root / ("record." + stage + ".env")))
        check(Path(final["WINEDLLPATH"].split(":")[0]).resolve() == synthetic.resolve(), "Unexpected Wine bridge")
        r.check_lighting(final, values["RAYS"] == "1")
        for k in ("WINMAC_METAL4_CMD", "WINMAC_RENDER_SIZE", "WINMAC_OUTPUT", "WINMAC_FRAME_RATE",
                  "WINMAC_METALFX_FG", "WINMAC_NATIVE_AA", "WINMAC_FIDELITYFX_METALFX", "WINMAC_NATIVE_RT_BATCH",
                  "WINMAC_METAL_RT_POSITIONS_MB", "WINMAC_CPU_BATCH", "WINMAC_METAL_DYLIB", "WINMAC_METAL_DLL"):
            check(final.get(k) == values.get(k), name + " changed " + k)
        print("PASS", name, "run --execute <fixture> --console series-x", "bridge", v.NATIVE_BRIDGE)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app", type=Path, help=f"Silvex.app or Silvex {v.SILVEX} V24.app")
    parser.add_argument("--toolkit", type=Path, required=True)
    opts = parser.parse_args()
    worker, outer, integrated = v.bundles(opts.app.resolve(strict=True), None)
    check(integrated, "Select the integrated app")
    release = v.check_release(worker, outer)
    # Exercise the marker check independently of the outer code signature.
    info = v.app_info(outer)
    for marker in (None, False, 1, "true"):
        invalid = info.copy()
        if marker is None:
            del invalid["SilvexSeriesX"]
        else:
            invalid["SilvexSeriesX"] = marker
        try:
            v.check_host(invalid)
        except ValueError:
            continue
        raise AssertionError(f"Accepted invalid SilvexSeriesX marker {marker!r}")
    print("PASS signed host", info["CFBundleIdentifier"], v.IDENTITY, flush=True)
    with tempfile.TemporaryDirectory(prefix="Series X offline ") as folder:
        tmp = Path(folder).resolve()
        game = v.empty_game(tmp / "Game")
        check(not game.joinpath(v.GAME_FILES[0]).stat().st_mode & 0o111, "Executable fixture")
        plan = json.loads(read_app(worker, tmp, "--plan"))
        settings = plan["settings"]
        check(settings["WINMAC_CONSOLE"] == "series-x" and settings["WINMAC_METALFX_FG"] == "0", "Bad defaults")
        check(settings["WINMAC_RENDER_SIZE"] == settings["WINMAC_OUTPUT"] == "1920x1080", "Scaling changed")
        check(json.loads(read_app(worker, tmp, "--hardware"))["settings"] == settings, "Wrong hardware plan")
        print("PLAN", json.dumps(plan, sort_keys=True), flush=True)
        read_app(worker, tmp, "--host-plan", reject=True)
        read_app(worker, tmp, "--silvex-check", reject=True)
        library = tmp / "Fresh" / "Library.json"
        library.parent.mkdir()
        report = read_app(outer, tmp, "--check-v24", "--game", game, "--new-library", library)
        check("Play route OK" in report and library.is_file(), "Host route failed")
        actual = next(json.loads(line) for line in report.splitlines() if line.startswith("{"))
        check(actual["settings"] == settings, "Host preflight differs from session")
        read_app(outer, tmp, "--check-v24", "--game", game, "--new-library", library, reject=True)
        print("PASS host identity, first library, no overwrite", flush=True)
        v.offline(worker, tmp, "--check-silvex", "--silvex", outer)
        v.offline(worker, tmp, "--check-inputs", "--silvex", outer, "--toolkit", tmp / "missing.dmg", reject=True)
        engine = v.stage(worker, outer, ("--toolkit", opts.toolkit.resolve(strict=True)), tmp)
        base = v.check_staging(worker, tmp, engine, game)
        support = tmp / "V24-Metal-Silvex"
        check_bridges(worker, engine, support, release, plan)
        scripts = r.inputs(engine)
        for rays in ("0", "1"):
            # Replay the signed helper's actual response through the manual launcher.
            options = dict(SILVEX_RAYS=rays, SILVEX_FG="0")
            out = read_app(worker, tmp, "--shell-plan", env=options)
            fixture = r.Fixture(tmp / ("manual-" + rays), scripts, plan=out)
            manual = fixture.run("manual stock bridge, rays " + rays, SILVEX_EXPECTED_PLAN=out, **options, **r.STALE)
            tracing = rays == "1" and plan["capabilities"]["rayQueries"]
            r.check_lighting(manual, tracing)
            if tracing:
                disabled = ("METAL_RT_OVERLAP", "METAL_RT_FAST_TRACE", "METAL_RT_TOP_REFIT",
                            "NATIVE_RT_BATCH", "RT_PACK", "RT_FLOAT3")
                check(all(manual["WINMAC_" + key] == "0" for key in disabled),
                      "Optimized RT scheduling leaked into the stock launcher")
        paths = ("--game", game, "--engine", engine, "--support", support)
        with (support / "launch.lock").open("a") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            v.offline(worker, tmp, "--prepare", *paths, reject=True)
        check(json.loads(v.offline(worker, tmp, "--prepare", *paths)) == base, "Retry changed the base")
        def inspect():
            return json.loads(read_app(worker, tmp, "--inspect-session", *paths))
        report = inspect()
        check(not report["hit"] and report["plan"]["settings"] == settings, "First-use plan")
        check(set(report["stages"]) == {"only", "pipelines", "play"}, "Stage missing")
        for stage, values in report["stages"].items():
            check(all(values.get(k) == val for k, val in settings.items()
                      if k.startswith("WINMAC_") and k not in {"WINMAC_PREWARM"}), "Unexpected overlay " + stage)
        record(tmp, engine, support, game, report)
        env = report["stages"]["play"]
        cache = Path(env["WINMAC_CACHE_DIR"])
        metal = Path(env["WINMAC_METAL_CACHE"])
        check(cache.parent == metal.parent == support / "session", "Escaped cache")
        for what in ("only", "pipelines"):
            r.put(cache / ("v24-" + what + ".stamp"), base64.b64decode(report["key"]))
        check(not inspect()["hit"], "Stamps alone must not suffice")
        r.put(cache / "shaders/fixture/warm-test.done", "ok 2")
        r.put(metal / "metal-cache-x/pipelines-test.metallib", "inert")
        r.put(cache / "pipelines/prebuilt-metal-pipelines.txt", "inert")
        check(inspect()["hit"], "Evidence did not permit reuse")
        (game / "shaders.rpf").write_bytes(b"different fixture")
        check(not inspect()["hit"], "Stale shader cache reused")
        check(not (engine / "target/wineprefix-play").exists(), "Prefix created")
        print("PASS isolated staging, lock, retry, cache evidence and invalidation", flush=True)
        damaged = tmp / "Damaged.app"
        shutil.copytree(worker, damaged)
        manifest = damaged / "Contents/Resources/manifest.json"
        original = manifest.read_bytes()
        manifest.write_text("{}")
        read_app(damaged, tmp, "--plan", reject=True)
        manifest.write_bytes(original)
        pins = damaged / "Contents/Resources/engine-pins.json"
        pins.write_bytes(pins.read_bytes() + b" ")
        read_app(damaged, tmp, "--plan", reject=True)
        (engine / ".silvex-prebuilt").write_text("1.3-19\n")
        v.offline(worker, tmp, "--check", *paths, reject=True)
        print("PASS damaged manifest, missing toolkit, previous engine rejected, no Wine prefix")


if __name__ == "__main__":
    main()
