#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Verify the Silvex Series X Play route and isolated import without launching Wine or a game."""
import argparse
import hashlib
import json
from pathlib import Path
import plistlib
import subprocess
import tempfile

ENGINE = "1.3-20"
SILVEX = "2.4.1"
BUILD = "41"
HOST_ID = "io.github.zidhuship.Silvex"
PRIVATE_ID = "io.github.texasforever48.silvex.v24"
HELPER_ID = "io.github.texasforever48.v24-metal-silvex"
SAVE_TYPE = "io.github.zidhuship.silvex.save"
HELPER = "Contents/Helpers/V24 Metal.app"
IDENTITY = f"Silvex {SILVEX} ({BUILD}) / engine {ENGINE}"
EXPECTED = IDENTITY + " / V24 OK"
NATIVE_BRIDGE = "arm64-unix/winmac_metal.dylib"
WINE_BRIDGE = "x86_64-unix/winmac_metal.so"
GAME_FILES = ("game_scarlett_master.exe", "MicrosoftGame.Config", "shaders.rpf", "appdata0.rpf")
DEFAULT_ENGINE = Path.home() / "Library/Application Support/Silvex/Engines/WinMac-1.3"


def default_silvex():
    local = Path.home() / f"Applications/Silvex {SILVEX}.app"
    return local if local.is_dir() else Path("/Applications/Silvex.app")


def verify(condition, label):
    if not condition:
        raise ValueError(label)


def app_info(app):
    path = app / "Contents/Info.plist"
    verify(path.is_file() and path.resolve() == path, "Missing or redirected Info.plist")
    return plistlib.loads(path.read_bytes())


def check_host(info):
    identifier = info.get("CFBundleIdentifier")
    verify(identifier in (HOST_ID, PRIVATE_ID) and
           (info.get("CFBundleShortVersionString"), info.get("CFBundleVersion"),
            info.get("CFBundleExecutable"), info.get("CFBundlePackageType")) == (SILVEX, BUILD, "Silvex", "APPL"),
           f"Select Silvex {SILVEX} (build {BUILD}) with its embedded helper.")
    verify(info.get("SilvexSeriesX") is True, "Missing or invalid SilvexSeriesX marker")
    name = "Silvex" if identifier == HOST_ID else "Silvex V24"
    verify(info.get("CFBundleName") == info.get("CFBundleDisplayName") == name, "Unexpected host name")
    if identifier == HOST_ID:
        verify(any(item.get("UTTypeIdentifier") == SAVE_TYPE and
                   item.get("UTTypeTagSpecification", {}).get("public.filename-extension") == ["silvex"]
                   for item in info.get("UTExportedTypeDeclarations", [])), "Missing Silvex save type")
        verify(any(item.get("LSItemContentTypes") == [SAVE_TYPE] and item.get("CFBundleTypeRole") == "Editor"
                   and item.get("LSHandlerRank") == "Owner" for item in info.get("CFBundleDocumentTypes", [])),
               "Missing Silvex save association")
    else:
        verify("UTExportedTypeDeclarations" not in info and "CFBundleDocumentTypes" not in info,
               "Private builds must not claim Silvex save files")


def bundles(selected, donor):
    # Selecting the nested worker directly must still verify the signed host.
    if selected.parts[-3:] == Path(HELPER).parts:
        selected = selected.parents[2]
    info = app_info(selected)
    if info.get("CFBundleIdentifier") in (HOST_ID, PRIVATE_ID):
        check_host(info)
        verify(donor is None or donor.expanduser().resolve() == selected,
               "The integrated app supplies its own engine. Omit --silvex.")
        helper = selected / HELPER
        verify(helper.is_dir() and helper.resolve() == helper, "Missing or redirected V24 Metal helper")
        subprocess.run(["/usr/bin/codesign", "--verify", "--deep", "--strict", selected], check=True)
        return helper, selected, True
    verify(info.get("CFBundleIdentifier") == HELPER_ID and info.get("CFBundleExecutable") == "V24Metal"
           and not (selected / HELPER).exists(),
           f"Select Silvex.app, Silvex {SILVEX} V24.app or a standalone V24 Metal.app.")
    return selected, (donor or default_silvex()).expanduser().resolve(strict=True), False


