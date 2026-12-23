#!/usr/bin/env bash
# Installs the desktop call recorder (claude-hive, game-recorder/) into addons/call_recorder/, which is git-ignored.
#   bash tools/fetch_call_recorder.sh      (before the first import, and in CI before an export)
set -euo pipefail
VER=1.0.0
SHA=91f05423cb8d765052faca53b11cc1a49fd3551bc3bac25b7e236b423202e2b2
URL="https://github.com/sql-monkey-studios/claude-hive/releases/download/call-recorder-v$VER/call-recorder-v$VER.zip"
cd "$(dirname "$0")/.."
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
curl -fsSL --retry 3 -o "$tmp/recorder.zip" "$URL"
if command -v sha256sum >/dev/null; then sum=$(sha256sum "$tmp/recorder.zip"); else sum=$(shasum -a 256 "$tmp/recorder.zip"); fi
[ "${sum%% *}" = "$SHA" ] || { echo "the call recorder's sha256 does not match" >&2; exit 1; }
rm -rf addons/call_recorder
unzip -q "$tmp/recorder.zip" # no unzip on a Windows CI runner: 7z x "$tmp/recorder.zip"
# Godot 4.6 crashes on the first headless --import of a project with an extension it has not listed yet.
mkdir -p .godot
grep -qxsF 'res://addons/call_recorder/call_recorder.gdextension' .godot/extension_list.cfg || echo 'res://addons/call_recorder/call_recorder.gdextension' >> .godot/extension_list.cfg
echo "call recorder $VER installed"
