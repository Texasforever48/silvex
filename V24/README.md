# V24 Metal for Silvex 2.4.1

Choose **Automatic** and click **Play** to use the V24 Metal bridge. It groups compatible draw commands on the CPU, batches ray tracing geometry on supported GPUs and adds an anti-aliasing pass for native 1080p. The [hardware checks](app/README.md) select which features to use.

Automatic targets 1920 × 1080 at 24 FPS with frame generation off. Manual keeps compatible graphics settings and uses the standard engine scripts. Both modes use Series X.

## Choose a build

- **Silvex.app** keeps the usual Silvex identity, library, saves and manual engine. Automatic sessions use their own runtime.
- **Silvex 2.4.1 V24.app** keeps a separate test library, saves and runtime. Official self-updates are disabled.

For the embedded helper, use Apple Silicon, macOS 26.4 or later and Rosetta. See [first use](Start%20Here.txt) and [data locations](app/README.md#local-data).

## Build and review

The [build guide](PORTING.md) covers both apps. The [patch](patches/) targets [Silvex engine 1.3-20](https://github.com/zidhuship/silvex/releases/tag/engine-1.3-20). The helper's `Source.zip` contains the [bridge sources](bridge-src/), helper code and tests. Building the full app also requires the Silvex checkout.

To compare both library hashes against the reference build, use Apple Clang 21.0.0 (clang-2100.4.1.1) and SDK 27.2. Run this from the prepared `V24/` directory with a new output path. Other toolchains can produce different hashes.

```sh
python3 -I -B build/rebuild.py --verify-reference --output ../../V24-bridges
```

Local builds are signed ad hoc and have not been notarized. Games, personal saves and Apple's toolkit are excluded. See the [GPL license](LICENSE), [changes](notices/CHANGES.md), [engine credits](notices/NOTICE) and [Silvex credits](notices/NOTICE-Silvex).

Contains code from WinMac by sahib453 and the WinMac contributors
https://github.com/sahib453/WinMac
