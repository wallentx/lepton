#!/bin/bash

function println()
{
    printf '%s\n' "$@"
}

function print()
{
    printf '%s' "$@"
}

function die()
{
    printf '%s\n' "$@" >&2
    exit 1
}

function container_pid()
{
    print "$(podman inspect -f '{{.State.Pid}}' "lepton-${LEPTON_CONTEXT}" 2>/dev/null || true)"
}

function gdb_port()
{
    if [[ -n "${LEPTON_GDB_PORT:-}" ]]; then
        print "${LEPTON_GDB_PORT}"
        return
    fi
    podman inspect -f '{{ index .Config.Labels "gdb_port" }}' "lepton-${1:-${LEPTON_CONTEXT}}" 2>/dev/null || true
}

function lldb_port()
{
    if [[ -n "${LEPTON_LLDB_PORT:-}" ]]; then
        print "${LEPTON_LLDB_PORT}"
        return
    fi
    podman inspect -f '{{ index .Config.Labels "lldb_port" }}' "lepton-${1:-${LEPTON_CONTEXT}}" 2>/dev/null || true
}

function adb_port()
{
    if [[ -n "${LEPTON_ADB_PORT:-}" ]]; then
        print "${LEPTON_ADB_PORT}"
        return
    fi
    podman inspect -f '{{ index .Config.Labels "adb_port" }}' "lepton-${1:-${LEPTON_CONTEXT}}" 2>/dev/null || true
}

function adb_tls_port()
{
    if [[ -n "${LEPTON_ADB_TLS_PORT:-}" ]]; then
        print "${LEPTON_ADB_TLS_PORT}"
        return
    fi
    podman inspect -f '{{ index .Config.Labels "adb_tls_port" }}' "lepton-${1:-${LEPTON_CONTEXT}}" 2>/dev/null || true
}

# The USB network links to development machines, which SteamOS sets up in devkit mode (usbN for
# USB-C port N, see typec-plug-event.sh in holo), as a pattern. Unencrypted adb on adb_port is only
# forwarded and published there.
function adb_usb_interfaces()
{
    print "${LEPTON_ADB_USB_INTERFACES:-usb*}"
}

function adb_pairing_port()
{
    if [[ -n "${LEPTON_ADB_PAIRING_PORT:-}" ]]; then
        print "${LEPTON_ADB_PAIRING_PORT}"
        return
    fi
    podman inspect -f '{{ index .Config.Labels "adb_pairing_port" }}' "lepton-${1:-${LEPTON_CONTEXT}}" 2>/dev/null || true
}

# An id that is unique per machine (e.g. per Steam Frame) and stable across reboots and
# reinstalls of lepton: a hash of /etc/machine-id, so the machine id itself isn't exposed
# on the network.
function lepton_machine_id()
{
    local MACHINE_ID="$(cat /etc/machine-id 2>/dev/null || true)"
    if [[ -z "${MACHINE_ID}" ]]; then
        MACHINE_ID="$(cat /proc/sys/kernel/hostname)"
    fi
    printf '%s' "lepton-adb-${MACHINE_ID}" | sha256sum | cut -c1-12
}

# The name of the adb-over-TLS and pairing mDNS instances:
# android-<machine id>-lepton-<context>.
function adb_tls_instance_name()
{
    local CONTEXT="${1:-${LEPTON_CONTEXT}}"
    print "$(adb_guid)-lepton-${CONTEXT}"
}

# The guid adbd hands to hosts that pair with it: android-<machine id>. The host then
# auto-connects to every _adb-tls-connect._tcp instance whose name starts with it, i.e. to
# all contexts on this machine, which share the keys of the paired hosts.
function adb_guid()
{
    print "android-$(lepton_machine_id)"
}

# Faster alternative to invoking $(basename foo)
function lepton_basename()
{
    print "${1##*/}"
}

STEAM_LOG_PATH="$HOME/.steam/steam/logs"

function lepton_version()
{
    cat "$(dirname "${LEPTON_DIR}")/version.txt" 2>/dev/null ||
    git -C "${LEPTON_DIR}" describe HEAD 2>/dev/null ||
    echo "<unknown version>"
}

function lepton_rootfs_version()
{
    cat "$(dirname "${LEPTON_DIR}")/images/version.txt" 2>/dev/null ||
    echo "<unknown version>"
}

function lepton_log_file()
{
    local CONTEXT="${1:-${LEPTON_CONTEXT}}"
    print "${1:-/${STEAM_LOG_PATH}/lepton-${CONTEXT}.log}"
}


function log_to_file()
{
    local LEPTON_LOG_FILE="$(lepton_log_file)"

    mv "${LEPTON_LOG_FILE}" "${LEPTON_LOG_FILE%.log}.prev.log" 2>/dev/null || true

    exec 1> >(uninherit_lepton_lock; grep --line-buffered -v "skipping destruction (fork without exec?)" | grep --line-buffered -v "from LD_PRELOAD cannot be preloaded" | tee "${LEPTON_LOG_FILE}" || true) 2>&1

    # When we start logging to file, we want to make it easy to differentiate different runs, so let's print empty lines, the date, and the PID:
    printf "\n\nLepton %s (rootfs %s) starting up at %s\n" "$(lepton_version)" "$(lepton_rootfs_version)" "$(date)"
}

function prepend_subsys()
{
    local SUBSYS="${1}"
    local COLOR="${_RED}"
    # Special-case sysbake
    if [[ "${SUBSYS}" == "sysbake" ]]; then
        COLOR="${_GREEN}"
    fi

    exec 1> >(sed -u "s/^/[${COLOR}${1}${_PLAIN}]: /")
    exec 2>&1
}

# Reads the value of a current setting and appends a new value onto
# the end of it, (colon-separated) but not including an empty entry
# at the beginning of the list.
function settings_path_insert()
{
    local VAR_NAME="${1}"
    local VALUE="${2}"

    cat <<-EOF
${VAR_NAME}=\$(settings get global ${VAR_NAME});
if [ "\${${VAR_NAME}}" = "null" ]; then
settings put global ${VAR_NAME} ${VALUE};
else
settings put global ${VAR_NAME} \${${VAR_NAME}}:${VALUE};
fi;
EOF
}

function colon_path_list()
{
    local IFS=:
    println "$*"
}

function lock_lepton()
{
    if ! flock --timeout "${LEPTON_LOCK_TIMEOUT:-10}" "${LEPTON_LOCKFD}"; then
        echo "WARNING: Failed to acquire the lepton lock."
    fi
}

function unlock_lepton()
{
    flock -u "${LEPTON_LOCKFD}"
}

function uninherit_lepton_lock()
{
    exec {LEPTON_LOCKFD}>&-
}

