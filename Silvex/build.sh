#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Build the launcher. No games or user settings are copied.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd -P)
root=$(cd "$here/.." && pwd -P)
if [[ -n ${ENGINE_DIR:-} ]]; then
    ENGINE_DIR=$(cd "$ENGINE_DIR" && pwd -P)
    if ! python3 -I -B -c 'import sys, lzma; sys.exit(sys.version_info < (3, 9))'; then
        echo "Building with ENGINE_DIR requires Python 3.9 or later with lzma support." >&2
        exit 1
    fi
fi
cd "$here"
out="$here/build"
mkdir -p "$out/.staging.noindex"
build=$(mktemp -d "$out/.staging.noindex/release.XXXXXXXX")
app="$build/Silvex.app"
if [[ -n ${ENGINE_DIR:-} ]]; then
    # The release workflow parses one "Built" line and looks beside the app for Silvex.dmg.
    python3 -I -B "$root/V24/build/integrate.py" --engine-dir "$ENGINE_DIR" --output "$build" >&2
else
    # Preserve the normal macOS 15 launcher without requiring a release archive.
    res="$app/Contents/Resources"
    bin="$app/Contents/MacOS/Silvex"
    mkdir -p "$res" "$(dirname "$bin")"
    cp Info.plist "$app/Contents/"
    mkdir "$res/Assets"
    cp Assets/* "$res/Assets/"
    cp "$root/Play Silvex.command" "$root/stack.zsh" "$root/wasd.patch" "$root/wasd-v1.1.patch" "$root/shader-progress.patch" "$root/managed.patch" "$root/studio.patch" "$root/metal-cache.patch" "$root/performance.patch" "$root/audio.patch" "$root/smooth.patch" "$root/install.zsh" "$root/engine.zsh" "$root/NOTICE" "$root/LICENSE" "$res/"
    swiftc -O -j1 -num-threads 1 -whole-module-optimization -parse-as-library -swift-version 5 -target arm64-apple-macos15.0 \
        -module-cache-path "$build/ModuleCache" \
        App.swift Language.swift AppInstall.swift Updates.swift Mods.swift ModsPage.swift SaveFiles.swift SavesPage.swift SelfUpdate.swift Profiles.swift Performance.swift PerformanceView.swift Controllers.swift Studio.swift Core.swift V24Play.swift Running.swift Log.swift SteadyPlay.swift Share.swift Space.swift SpaceView.swift Installer.swift Shaders.swift Store.swift OpenApps.swift OpenAppsView.swift SetupProgress.swift ProgressViews.swift Artwork.swift Style.swift ShaderViews.swift Dashboard.swift Sidebar.swift HomePage.swift ControlsPage.swift SetupPage.swift GuideView.swift Earlier.swift EarlierView.swift -o "$bin"
    "$bin" --artwork "$build/previews"
    iconutil -c icns "$build/previews/Silvex.iconset" -o "$res/Silvex.icns"
    plutil -lint "$app/Contents/Info.plist"
    codesign --force --sign - --timestamp=none "$app"
    codesign --verify --deep --strict "$app"
fi
printf 'Built %s\n' "$app"
if [[ ${1:-} == --dmg ]]; then
    mkdir "$build/disk"
    ditto --noextattr --norsrc "$app" "$build/disk/Silvex.app"
    ln -s /Applications "$build/disk/Applications"
    mkdir "$build/disk/.background"
    cp Disk/background.tiff "$build/disk/.background/"
    /usr/bin/python3 Disk/layout.py "$build/disk/.DS_Store"
    dmg="$build/Silvex.dmg"
    hdiutil create -volname Silvex -srcfolder "$build/disk" -fs HFS+ -format UDZO "$dmg"
    hdiutil verify "$dmg"
    (cd "$build" && shasum -a 256 "$(basename "$dmg")" > SHA256SUMS.txt)
fi
