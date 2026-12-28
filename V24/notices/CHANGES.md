# Series X defaults for Silvex 2.4.1 (build 41)

Modified by Texasforever48 on 2026-12-28. Silvex engine 1.3-20 is based on WinMac 0.1.19. Released under GPL-3.0-or-later without warranty. See [LICENSE](../LICENSE), [NOTICE](NOTICE) and [NOTICE-Silvex](NOTICE-Silvex).

- Automatic and manual sessions select Series X. The launcher checks hardware before preparation, separates caches by configuration and preserves compatible manual choices. Linked launchers keep their existing behavior.
- The embedded helper uses the original arm64 and x86_64 Metal libraries from [engine 1.3-20](https://github.com/zidhuship/silvex/releases/tag/engine-1.3-20). Both builds start from the same 92-entry profile. No custom renderer source is included.
- The standard build retains the Silvex bundle identifier, library, saves and manual engine. Automatic sessions use a private runtime. The optional test build has its own identity, library, saves and runtime, with official self-updates disabled.

The helper's `Contents/Resources/Source.zip` includes the helper source, profile, notices, build tools and checks. The full checkout includes the Silvex launcher changes and [build guide](../PORTING.md). The matching engine source is available with the engine release. Neither build includes games, personal saves or Apple's toolkit.

Contains code from WinMac by sahib453 and the WinMac contributors
https://github.com/sahib453/WinMac
