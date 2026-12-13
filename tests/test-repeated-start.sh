#!/bin/bash

TESTS_DIR=$( cd -- "$( dirname -- "${BASH_SOURCE[0]}" )" &> /dev/null && pwd )
source "$TESTS_DIR"/test-common.sh

prepare_tests

max_parallel=$(( $(nproc) / 4 ))
(( max_parallel < 1 )) && max_parallel=1
# Start new instances for this long, then wait for the running ones
duration=$((20 * 60))
# But at most this many. Each instance gets its own context, and CI prepares a
# cgroup for each of them up front (see .ci_scripts/run-tests.sh).
total=1000

function run_test() {
    local i="$1"
    local name="test-instance-${i}"

    test_log "PASS$i"

    (
        ret=0
        LEPTON_ADB_PORT=$((5554 + i)) \
        LEPTON_GDB_PORT=$((1336 + i)) \
        LEPTON_LLDB_PORT=$((2336 + i)) lepton start "${name}" || ret=$?
        if (( ret != 0 )); then
            test_log "$name failed to start (exit status $ret)."
        fi
        # Keep the exit status, so that run_test counts this as a failure
        exit "$ret"
    ) &
    start_pid=$!

    if ! wait_for_boot "$name" 1500; then
        lepton stop "$name" || true
        # Make sure the start process is gone before freeing the slot,
        # otherwise we can exceed max_parallel.
        wait "${start_pid}" || true
        return 1
    fi

    lepton stop "$name" || true

    # lepton start must succeed, also when it's stopped right after booting
    if ! wait "${start_pid}"; then
        return 1
    fi

    return 0
}

# Let's not waste too much time, many containers start at the same time
# But it means we need to fix ports ourselves
export LEPTON_LOCK_TIMEOUT=0
export LEPTON_NO_PORT_FORWARDING=true
export LEPTON_PS_PACKAGES=false

failed=0
running=0

i=0
while (( SECONDS < duration && i < total )); do
    # Wait until *any* running test finishes, not a specific slot,
    # so one slow test doesn't block the whole pool.
    if (( running >= max_parallel )); then
        if ! wait -n; then
            failed=$((failed + 1))
        fi
        running=$((running - 1))
        continue
    fi

    i=$((i + 1))
    run_test "$i" &
    running=$((running + 1))
done

# Wait for remaining tests.
while (( running > 0 )); do
    if ! wait -n; then
        failed=$((failed + 1))
    fi
    running=$((running - 1))
done

if (( failed > 0 )); then
    test_log "test repeated start test failed $failed of $i times."
    test_failure
fi

test_log "test repeated start test finished"
