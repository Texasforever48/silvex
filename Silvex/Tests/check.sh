#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build
tmp=$(mktemp -d "$PWD/build/silvex-host.XXXXXXXX")
tmp=$(cd "$tmp" && pwd -P)
trap 'rm -rf -- "$tmp"' EXIT
swiftc -parse-as-library -swift-version 5 -target arm64-apple-macos15.0 -j1 -whole-module-optimization -num-threads 1 \
  -module-cache-path "$tmp/ModuleCache" Mods.swift SaveFiles.swift SelfUpdate.swift Profiles.swift Performance.swift SetupProgress.swift AppInstall.swift Core.swift V24Play.swift Running.swift Log.swift SteadyPlay.swift Share.swift Space.swift Installer.swift Shaders.swift Store.swift Language.swift OpenApps.swift Earlier.swift Tests/Checks.swift -o "$tmp/check"
mkdir "$tmp/home"
HOME="$tmp/home" CFFIXED_USER_HOME="$tmp/home" TMPDIR="$tmp/" "$tmp/check" "$tmp"
