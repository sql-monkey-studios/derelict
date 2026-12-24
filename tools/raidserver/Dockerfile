# The playtest server (#821): the game from this repo run by the Godot editor binary, which is a debug build, so the debug
# login works behind the join code. Build context: the repo root. One image for both process groups (fly.toml).
FROM debian:bookworm-slim

# Change these together with .github/workflows/ci.yml.
ARG GODOT_VERSION=4.6.2-stable
ARG GODOT_SHA256=30e6b6d141f0cd5bebd629ad1d0ef1324e60091bb20662d026b402ba58c59937
# The release this image is, e.g. 0.1.4; empty for a build from a branch.
ARG VERSION=

RUN apt-get update \
	&& apt-get install -y --no-install-recommends ca-certificates curl unzip python3 libfontconfig1 \
	&& rm -rf /var/lib/apt/lists/*

RUN zip="Godot_v${GODOT_VERSION}_linux.x86_64.zip" \
	&& curl -fsSL --retry 3 -o "/tmp/$zip" "https://github.com/godotengine/godot/releases/download/${GODOT_VERSION}/$zip" \
	&& echo "${GODOT_SHA256}  /tmp/$zip" | sha256sum -c - \
	&& unzip -q "/tmp/$zip" -d /tmp/godot \
	&& mv "/tmp/godot/${zip%.zip}" /usr/local/bin/godot \
	&& chmod +x /usr/local/bin/godot \
	&& rm -rf /tmp/godot "/tmp/$zip"

COPY . /game

# The version the client compares with its own, then the import; Godot exits 0 on broken scripts, so fail on the output.
RUN if [ -n "$VERSION" ]; then sed -i "s|^config/name=|config/version=\"$VERSION\"\nconfig/name=|" /game/project.godot; fi \
	&& godot --headless --path /game --import --quit >/tmp/import.log 2>&1 \
	&& ! grep -E 'SCRIPT ERROR|Parse Error|Failed to load script' /tmp/import.log

ENV RAID_VERSION=$VERSION
