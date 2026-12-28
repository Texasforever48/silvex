# Position copy checks

Run from the Silvex 2.4.1 checkout root after [preparing the bridge](../../PORTING.md#isolated-test-build). The second command takes the path to the unmodified 1.3-20 source directory containing `tools/macos/metal-bridge.sh`. Run one command at a time on an idle machine.

```sh
python3 -I -B V24/tests/metal/run.py cpu
python3 -I -B V24/tests/metal/run.py metal /path/to/engine-1.3-20-source
```

The runner checks source hashes against `V24/patches/manifest.json`. It
builds in a fresh temporary directory with Apple Clang. The Metal test
targets macOS 26.4+ on a unified-memory Apple10 GPU with Metal 4 and ray
tracing. It stops on a non-nominal thermal state or Low Power Mode. A
missing device, unavailable pipeline or missing timestamp fails the test.

## Coverage

The CPU test feeds 20-word commands to `native_position_plan` and passes
its result to `native_position_select`. It checks prefix boundaries, aliases,
truncated commands, misalignment, unmapped inputs, stride, index width,
overflow, capacity, output overlap and exact adjacency. A separate walker
follows the descriptor start bits in ascending SIMD order. It checks that
each tile occurs once, equal-size buckets remain FIFO, and every output word
is written once. The reference follows the input's original triangle and
corner order, including out-of-range index clamping. All checks compare
the entire output pool, guard gaps and diagnostic counters.

The Metal test reads two production `rt_positions` factories directly
from the verified sources, and includes the production V24 quad factory.
All four paths use safe Metal math. The same indexed Float3 geometry,
alternating 16/32-bit indices and 12/16-byte vertex strides, reaches each
path in the same order. The counts below are for 64 jobs of 513 triangles.

| Path | Production kernel | Dispatches | Groups | Threads per group |
| --- | --- | ---: | ---: | ---: |
| 1.3-20 baseline | `rt_positions` | 64 | 576 | 64 |
| V24 generic fallback | `rt_positions` | 64 | 576 | 64 |
| V24 plain tiles | `native_position_quads` | 1 | 128 | 384 |
| V24 automatic selection | `native_position_packed` | 1 | 70 | 384 |

The reduction from 128 to 70 applies only to the two V24 grids.
Small inputs stay uncombined. One warm-up of the timed fixture per
path follows the correctness checks. Each of 24 rounds measures all four
paths in a balanced order with a pause between rounds. CPU time includes
command-buffer creation, planning where applicable, argument upload,
encoding and commit. GPU time spans the recorded command buffer's start
and end. Waiting and byte comparisons are outside the CPU interval.
The summary reports the median and nearest-rank p95 in microseconds.
Each measured sample must complete and match the reference. Any failed
or interrupted run should be discarded in full.

These are isolated position kernels on one regular Metal compute queue.
The harness binds the arguments directly. It does not exercise the full
Metal 4 encoder, game, frame timing or session controls. The validated
counts apply only to this input. In-game hit rates and frame rates remain
unmeasured.

## Production selection

The original 1.3-20 bridge uses the generic kernel independently of V24.
The V24 tile path additionally needs CPU and RT batching on family 1010,
Float3 enabled, overlap, alias visibility, at least two valid consecutive
commands and space for all descriptors. GPU encoder timing, RT splits,
duplicate metrics or an active sample capture can bypass this path.
The harness uses only command-buffer timestamps.

With the quad pipeline and unified memory, an unset `WINMAC_POSITION_FIT`
or `auto` enables selective packing. `1` only trims the width, `split`
can subdivide tiles, `pack` requests unconditional packing when possible,
and `0` keeps the original quad grid. A missing packed pipeline falls
back to plain quads. An unavailable quad pipeline can use scalar tiles.
If tiling is unavailable, the encoder can dispatch individual Float3 jobs
or use its generic kernel. Confirm actual packing in an authorized game
session using the bridge's `position pack active` line and subsequent
`position pack runs=` counters.
