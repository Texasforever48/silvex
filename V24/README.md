# Series X defaults for Silvex 2.4.1

This change adds Series X defaults to Silvex 2.4.1 (build 41). It uses the original Metal libraries in [engine 1.3-20](https://github.com/zidhuship/silvex/releases/tag/engine-1.3-20). The embedded V24 helper checks the Mac and prepares supported games when you click **Play**. No custom renderer is included.

Both builds start with the same [92-entry profile](app/profile.json). Automatic targets native 1920 × 1080 at 24 FPS with frame generation off. Hardware support and available resources determine the final settings. Manual mode keeps compatible user choices.

## Choose a build

- **Silvex.app** keeps the usual Silvex identity, library, saves and manual engine. Automatic sessions use their own runtime.
- **Silvex 2.4.1 V24.app** is an isolated test build with its own library, saves and runtime. Official self-updates are disabled.

For the embedded helper, use Apple Silicon, macOS 26.4 or later and Rosetta. See [first use](Start%20Here.txt), [session details and data paths](app/README.md) and [build instructions](PORTING.md).

Local builds are signed ad hoc and have not been notarized. Games, personal saves and Apple's toolkit are excluded. See the [GPL license](LICENSE), [changes](notices/CHANGES.md), [engine credits](notices/NOTICE) and [Silvex credits](notices/NOTICE-Silvex).

Contains code from WinMac by sahib453 and the WinMac contributors
https://github.com/sahib453/WinMac
