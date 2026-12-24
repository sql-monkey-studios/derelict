# Derelict

Loot the derelict and get out. A 2D platforming extraction shooter set in vertical alien ruins: drop into a raid, find
better gear, ally up (or don't), and reach an extract before someone takes it all off your body.

- Engine: Godot 4.6
- Run: `godot --path .`
- Design: [docs/design.md](docs/design.md)

## Exporting

Desktop client presets live in `export_presets.cfg` (Windows Desktop, macOS, Linux x86_64). They ship the whole game and
leave out `tests/`, `docs/`, `tools/` and `test-results/`. Install the Godot 4.6 export templates first (Editor >
Manage Export Templates, or the `.tpz` from godotengine.org). Output goes to `build/` (git-ignored). Run
`bash tools/fetch_call_recorder.sh` first (it needs `unzip`): without it a build has no screen recording for dev calls.

```
mkdir -p build
godot --headless --path . --export-release "Windows Desktop" build/derelict.exe
godot --headless --path . --export-release "macOS" build/derelict.zip
godot --headless --path . --export-release "Linux" build/derelict.x86_64
```

The presets hold no secrets: the Steam app id, signing identity and notarization fields are blank for the owner to fill
in. The macOS preset is universal, so `project.godot` enables Import ETC2 ASTC (Rendering > Textures > VRAM Compression). macOS
builds are ad-hoc signed, not notarized.

## Releases

Derelict is on itch at <https://pookman4.itch.io/derelict>. Every push to `main` that changes the game tags the next patch
version (`auto-release.yml`), and `release.yml` builds that tag for Windows, macOS and Linux and pushes it to itch. Nobody tags
or uploads by hand. For a new minor or major version, push the tag yourself (`git tag v0.2.0 && git push origin v0.2.0`);
later releases count up from it.

The itch push needs the repo secret `BUTLER_API_KEY`. Without it the builds are only kept on the workflow run.

The same release deploys the playtest server ("Join online", `tools/raidserver`), which needs the repo secret
`FLY_API_TOKEN`, a deploy token for that Fly app only. Without it that job fails and the release is marked red.

To play, install the game with the [itch app](https://itch.io/app), which keeps it up to date. A copy downloaded in the
browser does not update itself. The builds are not notarized or signed by a known publisher, so a browser copy warns on
first start: on macOS, allow it in System Settings > Privacy & Security; on Windows, choose More info > Run anyway.

<!-- atlas-v3:readme:start -->
## Atlas

This repo uses Atlas, a Claude Code plugin that acts as a shared path for AI-assisted development — generated, customizable policies, guidelines, and guardrails that keep agent-driven work safe and consistent without locking teams into one rigid workflow. Read [`docs/atlas-operators-guide.md`](./docs/atlas-operators-guide.md) for how to work in this repo, in plain language, and the **Atlas** section in [`CLAUDE.md`](./CLAUDE.md) for the policy the agents follow.

Everything Atlas generated here — hooks, the `CLAUDE.md` section, `docs/agents/` — is a **base recommendation**, not fixed policy. Adapt it to this project's actual needs and processes.
<!-- atlas-v3:readme:end -->
