#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail
# Optionally save all simulated decisions for comparison between builds.
if [[ -n "${MATRIX_JSON:-}" && "${MATRIX_JSON:-}" != /* ]]; then
    export MATRIX_JSON="$PWD/$MATRIX_JSON"
fi
cd "$(dirname "$0")/.."
work=$(mktemp -d "${TMPDIR:-/tmp}/v24-policy.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
swift=(/usr/bin/swiftc -Onone -j 1 -swift-version 5 -whole-module-optimization -num-threads 1
       -module-cache-path "${SWIFT_MODULE_CACHE_PATH:-$work/modules}" -target arm64-apple-macosx26.4
       app/Hardware.swift app/BridgeMode.swift)
"${swift[@]}" tests/HardwareMatrix.swift -o "$work/matrix"
"$work/matrix" app/profile.json
"${swift[@]}" tests/Air.swift -o "$work/air"
"$work/air" app/profile.json

[[ $("$work/matrix" --bridge) == base ]]
