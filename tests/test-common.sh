#!/bin/bash

# Prints to the job log. During CI (see .ci_scripts/run-tests.sh), stdout and
# stderr only go to test-output.log, and TEST_CONSOLE_FD is the job log.
function test_console()
{
    if [[ -n "${TEST_CONSOLE_FD:-}" ]]; then
        printf '%s\n' "$*" >&"${TEST_CONSOLE_FD}"
    else
        printf '%s\n' "$*"
    fi
}

function test_log()
{
    test_console "${TEST_PREFIX}$*"
    echo "${TEST_PREFIX}$*" >> "${TEST_LOGFILE}"
}

function monitor_logcat()
{
    while true; do
        sleep 1
        lepton logcat "$1" --full | sed "s/^/[$1] /" | while IFS= read -r line; do
                echo "${line}" >> "${TEST_LOGFILE}"
            done
    done || true
}

function test_failure()
{
    lepton ps >> "${TEST_LOGFILE}"
    ps fax >> "${TEST_LOGFILE}"
    dmesg >> "${TEST_LOGFILE}"
    test_log "TEST FAILED, CHECK ARTIFACTS FOR DETAILED LOGS!"
    kill -9 "${TEST_PID}"
    exit 1
}

function print_screen()
{
    lepton run "$1" screencap -p > screen.png
    test_log "$(chafa -s 640 --symbols all screen.png)"
}

function container_state()
{
    local s="" n pid
    for n in "lepton-$1" "lepton-steamlaunch-$1"; do
        s="$(podman container inspect -f '{{.State.Status}}|{{index .Config.Labels "lepton_pid"}}' "$n" 2>/dev/null || true)"
        [[ -n "$s" ]] && break
    done

    pid="${s#*|}"
    s="${s%%|*}"

    # Same rule as lepton ps: Created only counts while its lepton process is alive
    if [[ "$s" == created && ! ( -n "$pid" && -d "/proc/$pid" ) ]]; then
        s="dead"
    fi

    case "$s" in
        running|created) echo green ;;
        "")              ;;            # neither exists: not created yet / gone
        *)               echo red ;;
    esac
}

function wait_for_start()
{
    local max_time="${2:-30}"
    local end=$((SECONDS + max_time))
    while [[ "$(container_state "$1")" != "green" ]]; do
        if (( SECONDS >= end )); then
            test_log "container $1 failed to spin up within ${max_time} seconds."
            return 1
        fi
        test_log "Waiting for container $1 to start"
        sleep 1
    done
    return 0
}

# Waits up to 30 seconds until a process matching the pgrep arguments exists, e.g.
# `wait_for_process lldb-server`, `wait_for_process -x lldb` (exact name, so that
# lldb-server doesn't count) or `wait_for_process -f org.some.app` (full command line).
function wait_for_process()
{
    local end=$((SECONDS + 30))
    until pgrep "$@" >/dev/null; do
        if (( SECONDS >= end )); then
            test_log "process '$*' failed to spin up within 30 seconds."
            return 1
        fi
        test_log "Waiting for '$*' to start"
        sleep 1
    done
    return 0
}

# Waits up to 30 seconds until no process matches the pgrep arguments anymore.
function wait_for_process_exit()
{
    local end=$((SECONDS + 30))
    while pgrep "$@" >/dev/null; do
        if (( SECONDS >= end )); then
            test_log "process '$*' failed to exit within 30 seconds."
            return 1
        fi
        test_log "Waiting for '$*' to exit"
        sleep 1
    done
    return 0
}

# Waits until something on this host listens on TCP port $1 (IPv4 or IPv6), for up
# to $2 (default 30) seconds. Unlike connecting to it, this doesn't use up the one
# connection of a `busybox nc -l` and doesn't depend on which address it binds to.
function wait_for_listen()
{
    local port="$1" max_time="${2:-30}"
    local end=$((SECONDS + max_time))
    local hex
    hex="$(printf '%04X' "${port}")"
    # local_address is ADDR:PORT in hex, state 0A is LISTEN
    until { cat /proc/net/tcp; cat /proc/net/tcp6 2>/dev/null || true; } |
            awk -v port=":${hex}" '$4 == "0A" && substr($2, length($2) - 4) == port { found = 1 } END { exit !found }'; do
        if (( SECONDS >= end )); then
            test_log "port ${port} is not listening after ${max_time} seconds."
            return 1
        fi
        test_log "Waiting for port ${port} to listen"
        sleep 1
    done
    return 0
}

