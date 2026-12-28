# V24 Metal bridge for Silvex 2.4.1

This source targets Silvex 2.4.1 (build 41) with Silvex engine 1.3-20. It preserves ABI 42 and all 32 Wine entry points in upstream order, including `memory_writable` at index 31.

The links under `tools/` resolve after the [source preparation step](../PORTING.md#isolated-test-build). The same files are available in the helper's `Source.zip`.

[rebuild.py](../build/rebuild.py) extracts the Objective-C source between the `OBJC` delimiters in [metal-bridge.sh](tools/macos/metal-bridge.sh). It checks the ABI, dispatch table and [GPU family header](winmac-family.h), then compiles the source with [dualsense.m](tools/metal/bridge/dualsense.m) for arm64 and x86_64.

| Task | Source |
| --- | --- |
| Command encoding and queue recovery | [mtl4-cmd-submit.h](tools/metal/bridge/mtl4-cmd-submit.h) · [mtl4-lifeline.h](tools/metal/bridge/mtl4-lifeline.h) |
| CPU batch checks and uniform reuse | [native-batch.h](tools/metal/bridge/native-batch.h) · [native-uniforms.h](tools/metal/bridge/native-uniforms.h) |
| Vertex position tiles and compact indirect draw records | [native-position-tiles.h](tools/metal/bridge/native-position-tiles.h) · [native-short-stream.h](tools/metal/bridge/native-short-stream.h) |
| Clamp shader and prefix sums | [clamp-source.h](tools/metal/bridge/clamp-source.h) |
| Threadgroup sizing for ray tracing | [native-as-grid.h](tools/metal/bridge/native-as-grid.h) |
| Ray tracing geometry | [native-rt.h](tools/metal/bridge/native-rt.h) · [native-decode.h](tools/metal/bridge/native-decode.h) |
| Combined depth and stencil reads | [native-depth.h](tools/metal/bridge/native-depth.h) |
| Temporal history and the final image | [mfx-calm.h](tools/metal/bridge/mfx-calm.h) · [native-aa.h](tools/metal/bridge/native-aa.h) |
| Upscaling and contrast adaptive sharpening | [silvex-upscale.h](tools/metal/bridge/silvex-upscale.h) · [mtl4-fx.h](tools/metal/bridge/mtl4-fx.h) |
| Presentation timing | [frame-pace.h](tools/metal/bridge/frame-pace.h) · [display-guard.h](tools/metal/bridge/display-guard.h) |
| Performance overlay | [silvex-hud.h](tools/metal/bridge/silvex-hud.h) · [native-hud.h](tools/metal/bridge/native-hud.h) |

The V24 anti-aliasing pass requires 1920 × 1080 input and output, an RGBA16Float output texture, and both frame generation and contrast adaptive sharpening disabled. When the overlay is enabled, the bridge selects the compact V24 layout if `WINMAC_METALFX_FG=0` and `SILVEX_LIVE` is unset or empty. Other configurations use the full Silvex overlay.

[V24 patch](../patches/) · [Build the app](../PORTING.md)
