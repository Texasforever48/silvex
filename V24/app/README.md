# Series X sessions

In Silvex 2.4.1 (41), **Play** keeps the usual trust prompt, log and **Stop** button. With Automatic selected, Silvex passes a supported game to the embedded helper. The helper cannot launch a session on its own. Manual mode uses the standard engine scripts and keeps compatible graphics choices. Both modes select Series X. Linked launchers keep their existing behavior.

## Setup and preparation

[Setup.swift](Setup.swift) checks Rosetta and Metal support. [Provision.swift](Provision.swift) verifies the bundled 1.3-20 engine and prepares a private runtime. A matching initialized engine can supply Apple's graphics files. Otherwise, [Toolkit.swift](Toolkit.swift) mounts the selected Game Porting Toolkit image and its Evaluation image read-only. The importer checks the Apple signatures.

Both builds use the same [92-entry base profile](profile.json) and unmodified Metal libraries. [Hardware.swift](Hardware.swift) selects supported Metal, MetalFX and ray tracing options. Fanless Macs prepare one job at a time while keeping the same picture targets. Under memory pressure, the helper can shrink caches and move shader data to disk. Critical memory or thermal pressure pauses preparation.

[Planning.swift](Planning.swift) checks the settings again before launch. [Warmup.swift](Warmup.swift) prepares shaders and pipelines in sequence and tracks each stage separately. If the plan changes, click **Play** again so Silvex can prepare the right cache.

## Local data

All paths below are relative to `~/Library/Application Support/`.

| Build | Library | Saves | Automatic runtime |
| --- | --- | --- | --- |
| Silvex.app | `Silvex/` | `Silvex/Saves/` | `Silvex-SeriesX-Runtime-1.3-20/` |
| Silvex 2.4.1 V24.app | `Silvex-V24-Fork/` | `Silvex-V24-Fork/session/Saves/` | `Silvex-V24-Runtime-1.3-20/` |

The standard build leaves the manual engine in place. The test build keeps existing Silvex saves separate and disables official self-updates. See the [build guide](../PORTING.md).

Contains code from WinMac by sahib453 and the WinMac contributors
https://github.com/sahib453/WinMac
