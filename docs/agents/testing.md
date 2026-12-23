<!-- atlas-v3:testing:start -->
# Testing and proof of work

This document is the authoritative repository policy for verification commands,
acceptance evidence, and `PASS`, `FAIL`, `BLOCKED`, and `SKIPPED` verdict
semantics.

Run surface: **local only**.

Read this guide while planning acceptance criteria, Definition of Done,
fixtures, and verification. Resolve the applicable commands and evidence rules
into each execution packet; implementation workers execute that packet without
rereading this guide.

## Commands

| Check | Command | Coverage | When | Status |
|---|---|---|---|---|
| build | `godot --headless --path . --import --quit` | Project imports; scripts parse and class names register | First, before every other check and before PR | verified |
| smoke | `godot --headless --path . --quit-after 300` | Main scene runs 300 frames with no script errors | Before PR; after each integration | verified |
| unit | `bash tests/run_all.sh` | Imports once, then every `tests/test_*.gd` and `tests/test_*.sh` (run with bash) in sorted order (new tests are picked up automatically). Keeps going past a failing test file, but stops if the import fails; exit 1 when no test files are found, on a non-zero exit or any `SCRIPT ERROR|Parse Error|FAIL:` line. `--list` prints the files without running. Word arguments filter the files by path substring (`bash tests/run_all.sh hud battery`, also with `--list`; any word matches; a filter matching nothing prints a message and exits 2; the import always runs). `-j N` (or env `RUN_ALL_JOBS=N`) runs up to N files at once, each with its own private temp `HOME`/`XDG_DATA_HOME`/`APPDATA`; the default is serial, and summary, output order and exit code are identical either way (#501; covered by `tests/test_run_all_parallel.sh`). Each PASS/FAIL summary line ends with the file's wall time (`(12s)`) and a `slowest 5:` list follows the summary, before the full output (#503). The whole run (import included) uses a throwaway `HOME`/`XDG_DATA_HOME`/`APPDATA`, so `user://` starts empty and the developer's own is never read or written (#509); INT/TERM stops the in-flight child and removes it | During implementation and before PR | verified |
| unit (one file) | `godot --headless --path . -s tests/test_<name>.gd` (shell test: `bash tests/test_<name>.sh`) | A single test file while iterating | During implementation | verified |
| flake hunt | `bash tests/flake_hunt.sh <name> [runs=20] [parallel_load=1]` (e.g. `durability 30 4`) | Repeats `tests/test_<name>.gd` `runs` times (import once up front); `parallel_load` > 1 keeps that many copies in flight (rolling pool). Same failure rule as `run_all.sh`. Prints `<name>: <failed>/<runs> failed` plus the first distinct `FAIL:` lines (and the last 15 output lines of the first failed run whose output has no failure line, e.g. a crash or kill); exit 0 only if every run passed, 2 on unknown test/usage. Not picked up by `run_all.sh`. Each run gets its own temp `HOME`/`XDG_DATA_HOME`/`APPDATA`, so `user://` is private per run (macOS: `HOME` redirects it; verified) and parallel copies do not collide on `user://` files; the dirs are removed on normal exit. INT/TERM stops every in-flight godot child, removes the temp dirs and exits 130/143; `FLAKE_HUNT_GODOT=<path to an executable>` overrides the godot command (used by `tests/test_flake_hunt_signals.sh`) | Before a PR touching a test, or to check a suspected flake | verified |
| run | `godot --path .` | Windowed game for manual feel testing by the owner | Human playtest at human-review | verified |
| lint | `gdlint scripts tests` | GDScript style | Not available until gdtoolkit is installed | unavailable |
| format | `gdformat --check scripts tests` | GDScript formatting | Not available until gdtoolkit is installed | unavailable |

`verified` means the command ran successfully here. `inferred` means configuration names it but setup did not execute it. `unavailable` is an explicit gap.

## Evidence policy

- Repository-local proof-artifact root: `test-results`.
- Clear the entire proof-artifact root before capturing evidence for each work
  package. It intentionally contains only the latest work package's evidence.
- For UI screenshots and videos, use one directory per test name beneath the
  proof-artifact root. Rerunning a test replaces that test directory.
- Visual/browser behavior: screenshot (headless viewport capture) when visual state matters; video only when motion, timing, or a multi-step interaction cannot be proved by a still image.
- Integration and non-UI behavior: captured headless test and smoke output committed under test-results/<test-name>/.
- External integration: none (local only).
- Sensitive data: no secrets or tokens in captured output; sanitize before storage.
- Any screenshot, video, test report, captured output, or other artifact cited as
  `PASS` evidence is saved beneath `test-results` and committed
  on the feature branch. The PR links to the committed path; it never describes
  an uncommitted local file as attached evidence.
- Screenshot is the default visual proof. Add video only when motion, timing, or
  a multi-step interaction is material and a still image cannot prove it. Do not
  require screenshots or video when the repository has no UI/browser surface.
- Failure-only diagnostics not cited as `PASS` evidence, such as large traces,
  may remain uncommitted when repository policy says so.
- A blocked or skipped check records the attempted command and raw failure.
- `BLOCKED`, `SKIPPED`, ambiguity, and worker self-report are never `PASS`.

Run formatting before lint review, avoid unrelated reformatting, and rerun
affected tests after automatic fixes. Give every real integration seam at least
one criterion against the real dependency. Name test accounts, seed data,
confirmation flows, and cleanup. Human-gated criteria name the prerequisite,
human action, expected result, and post-action check. Runnable work must be
startable and exercisable by a fresh context using committed instructions.

Use `PASS` when evidence proves the criterion, `FAIL` when observable behavior is
incorrect, `BLOCKED` when it cannot be observed or exercised, and `SKIPPED` only
for an approved exception with the attempted command and reason. Sanitize every
retained artifact before storage or sharing.
<!-- atlas-v3:testing:end -->
