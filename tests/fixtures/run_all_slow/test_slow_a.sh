#!/usr/bin/env bash
# fixture for tests/test_run_all_parallel.sh signal cases: records its pid (exec keeps it) and sleeps
echo $$ >>"$RUN_ALL_FIXTURE_LOG"
exec sleep 30
