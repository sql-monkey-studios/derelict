# Derelict

Loot the derelict and get out. A 2D platforming extraction shooter set in vertical alien ruins: drop into a raid, find
better gear, ally up (or don't), and reach an extract before someone takes it all off your body.

- Engine: Godot 4.6
- Run: `godot --path .`
- Design: [docs/design.md](docs/design.md)

## Exporting

Desktop client presets live in `export_presets.cfg` (Windows Desktop, macOS, Linux x86_64). They ship the whole game and
leave out `tests/`, `docs/`, `tools/` and `test-results/`. Install the Godot 4.6 export templates first (Editor >
Manage Export Templates, or the `.tpz` from godotengine.org). Output goes to `build/` (git-ignored).

```
mkdir -p build
godot --headless --path . --export-release "Windows Desktop" build/derelict.exe
godot --headless --path . --export-release "macOS" build/derelict.zip
godot --headless --path . --export-release "Linux" build/derelict.x86_64
```

The presets hold no secrets: the Steam app id, signing identity and notarization fields are blank for the owner to fill
in. The macOS preset is universal, so `project.godot` enables Import ETC2 ASTC (Rendering > Textures > VRAM Compression). The bundle
id `com.derelict.game` is a placeholder; replace it. Unsigned macOS builds need signing and notarizing before they run on other Macs.

<!-- atlas-v3:readme:start -->
## Atlas

This repo uses Atlas, a Claude Code plugin that acts as a shared path for AI-assisted development — generated, customizable policies, guidelines, and guardrails that keep agent-driven work safe and consistent without locking teams into one rigid workflow. Read [`docs/atlas-operators-guide.md`](./docs/atlas-operators-guide.md) for how to work in this repo, in plain language, and the **Atlas** section in [`CLAUDE.md`](./CLAUDE.md) for the policy the agents follow.

Everything Atlas generated here — hooks, the `CLAUDE.md` section, `docs/agents/` — is a **base recommendation**, not fixed policy. Adapt it to this project's actual needs and processes.
<!-- atlas-v3:readme:end -->
