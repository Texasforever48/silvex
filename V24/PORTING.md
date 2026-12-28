# Building Series X defaults for Silvex 2.4.1

This change targets Silvex 2.4.1 (build 41) on `main`. It uses the original arm64 and x86_64 Metal libraries from [engine 1.3-20](https://github.com/zidhuship/silvex/releases/tag/engine-1.3-20). It includes no custom renderer source. Both builds use the same [92-entry profile](app/profile.json) and hardware checks.

Run these commands from the root of the full Silvex checkout. Use Python 3.9+ with `lzma` support, Apple Command Line Tools and the macOS 26 SDK or newer. The launcher supports macOS 15 and later. The embedded helper requires Apple Silicon, macOS 26.4 or later and Rosetta.

## Standard release build

Place the original `Engine.tar.xz` from engine 1.3-20 in `engine/`. Verify its checksum and generate the five-line `Engine.txt` from the release manifest, as in the [release workflow](../.github/workflows/release.yml).

```sh
(
  set -eu
  export ENGINE_DIR="$PWD/engine"
  manifest=Silvex/Engine/release.txt
  digest=$(sed -n 's/^sha256=//p' "$manifest")
  printf '%s  %s\n' "$digest" "$ENGINE_DIR/Engine.tar.xz" | shasum -a 256 -c
  grep -v '^source=' "$manifest" > "$ENGINE_DIR/Engine.txt"
  /bin/bash Silvex/build.sh
)
```

The `Built` line gives the path to `Silvex.app`. Add `--dmg` to the build command to create `Silvex.dmg`. Without `ENGINE_DIR`, the script builds the launcher alone.

**This build shares the Silvex library and saves.** It keeps the upstream bundle identifier and the existing manual engine. Automatic sessions use a separate runtime in `~/Library/Application Support/Silvex-SeriesX-Runtime-1.3-20/`.

## Isolated test build

To test with a separate library and saves, set `OFFICIAL` to an unmodified Silvex 2.4.1 (41) app. The build reads its bundled resources and leaves that app in place. Use fresh output directories for each build.

```sh
OFFICIAL="$HOME/Applications/Silvex 2.4.1.app"
python3 -I -B V24/build/package.py \
  --engine-archive "$OFFICIAL/Contents/Resources/Engine.tar.xz" \
  --output ../series-x-helper
python3 -I -B V24/build/integrate.py \
  --official "$OFFICIAL" --helper "../series-x-helper/V24 Metal.app" \
  --output ../integrated
```

Open `../integrated/Silvex 2.4.1 V24.app`. This build has its own bundle identifier and runtime. It does not use the official updater. See [local data](app/README.md#local-data) for both sets of paths.

## Offline checks

Set `UNPACKED_ENGINE` to the unpacked 1.3-20 directory containing `tools/`, `OUTER_APP` to the integrated app and `TOOLKIT_DMG` to Apple's original outer Game Porting Toolkit image.

```sh
/bin/bash Silvex/Tests/check.sh
/bin/bash V24/tests/policy.sh
python3 -I -B V24/tests/test_routes.py "$UNPACKED_ENGINE"
python3 -I -B V24/tests/test_session.py "$OUTER_APP" --toolkit "$TOOLKIT_DMG"
```

The tests check hardware decisions, setup and launch arguments with fixtures. A recorder captures the final command before Wine runs. These checks cannot establish image quality or frame rate in play.

Modified by Texasforever48 on 2026-12-28. See [changes](notices/CHANGES.md) and [notices](notices/NOTICE).

Contains code from WinMac by sahib453 and the WinMac contributors
https://github.com/sahib453/WinMac