# adb is only served in devmode, over TLS, to paired hosts (ro.adb.secure=1). Instead of pairing
# through Settings, add this host's adb key to the adb_keys of all contexts (in
# ~/.config/lepton/keys, see debugging.md), then connect.
function connect_adb()
{
    local context="$1" port="${2:-6555}"
    local adb=/usr/lib/android-sdk/platform-tools/adb

    # Creates ~/.android/adbkey.pub if there is none yet.
    "${adb}" start-server
    local keys_dir="${HOME}/.config/lepton/keys"
    mkdir -p "${keys_dir}"
    if ! grep -qxF "$(cat ~/.android/adbkey.pub)" "${keys_dir}/adb_keys" 2>/dev/null; then
        cat ~/.android/adbkey.pub >> "${keys_dir}/adb_keys"
    fi
    wait_for_listen "${port}" || return 1

    # Retry for a while: the port is forwarded before adbd listens, and adbd may not take the
    # key right away. If it never does, log what the host and the container see.
    local end=$((SECONDS + 30))
    until [[ "$("${adb}" connect "localhost:${port}" 2>&1)" == *"connected to"* ]] &&
          [[ "$(timeout 10 "${adb}" -s "localhost:${port}" get-state 2>/dev/null)" == "device" ]]; do
        if (( SECONDS >= end )); then
            test_log "adb failed to connect to ${context} on port ${port} within 30 seconds."
            test_log "host key: $(cut -c1-32 ~/.android/adbkey.pub 2>&1)"
            test_log "host keys: $(ls -ln "${keys_dir}" 2>&1; cut -c1-32 "${keys_dir}/adb_keys" 2>&1)"
            test_log "container keys: $(lepton run "${context}" sh -c 'id; ps -A -o USER,PID,NAME | grep adbd
                getprop ro.lepton.adb_keys_dir; ls -ln /lepton/config /lepton/config/keys
                cut -c1-32 /lepton/config/keys/adb_keys' 2>&1 || true)"
            return 1
        fi
        "${adb}" disconnect "localhost:${port}" >/dev/null 2>&1 || true
        sleep 1
    done
}

function wait_for_boot()
{
    local name="$1" max_time="${2:-30}"
    local end=$((SECONDS + max_time))
    local left

    until [[ "$(container_state "$name")" == "green" ]]; do
        if (( SECONDS >= end )); then
            test_log "container $name failed to spin up within ${max_time} seconds."
            return 1
        fi
        sleep 0.2
    done

    # "green" includes Created, where `lepton run` is still refused,
    # so a fast failure here means "not running yet": retry until the deadline.
    while :; do
        left=$(( end - SECONDS ))
        if (( left <= 0 )); then
            test_log "container $name failed to reach boot complete within ${max_time} seconds."
            return 1
        fi
        if timeout -k 5 "$left" lepton run "$name" sh -c \
            'until [ "$(getprop sys.boot_completed)" = 1 ]; do sleep 0.2; done' 2>/dev/null; then
            return 0
        fi
        if [[ "$(container_state "$name")" == "red" ]]; then
            test_log "container $name died while waiting for boot."
            return 1
        fi
        sleep 0.2
    done
}

function wait_for_app()
{
    local container="$1" app="$2" max_time="${3:-30}"
    local end=$((SECONDS + max_time))
    local pids state

    while :; do
        pids="$(lepton run "$container" pidof "$app" 2>/dev/null || true)"
        pids="${pids//$'\r'/}"
        # Only accept real PIDs, not error text that ended up on stdout.
        if grep -qE '^[[:space:]]*[0-9]+([[:space:]]+[0-9]+)*[[:space:]]*$' <<< "$pids"; then
            return 0
        fi

        if (( SECONDS >= end )); then
            test_log "app ${app} failed to start in ${container} within ${max_time} seconds."
            state="$(container_state "$container")"
            if [[ "$state" == "green" ]]; then
                lepton run "$container" getprop 2>&1 || true
                lepton run "$container" dumpsys 2>&1 || true
            else
                test_log "container ${container} is no longer running (state: ${state:-gone})"
            fi
            print_screen "$container" || true
            return 1
        fi

        if [[ "$(container_state "$container")" == "red" ]]; then
            test_log "container ${container} died while waiting for app ${app}."
            return 1
        fi

        test_log "Waiting for app ${app} in ${container}"
        sleep 1
    done
}

function get_ns_pids()
{
    awk '/^NSpid:/ {for (i=2; i<=NF; i++) print $i}' /proc/$(pidof "$1")/status
}

function prepare_tests()
{
    export TEST_PID="$$"

    export PATH="$(pwd):$PATH"

    if [[ "${1:-}" != "--keep-colors" ]]; then
        export _RED="RED: "
        export _GREEN="GREEN: "
        export _PLAIN="PLAIN: "

        sed -i "s/_RED=\"\"/_RED=\"RED: \"/g" "$(which lepton)"
        sed -i "s/_GREEN=\"\"/_GREEN=\"GREEN: \"/g" "$(which lepton)"
        sed -i "s/_PLAIN=\"\"/_PLAIN=\"PLAIN: \"/g" "$(which lepton)"
    fi
}