def check_release(app, silvex):
    subprocess.run(["/usr/bin/codesign", "--verify", "--deep", "--strict", app], check=True)
    worker = app_info(app)
    verify((worker.get("CFBundleIdentifier"), worker.get("CFBundleExecutable")) == (HELPER_ID, "V24Metal"),
           "Unexpected V24 Metal helper identity")
    if app != silvex / HELPER:
        info = app_info(silvex)
        verify((info.get("CFBundleIdentifier"), info.get("CFBundleExecutable"), info.get("CFBundleShortVersionString"),
                info.get("CFBundleVersion")) == (HOST_ID, "Silvex", SILVEX, BUILD),
               f"Select Silvex {SILVEX} (build {BUILD}) as the donor.")
        if (silvex / HELPER).exists():
            check_host(info)
        subprocess.run(["/usr/bin/codesign", "--verify", "--deep", "--strict", silvex], check=True)
    releases = json.loads((app / "Contents/Resources/engine-pins.json").read_bytes())
    verify(set(releases) == {ENGINE}, f"Expected only Silvex engine {ENGINE}.")
    release = releases[ENGINE]
    verify((release["silvex"], release["build"], release["version"]) == (SILVEX, BUILD, ENGINE),
           "Installed V24 Metal has a different engine manifest.")
    return release


def offline_env(tmp):
    return dict(PATH="/usr/bin:/bin:/usr/sbin:/sbin", TMPDIR=str(tmp) + "/",
                HOME=str(tmp), CFFIXED_USER_HOME=str(tmp))


def offline(app, tmp, *args, reject=False):
    mode = args[0]
    verify(mode in ("--check-v24", "--check-silvex", "--check-inputs", "--stage-runtime",
                    "--check", "--prepare"), "Offline modes only")
    if "--support" in args:
        dest = Path(args[args.index("--support") + 1]).resolve()
        verify(tmp in dest.parents, "Destination outside temporary storage")
    exe = app / "Contents/MacOS" / ("Silvex" if mode == "--check-v24" else "V24Metal")
    verify(exe.is_file() and exe.resolve() == exe, "Missing or redirected verification executable")
    result = subprocess.run([exe, *args], cwd=tmp, env=offline_env(tmp), stdin=subprocess.DEVNULL,
                            capture_output=True, timeout=300, text=True)
    if reject:
        verify(result.returncode > 0, f"{args[0]} did not cleanly reject invalid input")
    else:
        verify(result.returncode == 0, f"{args[0]} failed. {result.stderr.strip()}")
        if mode == "--check-v24":
            verify("Play route OK" in result.stdout, "Silvex did not confirm its V24 Play route")
        elif mode == "--check-silvex":
            verify(result.stdout.strip() == IDENTITY + " / archive SHA-256 OK", "Unexpected engine archive")
        elif mode in ("--check-inputs", "--stage-runtime"):
            verify(result.stdout.strip() == EXPECTED, "Unexpected engine identity")
    return result.stdout


def stage(app, silvex, source, tmp):
    engine = tmp / "Private Engine"
    offline(app, tmp, "--stage-runtime", "--silvex", silvex, *source, "--support", engine)
    verify((engine / ".silvex-prebuilt").read_text().strip() == ENGINE, "Wrong imported version")
    for path in engine.rglob("*"):
        if path.is_symlink():
            verify(path.resolve(strict=True).is_relative_to(engine), "Engine link outside private folder")
    verify(not (engine / "target/wineprefix-play").exists(), "Unexpected Wine prefix")
    return engine


def empty_game(path):
    path.mkdir(parents=True)
    for name in GAME_FILES:
        (path / name).touch(exist_ok=False)
    # Non-executable metadata fixture, matching the host's file picker tests.
    header = bytearray(512)
    for i, v in {0:77, 1:90, 60:128, 128:80, 129:69, 132:100, 133:134,
                 150:2, 152:11, 153:2, 211:8}.items():
        header[i] = v
    (path / GAME_FILES[0]).write_bytes(header)
    (path / "appdata0.rpf").write_bytes(b"9FPR")
    return path


