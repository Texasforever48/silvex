# V24 Metal for Silvex 2.4.1 (build 41)

Modified by Texasforever48 on 2026-12-28. [Silvex engine 1.3-20](https://github.com/zidhuship/silvex/releases/tag/engine-1.3-20) is based on WinMac 0.1.19. Released under GPL-3.0-or-later without warranty. See [LICENSE](../LICENSE), [NOTICE](NOTICE) and [NOTICE-Silvex](NOTICE-Silvex).

- The [rendering patch](../patches/render.patch) changes eight files and adds nineteen headers. It adds CPU batch preparation, compact draw records, ray tracing geometry packing, native 1080p anti-aliasing, frame pacing and a compact performance overlay. Both bridge libraries preserve ABI 42 and the order of all 32 Wine entries.
- Automatic uses the embedded V24 helper. It checks GPU capabilities, cooling and memory before shader preparation and separates cache variants. Manual keeps the existing engine and compatible graphics choices. Both modes use Series X. Linked launchers keep their existing behavior.
- The standard build retains the Silvex bundle identifier, library and saves. The isolated test build has its own identity, library, saves and runtime, with official self-updates disabled.

The helper's `Contents/Resources/Source.zip` includes the helper and bridge sources, patch, profile, notices, build tools and checks. The full checkout includes the launcher changes and [build guide](../PORTING.md). Neither build includes games, personal saves or Apple's toolkit.

Contains code from WinMac by sahib453 and the WinMac contributors
https://github.com/sahib453/WinMac
