#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Build one isolated CPU or offscreen Metal check. No Wine or application launch."""
import argparse
import hashlib
import json
import re
from pathlib import Path
import subprocess
import tempfile


HERE = Path(__file__).resolve().parent
V24 = HERE.parents[1]
BRIDGE = V24 / "bridge-src"
METAL = "tools/metal/bridge/"
SCRIPT = "tools/macos/metal-bridge.sh"


def verified(root, name, pins):
    data = (root / name).read_bytes()
    digest = hashlib.sha256(data).hexdigest()
    if digest != pins[name]:
        raise SystemExit(f"Unexpected SHA-256 for {root / name}")
    print(f"{pins[name]}  {root.name}/{name}", flush=True)
    return data


def extract(root, pins, header):
    # Copy the exact production host struct, MSL string and pipeline factory.
    # Neither the shell script nor any other bridge code is executed.
    script = verified(root, SCRIPT, pins)
    verified(root, METAL + "mtl4-cmd-submit.h", pins)
    start = b"\nstruct rt_positions_args "
    end = b"\n// 7: encodes one stream into one command buffer"
    if script.count(start) != 1 or script.count(end) != 1:
        raise SystemExit("Ambiguous position shader boundaries")
    block = script[script.index(start) + 1:script.index(end)]
    if block.count(b"rt_positions_pipeline(void)") != 1 or b"kernel void rt_positions(" not in block:
        raise SystemExit("Missing production position shader")
    header.write_bytes(block)


def finish_cases(root, pins, work, env):
    # Evaluate the production predicate as C, including all negative cases.
    # This tests eligibility after MetalFX dispatch, never actual pipeline use.
    header = verified(root, METAL + "mtl4-cmd-submit.h", pins).decode()
    block = header.split("id<MTLComputePipelineState> native_finish = nil;", 1)[1]
    condition = block.split("if (", 1)[1].split(") {", 1)[0]
    if not re.fullmatch(r"[a-zA-Z_0-9.!=& |()\s]+", condition):
        raise SystemExit("Unexpected image finish expression")
    src = work / "eligibility.c"
    src.write_text("""
#include <assert.h>
#include <stdio.h>
enum { MTLPixelFormatRGBA16Float = 1 };
static int eligible(int mfx_fg_enabled, int up_cas_on, int in_w, int in_h,
                    int out_w, int out_h, int format) {
    struct { int pixelFormat; } out_tex = { format };
    return """ + condition + """;
}
int main(void) {
    int n = 0;
    for (unsigned i = 0; i < 128; ++i) {
        int hit = eligible(i & 1, i & 2, i & 4 ? 1440 : 1920, i & 8 ? 810 : 1080,
                           i & 16 ? 1440 : 1920, i & 32 ? 810 : 1080, i & 64 ? 0 : 1);
        assert(hit == (i == 0));
        n += hit;
    }
    assert(n == 1);
    puts("PASS 128 native finish cases including format, dimensions, CAS and FG");
}
""")
    exe = work / "eligible"
    subprocess.run(["/usr/bin/clang", "-std=c11", str(src), "-o", str(exe)], cwd=work, env=env, check=True)
    subprocess.run([str(exe)], cwd=work, env=env, check=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    modes = parser.add_subparsers(dest="mode", required=True)
    modes.add_parser("cpu")
    modes.add_parser("metal").add_argument("engine_source", type=Path,
                                            help="Extracted engine-1.3-20 source root")
    args = parser.parse_args()
    pins = json.loads((V24 / "patches/manifest.json").read_bytes())
    for name in ("native-decode.h", "native-index-tiles.h", "native-position-tiles.h"):
        verified(BRIDGE, METAL + name, pins["sources"])
    with tempfile.TemporaryDirectory(prefix="silvex-positions-") as tmp:
        work = Path(tmp)
        env = dict(PATH="/usr/bin:/bin:/usr/sbin:/sbin", HOME=tmp, TMPDIR=tmp,
                   CFFIXED_USER_HOME=tmp, CLANG_MODULE_CACHE_PATH=str(work / "modules"))
        exe = work / "positions"
        cmd = ["/usr/bin/clang", "-std=c11", "-O1", "-Wall", "-Wextra",
               "-Wno-unused-function", "-I", str(BRIDGE / METAL), "-o", str(exe)]
        if args.mode == "metal":
            extract(args.engine_source, pins["original"], work / "upstream.h")
            extract(BRIDGE, pins["sources"], work / "fallback.h")
            cmd += ["-fobjc-arc", "-fblocks", "-mmacosx-version-min=26.4", "-I", tmp,
                    "-framework", "Foundation", "-framework", "Metal", str(HERE / "positions.m")]
        else:
            finish_cases(BRIDGE, pins["sources"], work, env)
            cmd += [str(HERE / "positions.c")]
        print(" ".join(cmd), flush=True)
        subprocess.run(cmd, cwd=tmp, env=env, check=True)
        result = subprocess.run([str(exe)], cwd=tmp, env=env)
        if result.returncode:
            raise SystemExit(result.returncode)


if __name__ == "__main__":
    main()
