# Build Silvex 2.4.1 with the V24 Metal bridge

Run these commands at the root of the Silvex 2.4.1 (41) checkout on Apple Silicon. Use Python 3.9 or later with `lzma`, Apple Command Line Tools and the macOS 26 SDK or newer. The launcher supports macOS 15 and later. The embedded helper requires macOS 26.4 or later and Rosetta.

## Standard release build

Put `Engine.tar.xz` and `engine-1.3-20-source.tar.gz` from [engine 1.3-20](https://github.com/zidhuship/silvex/releases/tag/engine-1.3-20) in `engine/`. The [release workflow](../.github/workflows/release.yml) downloads both files. For a local build, verify both archives and create the same engine manifest.

```sh
(
  set -eu
  export ENGINE_DIR="$PWD/engine"
  manifest=Silvex/Engine/release.txt
  binary=$(sed -n 's/^sha256=//p' "$manifest")
  source=$(sed -n 's/^source=//p' "$manifest")
  printf '%s  %s\n' "$binary" "$ENGINE_DIR/Engine.tar.xz" | shasum -a 256 -c
  printf '%s  %s\n' "$source" "$ENGINE_DIR/engine-1.3-20-source.tar.gz" | shasum -a 256 -c
  grep -v '^source=' "$manifest" > "$ENGINE_DIR/Engine.txt"
  /bin/bash Silvex/build.sh
)
```

The build applies the [rendering patch](patches/) to verified engine sources, checks ABI 42 and the order of all 32 Wine entries, then compiles and signs both Metal libraries. It embeds the helper and its sources in `Silvex.app`. The `Built` line gives the app path. Add `--dmg` to the build command for `Silvex.dmg`. Without `ENGINE_DIR`, the script builds the launcher alone.

**The standard build shares the Silvex library and saves.** Automatic uses a separate runtime. Manual keeps the existing engine.

## Isolated test build

Use an unmodified Silvex 2.4.1 (41) app and the same source archive. Adjust the paths below and choose fresh output directories. The build reads the official app in place.

```sh
(
  set -eu
  OFFICIAL="$HOME/Applications/Silvex 2.4.1.app"
  SOURCE="$PWD/engine/engine-1.3-20-source.tar.gz"
  python3 -I -B V24/prepare.py --check "$SOURCE"
  python3 -I -B V24/prepare.py --ensure "$SOURCE"
  python3 -I -B V24/build/package.py --output ../series-x-helper
  python3 -I -B V24/build/integrate.py \
    --official "$OFFICIAL" --helper "../series-x-helper/V24 Metal.app" \
    --output ../integrated
)
```

`--check` replays the patch in a temporary directory. `--ensure` creates the ignored `V24/bridge-src/tools/` directory or verifies every file already there. Both builds reject mismatched sources. Use a fresh checkout to preserve local edits.

Open `../integrated/Silvex 2.4.1 V24.app`. The test build keeps its own identity, library, [saves and runtime](app/README.md#local-data). Official self-updates are disabled.

## Offline checks

Prepare the bridge as above. Use absolute paths for the unpacked engine (`UNPACKED_ENGINE`) and the unmodified source tree (`UNPACKED_SOURCE`), each pointing to the directory containing `tools/`. Set `OUTER_APP` to the built Silvex app and `TOOLKIT_DMG` to Apple's original outer Game Porting Toolkit image. Run each check separately and let the Mac cool between batches.

```sh
/bin/bash Silvex/Tests/check.sh
/bin/bash V24/tests/policy.sh
python3 -I -B V24/tests/test_routes.py "$UNPACKED_ENGINE"
python3 -I -B V24/tests/test_session.py "$OUTER_APP" --toolkit "$TOOLKIT_DMG"
python3 -I -B V24/tests/metal/run.py cpu
python3 -I -B V24/tests/metal/run.py metal "$UNPACKED_SOURCE"
```

The session checks record launch arguments before Wine starts. The [offscreen Metal test](tests/metal/) compares position kernels on synthetic geometry and requires a compatible Apple10 GPU. In-game image quality, frame rate and GPU load need a separate play session.

## Reverting the bridge

Revert the Metal change alone and rebuild from a clean checkout of the Series X launcher. That restores the original 1.3-20 Metal libraries while keeping the Series X settings and save locations.

Modified by Texasforever48 on 2026-12-28. See [changes](notices/CHANGES.md) and [notices](notices/NOTICE).

Contains code from WinMac by sahib453 and the WinMac contributors
https://github.com/sahib453/WinMac
