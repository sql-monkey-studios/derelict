#!/usr/bin/env bash
# fixture for tests/test_run_all_parallel.sh: prints a FAIL: line
[ -n "$RUN_ALL_FIXTURE_LOG" ] && echo "$HOME" >>"$RUN_ALL_FIXTURE_LOG"
echo "FAIL: fixture failure"
sleep 1
