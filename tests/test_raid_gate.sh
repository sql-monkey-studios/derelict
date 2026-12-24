#!/usr/bin/env bash
# The playtest server's gate (#821): tools/raidserver/test_gate.py.
set -u
cd "$(dirname "$0")/.."
if ! python3 -c '' >/dev/null 2>&1; then
	echo "SKIP: no python3 here (CI runs it)"
	exit 0
fi
PYTHONDONTWRITEBYTECODE=1 python3 -m unittest discover -s tools/raidserver -p 'test_gate.py' -t tools/raidserver
