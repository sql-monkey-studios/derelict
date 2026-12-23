#!/usr/bin/env bash
# fixture for tests/test_run_all_parallel.sh: passes, and logs its HOME
[ -n "$RUN_ALL_FIXTURE_LOG" ] && echo "$HOME" >>"$RUN_ALL_FIXTURE_LOG"
echo "pass fixture ok"
sleep 1
