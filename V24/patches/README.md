# Rendering changes against Silvex engine 1.3-20

[render.patch](render.patch) changes eight files and adds nineteen headers to the [engine source for Silvex 2.4.1 (41)](https://github.com/zidhuship/silvex/releases/tag/engine-1.3-20). The [V24 bridge](../bridge-src/) keeps ABI 42 and all 32 Wine entry points in their original order.

The [release manifest](../../Silvex/Engine/release.txt) pins the SHA-256 of `engine-1.3-20-source.tar.gz`.

```text
964c6b3b19af8bea9a016aa1aff6213dcef742de8812af09f191714009776466
```

From the Silvex checkout root, inspect the diff and verify it against a clean copy of the release archive. The check applies the patch in a temporary directory, verifies the output and checks that the patch can be reversed.

```sh
git apply --stat V24/patches/render.patch
python3 -I -B V24/prepare.py --check "$PWD/engine/engine-1.3-20-source.tar.gz"
```

Paths in [manifest.json](manifest.json) start at the engine source root. The `original` map gives each upstream file's SHA-256, with `null` for new files. The `sources` map gives the corresponding V24 hashes. The `patch` field gives the SHA-256 of `render.patch`. [winmac-inputs.json](../build/winmac-inputs.json) records the unchanged files.

Follow the [build guide](../PORTING.md) to compile both libraries. Leave the installed engine and game folders as they are.
