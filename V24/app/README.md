# Series X sessions

In Silvex 2.4.1 (41), **Play** keeps the usual trust prompt, log and **Stop** button. Automatic sends a supported game to the embedded V24 helper, which can only launch a session through Silvex. Manual uses the standard engine scripts and keeps compatible graphics choices. Both modes select Series X. Linked launchers keep their existing behavior.

## Preparing an automatic session

[Setup.swift](Setup.swift) checks Rosetta and Metal support. [Provision.swift](Provision.swift) verifies the bundled 1.3-20 engine and prepares a private runtime. A matching initialized engine can supply Apple's graphics files. Otherwise, [Toolkit.swift](Toolkit.swift) mounts the selected Game Porting Toolkit image and its Evaluation image read-only and checks the Apple signatures.

[Hardware.swift](Hardware.swift) starts from the [same profile](profile.json) on every Mac. It checks memory, cooling, power and GPU features separately.

- Fanless Macs prepare shaders one job at a time and keep the native 1080p target. A 16 GB Mac with hardware ray tracing keeps a 512 MiB position pool and limits the DirectStorage read cache to 256 MiB.
- Macs without hardware ray queries use estimated lighting. Apple7 and Apple8 GPUs use the Metal 3 queue.
- The helper can enable ray tracing batches on actively cooled Apple10 Pro, Max and Ultra models with at least 24 GiB of unified memory, Metal 4 and hardware ray queries. This requires normal memory pressure, nominal thermals and Low Power Mode off.

[Runtime.swift](Runtime.swift) verifies both V24 libraries and stages them with the engine support files. [Warmup.swift](Warmup.swift) prepares shaders and pipelines in sequence and checks each stage before reusing its cache. [Planning.swift](Planning.swift) checks the plan again before launch. Critical memory or thermal pressure blocks startup. If the plan changes, click **Play** again to prepare the matching cache.

## Local data

All paths below are relative to `~/Library/Application Support/`.

| Build | Library | Saves | Automatic runtime |
| --- | --- | --- | --- |
| Silvex.app | `Silvex/` | `Silvex/Saves/` | `Silvex-SeriesX-Runtime-1.3-20/` |
| Silvex 2.4.1 V24.app | `Silvex-V24-Fork/` | `Silvex-V24-Fork/session/Saves/` | `Silvex-V24-Runtime-1.3-20/` |

The standard build leaves the manual engine in place. The test build keeps existing Silvex saves separate and disables official self-updates. See the [build guide](../PORTING.md).

Contains code from WinMac by sahib453 and the WinMac contributors
https://github.com/sahib453/WinMac
