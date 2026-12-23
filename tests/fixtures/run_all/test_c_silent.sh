#!/usr/bin/env bash
# fixture for tests/test_run_all_parallel.sh: non-zero exit with no FAIL: line
[ -n "$RUN_ALL_FIXTURE_LOG" ] && echo "$HOME" >>"$RUN_ALL_FIXTURE_LOG"
echo "quiet crash"
exit 3