def check_components(app, support):
    resources = app / "Contents/Resources"
    manifest = json.loads((resources / "manifest.json").read_bytes())
    metal = support / "metal"
    for name, sha in manifest.items():
        file = resources / name if name == "profile.json" else metal / name
        verify(file.resolve() == file and hashlib.sha256(file.read_bytes()).hexdigest() == sha,
               f"Changed component {name}")
    native = (metal / NATIVE_BRIDGE).stat().st_mtime_ns
    wine = (metal / WINE_BRIDGE).stat().st_mtime_ns
    verify(native >= wine, "The native shader bridge is older than the Wine bridge.")
    return {NATIVE_BRIDGE: native, WINE_BRIDGE: wine}


def check_session_paths(settings, support):
    # Explicit --support always selects the scratch session, even in the release app.
    session = support / "session"
    saves = session / "Saves"
    wine = "Z:" + str(saves).replace("/", "\\")
    verify(settings["WINMAC_SUPPORT_DIR"] == str(session), "Session not isolated")
    verify(settings["WINMAC_DATA_DIR"] == wine and settings["WINMAC_CONTROLS_FILE"] == wine + "\\controls.ini",
           "Save or controls path outside the scratch session")
    verify(saves.is_dir() and saves.resolve() == saves and not (support / "Saves").exists(),
           "Unexpected scratch save location")


def check_staging(app, tmp, engine, game):
    resources = app / "Contents/Resources"
    support = tmp / "V24-Metal-Silvex"
    paths = ("--game", game, "--engine", engine, "--support", support)
    settings = json.loads(offline(app, tmp, "--check", *paths))
    verify(not support.exists(), "Read-only check created a data folder")
    verify(settings == json.loads(offline(app, tmp, "--prepare", *paths)), "Settings changed during setup")
    base = json.loads((resources / "profile.json").read_bytes())
    verify(base.items() <= settings.items(), "Wrong base settings")
    verify((engine / "target" / settings["BRIDGE_DIR"]).resolve() == support / "metal", "Bridge not isolated")
    check_session_paths(settings, support)
    verify(not (engine / "target/wineprefix-play").exists(), "Unexpected Wine prefix")
    verify(not any(f.is_file() for f in (support / "session").rglob("*")), "Session not empty")
    check_components(app, support)
    return settings


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app", type=Path, help=f"Silvex.app, Silvex {SILVEX} V24.app or standalone V24 Metal.app")
    parser.add_argument("game", type=Path, nargs="?", help="Game folder, its parent or the main executable")
    parser.add_argument("--game", type=Path, dest="game_option", help="Alternative to the positional game path")
    parser.add_argument("--silvex", type=Path, help="Separate Silvex donor for standalone V24 Metal only")
    donor = parser.add_mutually_exclusive_group()
    donor.add_argument("--engine", type=Path, help=f"Initialized Silvex engine {ENGINE} folder")
    donor.add_argument("--toolkit", type=Path, help="Use your local Game Porting Toolkit disk image instead")
    options = parser.parse_intermixed_args()
    if options.game and options.game_option:
        parser.error("Supply the game path only once.")
    game_path = options.game or options.game_option
    app, silvex, integrated = bundles(options.app.expanduser().resolve(strict=True), options.silvex)
    check_release(app, silvex)
    with tempfile.TemporaryDirectory(prefix="V24 Metal checks ") as folder:
        tmp = Path(folder).resolve()
        game = game_path.expanduser().resolve(strict=True) if game_path else empty_game(tmp / "Game")
        if integrated:
            offline(silvex, tmp, "--check-v24", "--game", game)
            print("Play route OK", flush=True)
        offline(app, tmp, "--check-silvex", "--silvex", silvex)
        if options.toolkit:
            source = ("--toolkit", options.toolkit.expanduser().resolve(strict=True))
        else:
            source = ("--engine", (options.engine or DEFAULT_ENGINE).expanduser().resolve(strict=True))
        offline(app, tmp, "--check-inputs", "--silvex", silvex, *source)
        engine = stage(app, silvex, source, tmp)
        check_staging(app, tmp, engine, game)
    print(f"{IDENTITY} import and isolated staging passed.")
    if not game_path:
        print("Used inert test files. No game installation was checked.")


if __name__ == "__main__":
    main()
