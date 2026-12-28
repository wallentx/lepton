#!/bin/bash

if [[ "${LIBLEPTON_STRICT:-true}" == "true" ]]; then
    set -euo pipefail
fi
LEPTON_DIR=$( cd -- "$( dirname -- "${BASH_SOURCE[0]}" )" &> /dev/null && pwd )

# Global storage locations
LEPTON_ENTRYPOINT="${LEPTON_DIR}/../lepton"
LEPTON_DATA_DIR="${HOME}/.local/share/lepton/contexts"

STEAM_PATH="${HOME}/.local/share/Steam"
STEAMAPPS_PATH="${STEAM_PATH}/steamapps"

APK_AUTO_INSTALL_DIR="${HOME}/lepton_auto_install_apks"

MDNS_PUBLISH_PATH="${LEPTON_DIR}/mdns_publisher/bin/lepton-mdns-publish"

# Include our libraries of functionality
source "${LEPTON_DIR}/utils.sh"
source "${LEPTON_DIR}/networking.sh"
source "${LEPTON_DIR}/mounting.sh"
source "${LEPTON_DIR}/app_metadata.sh"
source "${LEPTON_DIR}/properties.sh"
source "${LEPTON_DIR}/baking.sh"
source "${LEPTON_DIR}/vulkan_layers.sh"
source "${LEPTON_DIR}/perfetto.sh"
source "${LEPTON_DIR}/performance_debugging.sh"
source "${LEPTON_DIR}/gdb.sh"
source "${LEPTON_DIR}/strace.sh"
source "${LEPTON_DIR}/debug.sh"

function steamos_devmode_enabled()
{
    [[ -e "/etc/steamos-devkit-enabled" ]]
}

function create_prefix()
{
    if [[ -z "${LEPTON_PREFIX:-}" ]]; then
        export LEPTON_PREFIX=$(mktemp -d -t lepton-context.XXXXXXXXXX)
    fi
}

function prepare_baked_data_for_removal()
{
    # Clear workdirs first
    if is_app; then
        local APP_WORKDIR="$(app_workdir $@)"
        if [[ -d "${APP_WORKDIR}" ]]; then
            chmod -R 700 "${APP_WORKDIR}"
            rm -rf "${APP_WORKDIR}"
        fi
    fi

    local DATA_WORKDIR="$(data_workdir $@)"
    if [[ -d "${DATA_WORKDIR}" ]]; then
        chmod -R 700 "${DATA_WORKDIR}"
        rm -rf "${DATA_WORKDIR}"
    fi

    local DATA_DIR="$(data_mount_path $@)"
    if [[ -d "${DATA_DIR}" ]]; then
        chmod -R 700 "${DATA_DIR}"
    fi

    local APPDATA_DIR="$(app_datadir $@)"
    if [[ -d "${APPDATA_DIR}" ]]; then
        chmod -R 700 "${APPDATA_DIR}"
    fi
}


function clear_baked_app_data()
{
    REASON="$1"
    shift

    if [[ "${LEPTON_NO_CLEANUP:-false}" != "false" ]]; then
        println "Skipping clearing baked app data due to env LEPTON_NO_CLEANUP"
    else
        println "Clearing baked app data due to ${REASON}"

        prepare_baked_data_for_removal $@
        rm -rf "$(get_baked_app_data_dir $@)"
    fi
}

function remove_prefix()
{
    if [[ -n "${LEPTON_PREFIX:-}" ]]; then
        prepare_baked_data_for_removal

        # clear the whole prefix
        rm -rf "${LEPTON_PREFIX}"
    fi
}

function prefix()
{
    if [[ -z "${LEPTON_PREFIX:-}" ]]; then
        export LEPTON_PREFIX="$(podman inspect -f '{{ index .Config.Labels "PREFIX" }}' "lepton-${1:-${LEPTON_CONTEXT}}" 2>/dev/null || true)"
    fi

    if [[ -z "${LEPTON_PREFIX:-}" ]]; then
        die "${1:-${LEPTON_CONTEXT}}: no prefix!"
    fi

    print "${LEPTON_PREFIX}"
}

function data_mount_path()
{
    print "$(get_baked_app_data_dir $@)/data_overlay"
}

# The workdir must be in the same filesystem as the upperdir
function data_workdir()
{
    print "$(get_baked_app_data_dir $@)/data_workdir"
}

function app_workdir()
{
    print "$(get_baked_app_data_dir $@)/app_workdir"
}

function app_datadir()
{
    print "$(get_baked_app_data_dir $@)/app_overlay"
}

function setup_container()
{
    cleanup_container

    # Look up the container's addresses once, they are needed all over the setup
    cache_podman_ips

    # Mount in vulkan layers, if requested by certain environment variables
    enable_vulkan_layers

    setup_mounts

    export WAYLAND_DISPLAY="${GAMESCOPE_WAYLAND_DISPLAY:-gamescope-0}"
    export PULSE_RUNTIME_PATH="$XDG_RUNTIME_DIR/pulse"

    # Workaround for users who are stuck on older OS versions; drop this
    # once everyone is post https://swarm.valve.org/changes/9821351
    # Once that is true, also drop explicit `PULSE_RUNTIME_PATH` and just
    # assume it'll always be relative to `XDG_RUNTIME_DIR`.  This will require
    # a change to `mounting.sh` as well.
    if [[ ! -e "${XDG_RUNTIME_DIR}/${WAYLAND_DISPLAY}" ]]; then
        if [[ -z "${GAMESCOPE_WAYLAND_DISPLAY:-}" ]] && [[ -e "${XDG_RUNTIME_DIR}/wayland-0" ]]; then
            export WAYLAND_DISPLAY="wayland-0"
        elif [[ -e "/home/$(id -u -n)/xdg/${WAYLAND_DISPLAY}" ]]; then
            export XDG_RUNTIME_DIR="/home/$(id -u -n)/xdg"
        fi
    fi
    if [[ ! -e "${PULSE_RUNTIME_PATH}" ]]; then
        if [[ -e "/run/user/$(id -u)/pulse" ]]; then
            export PULSE_RUNTIME_PATH="/run/user/$(id -u)/pulse"
        fi
    fi

    setup_podman_base
    setup_podman_mounts
    setup_podman_network
    setup_props
}

function start_container()
{
    local CONTEXT="${1:-${LEPTON_CONTEXT}}"
    println "Launching lepton-${CONTEXT}"

    ROOTFS="$(readlink -f "${LEPTON_DIR}"/../images/rootfs)"
    # --init=false is used to make sure our container init runs as PID=1,
    # and to avoid spawning multiple "init" processes.
    # --read-only and --rootfs with the :O option make sure that we don't
    # accidentally modify the rootfs storage itself.
    USERNS_ARGS=(--userns=keep-id:uid=0,gid=0 --user 0:0 --group-add keep-groups)
    LOG_LEVEL_ARGS=()
    if [[ "${LEPTON_DEBUG:-false}" != "false" ]]; then
        LOG_LEVEL_ARGS=(--log-level=debug)
    fi

    (
        uninherit_lepton_lock

        exec stdbuf -o0 podman events \
            --filter container="lepton-${CONTEXT}" \
            --filter event=create | head -n0 >/dev/null 2>/dev/null || true
    ) &
    WAIT_CONTAINER_CREATION_PID="$!"

    # We need to remove the container now, before starting the new one
    # otherwise our podman commands running simultaneously would get
    # the wrong state
    podman rm -fi "lepton-${CONTEXT}" 2>/dev/null || true

    (
        uninherit_lepton_lock

        podman run \
            "${LOG_LEVEL_ARGS[@]}" \
            --replace \
            --read-only \
            --env-host=false \
            --init=false \
            --name "lepton-${CONTEXT}" \
            "${USERNS_ARGS[@]}" \
            "${PODMAN_CMDLINE[@]}" \
            --label lepton=true \
            --label lepton_pid="$$" \
            --label gdb_port=$(gdb_port) \
            --label lldb_port=$(lldb_port) \
            --label adb_port=$(adb_port) \
            --label adb_tls_port=$(adb_tls_port) \
            --label adb_pairing_port=$(adb_pairing_port) \
            --label STEAM_COMPAT_DATA_PATH="${STEAM_COMPAT_DATA_PATH:-}" \
            --label PREFIX="${LEPTON_PREFIX:-}" \
            --label IP="$(podman_ip)" \
            --label IP6="$(podman_ipv6)" \
            --rootfs "${ROOTFS}":O \
                /init
    ) &

    # Fallback for when the above podman events was executed after podman run.
    (
        uninherit_lepton_lock

        while ! podman container exists "lepton-${CONTEXT}"; do
            sleep 0.1
        done

        kill "${WAIT_CONTAINER_CREATION_PID}" 2>/dev/null >/dev/null || true
    ) &

    wait "${WAIT_CONTAINER_CREATION_PID}" 2>/dev/null >/dev/null || true

    # When the container has been created, we can safely unlock, since the
    # labels will be inspectable.
    unlock_lepton

    if ! is_sysbake; then
        (
            uninherit_lepton_lock

            keep_container_ipv6 "${CONTEXT}"
        ) &

        if command -v pesto >/dev/null; then
            (
                uninherit_lepton_lock

                forward_ports "${CONTEXT}"
            ) &
        fi
    fi

    # This returns once Android has booted (exit status 0), or once the container
    # has stopped, if it was stopped before it finished booting (exit status 1).
    println "Waiting for boot..."
    (
        uninherit_lepton_lock

        LEPTON_CONTEXT="${CONTEXT}"
        wait_for_prop sys.boot_completed 1 >/dev/null 2>/dev/null
    ) &
    WAIT_BOOT_PID="$!"

    local BOOT_RET=0
    wait "${WAIT_BOOT_PID}" 2>/dev/null >/dev/null || BOOT_RET=$?

    # Above 128, `wait` was interrupted by a signal (e.g. CTRL+C) and the trap
    # handler already ran: stop here, like set -e would for a plain `wait`.
    if (( BOOT_RET > 128 )); then
        exit "${BOOT_RET}"
    fi

    # Otherwise keep going either way: callers notice a stopped container in
    # wait_for_container and tear down from there.
    if (( BOOT_RET == 0 )); then
        println "Boot complete!"
    else
        println "Container stopped before it finished booting!"
    fi

    (
        # Wait 10s for app to start up, so that we can filter to only our PID's messages, if possible.
        # The polling happens inside the container: one podman exec instead of up to
        # three per try, which used to be ~25 podman calls while the game was starting.
        guess_app_pid 10 >/dev/null
        logcat_container | tee -a "$(lepton_log_file)"
    ) &

    # Publish adb on the network only in devmode: adb over TLS and its pairing server, named
    # android-<machine id>-lepton-<context> without the host's name, which starts with the guid
    # adbd hands out on pairing (the host only auto-connects to instances whose name starts with
    # it). The avahi fallback names them the same.
    if ! is_sysbake && steamos_devmode_enabled; then
        local ADB_TLS_INSTANCE="$(adb_tls_instance_name "${CONTEXT}")"
        local SERVICE
        for SERVICE in "_adb-tls-connect._tcp $(adb_tls_port)" "_adb-tls-pairing._tcp $(adb_pairing_port)"; do
            local TYPE="${SERVICE% *}"
            local PORT="${SERVICE#* }"
            [[ -n "${PORT}" ]] || continue
            (
                uninherit_lepton_lock

                if ! "${MDNS_PUBLISH_PATH}" --no-host-prefix "${ADB_TLS_INSTANCE}" "${TYPE}" "${PORT}" >/dev/null 2>/dev/null; then
                    if command -v avahi-publish-service > /dev/null; then
                        exec "avahi-publish-service" "${ADB_TLS_INSTANCE}" "${TYPE}" "${PORT}" >/dev/null 2>/dev/null
                    fi
                fi
            ) &
        done

        # Unencrypted adb (`adb tcpip`), which is only forwarded from the USB network links (see
        # forward_ports), is only published there.
        (
            uninherit_lepton_lock

            exec "${MDNS_PUBLISH_PATH}" --interface "$(adb_usb_interfaces)" "lepton-${CONTEXT}" _adb._tcp "$(adb_port)" device=Lepton model=Valve version=\"$(android_sdk_version)\" >/dev/null 2>/dev/null
        ) &

        # adbd increments service.adb.tls.pairings whenever a host pairs. An adb server only
        # auto-connects to services it sees appear, and the newly paired one has seen
        # _adb-tls-connect._tcp before it was paired, so have lepton-mdns-publish announce it
        # again (SIGUSR1). Otherwise the host only connects once its adb server restarts.
        (
            uninherit_lepton_lock

            LEPTON_CONTEXT="${CONTEXT}"
            local PAIRINGS=1
            while wait_for_prop service.adb.tls.pairings "${PAIRINGS}" >/dev/null 2>/dev/null; do
                pkill -USR1 -f -- "--no-host-prefix ${ADB_TLS_INSTANCE} _adb-tls-connect._tcp" || true
                # Pick up pairings that happened in the meantime.
                local CURRENT="$(podman_attach_no_context_check --no-term getprop service.adb.tls.pairings </dev/null 2>/dev/null || true)"
                CURRENT="${CURRENT//[^0-9]/}"
                if [[ -n "${CURRENT}" ]] && (( CURRENT >= PAIRINGS )); then
                    PAIRINGS="$(( CURRENT + 1 ))"
                else
                    PAIRINGS="$(( PAIRINGS + 1 ))"
                fi
            done
        ) &
    fi
}

function wait_for_container()
{
    local CONTEXT="${1:-${LEPTON_CONTEXT}}"
    local IS_APP=false

    unlock_lepton

    if is_app; then
        IS_APP=true
        println "Waiting for app $(get_app_id) to exit..."
    else
        println "Waiting for ${CONTEXT} to exit..."
    fi

    # NOTE: We intentionally do this `background-then-wait` pattern to ensure that SIGINT still works.
    (
        uninherit_lepton_lock

        if [[ "${IS_APP}" == "true" ]]; then
            # Set by LeptonProcessObserver in system_server once the app exits
            # (or never started). This also returns if the container stops.
            LEPTON_CONTEXT="${CONTEXT}"
            wait_for_prop lepton.app_exited true >/dev/null 2>/dev/null || true
        else
            podman wait "lepton-${CONTEXT}" 2>/dev/null >/dev/null || true
        fi
    ) &
    WAIT_PID="$!"

    wait "${WAIT_PID}" 2>/dev/null >/dev/null

    # After the container has stopped, grab the lock
    lock_lepton

    println "Exited!"
}

function start_early_debug_container()
{
    local ROOTFS="$(readlink -f "${LEPTON_DIR}"/../images/rootfs)"
    # Manually symlink com.android.runtime so that `sh` can startup
    ln -vs "../system/apex/com.android.runtime" "${ROOTFS}/apex/com.android.runtime"
    trap "rm -f ${ROOTFS}/apex/com.android.runtime 2>/dev/null" INT TERM ERR EXIT

    unlock_lepton
    podman run \
        --replace \
        --env-host=false \
        --init=false \
        --name "lepton-${LEPTON_CONTEXT}" \
        --userns=keep-id:uid=0,gid=0 \
        --user 0:0 \
        --group-add keep-groups \
        --label lepton=true \
        --label lepton_pid="$$" \
        --label PREFIX="${LEPTON_PREFIX:-}" \
        "${PODMAN_CMDLINE[@]}" \
        -it \
        --rootfs "${ROOTFS}"\
            /system/bin/sh
}

function podman_attach_no_context_check()
{
    ANDROID_PATH=(
        /product/bin
        /apex/com.android.runtime/bin
        /apex/com.android.art/bin
        /system_ext/bin
        /system/bin
        /system/xbin
        /odm/bin
        /vendor/bin
        /vendor/xbin
    )

    # --no-term prevents extra \r to be appended to the output
    if [[ "$1" == "--no-term" ]]; then
        TERM_ARGS="-i"
        shift
    else
        TERM_ARGS="-it"
    fi

    function join_by { local IFS="$1"; shift; println "$*"; }
    env -i PATH="$(join_by ":" "${ANDROID_PATH[@]}")" $(which podman) exec "${TERM_ARGS}" "lepton-${LEPTON_CONTEXT}" "$@"
}

function podman_attach()
{
    if ! is_context_live "${LEPTON_CONTEXT}"; then
        println "ERROR: '${LEPTON_CONTEXT}' is not a running context, use 'lepton ps' to list them, like this:" >&2
        println >&2
        list_containers >&2
        exit 1
    fi
    podman_attach_no_context_check "$@"
}

# Runs /system/bin/waitforprop in the current container (LEPTON_CONTEXT):
#   wait_for_prop [-t SECONDS] KEY [VALUE]
# Returns waitforprop's answer (0 matched, 2 usage error, 3 timeout), or 1 if the
# container is not running (anymore). Any other exit status means waitforprop could
# not run yet, e.g. podman exec failed (125-127) or, early during boot, the dynamic
# linker failed (1) because /linkerconfig hasn't been generated yet: then retry.
function wait_for_prop()
{
    local RET
    while true; do
        RET=0
        podman_attach_no_context_check --no-term /system/bin/waitforprop "$@" </dev/null || RET=$?

        case "$(podman container inspect -f '{{ .State.Status }}' "lepton-${LEPTON_CONTEXT}" 2>/dev/null)" in
            created|configured|initialized)
                # podman exec can't run anything yet
                ;;
            running)
                if (( RET == 0 || RET == 2 || RET == 3 )); then
                    return "${RET}"
                fi
                ;;
            *)
                return 1
                ;;
        esac
        sleep 0.1
    done
}

# Prints the PID of the app (or nothing). With an argument, waits up to that
# many seconds for the app to start. Everything happens in one podman exec.
function guess_app_pid()
{
    local TRIES=$(( ${1:-0} * 10 ))
    podman_attach --no-term sh -c '
        tries=$1
        while :; do
            pid="$(getprop ro.lepton.application_pid)"
            if [ -z "${pid}" ]; then
                app_id="$(getprop lepton.active_app_id)"
                if [ -n "${app_id}" ]; then
                    pid="$(pgrep -f "${app_id}" | head -1)"
                fi
            fi
            if [ -n "${pid}" ] || [ "${tries}" -le 0 ]; then
                break
            fi
            tries=$((tries - 1))
            sleep 0.1
        done
        echo -n "${pid}"
    ' guess_app_pid "${TRIES}" 2>/dev/null | head -1 | awk '{ printf "%s", $1 }' || true
}

function attach_container()
{
    println "Attaching to lepton-${LEPTON_CONTEXT}"
    # During long running commands, we cannot hold the lock
    unlock_lepton
    podman_attach sh
}

function run_in_container()
{
    # Even if this is not a long running command, unlock, as the user might run
    # sh or logcat through the run/exec command.
    unlock_lepton
    podman_attach --no-term "$@"
}

function auto_install_apps()
{
    # Only auto-install apps if this is a dev context
    if is_app; then
        return;
    fi

    shopt -s globstar
    local APK_PATHS=( $(compgen -G "${APK_AUTO_INSTALL_DIR}/**/*.apk") )
    shopt -u globstar

    for APK_PATH in "${APK_PATHS[@]}"; do
        if ! test -r "${APK_PATH}"; then
            println "ERROR: ${APK_PATH} is not readable!  Skipping..." >&2
        else
            println "Installing $(lepton_basename "${APK_PATH}")"
            install_app "${APK_PATH}"
        fi
    done
}

function install_app()
{
    local APK_PATH="${1:-$(get_apk_path)}"
    APK_PATH="$(realpath "${APK_PATH}")"
    local APP_ID_FILE="$(dirname "${APK_PATH}")/steam_appid.txt"
    local UE_COMMANDLINE_FILE="$(dirname "${APK_PATH}")/UECommandLine.txt"
    local OBB_DIR="$(dirname "${APK_PATH}")/obb"
    local OBB_DIR_IS_APK_DIR=false

    if [[ ! -d "${OBB_DIR}" ]]; then
        OBB_DIR="$(dirname "${APK_PATH}")"
        OBB_DIR_IS_APK_DIR=true
    fi

    println "Installing ${APK_PATH}..."

    podman_attach sh -c "setprop lepton.active_app_id $(extract_app_id "${APK_PATH}")" 2>/dev/null

    (
        uninherit_lepton_lock

        ret=0

        # Installing copies the .apk several times and can take minutes on slow
        # storage. Give up if it takes far longer than that instead of hanging.
        local INSTALL_TIMEOUT="${LEPTON_APP_INSTALL_TIMEOUT:-600}"
        if ! is_steamlaunch; then
            if [[ -f "${APP_ID_FILE}" ]]; then
                podman cp "${APP_ID_FILE}" lepton-"${LEPTON_CONTEXT}:/data/steam_app"
            fi
            if [[ -f "${UE_COMMANDLINE_FILE}" ]]; then
                podman cp "${UE_COMMANDLINE_FILE}" lepton-"${LEPTON_CONTEXT}:/data/steam_app"
            fi
            if [[ -z "${LEPTON_MOUNT_OBB_DIR:-}" ]]; then
                local OBB_DEST="/data/steam_app"
                if [[ "${OBB_DIR_IS_APK_DIR}" != "true" ]]; then
                    OBB_DEST="/data/steam_app/obb"
                    podman_attach --no-term mkdir -p "${OBB_DEST}" || true
                fi
                # podman cp only takes a single source, and having no obbs is
                # not an error, so copy them one at a time.
                local OBB
                for OBB in "${OBB_DIR}/"*.obb; do
                    if [[ -e "${OBB}" ]]; then
                        podman cp "${OBB}" "lepton-${LEPTON_CONTEXT}:${OBB_DEST}" || true
                    fi
                done
            fi
        fi
        local INSTALL_RET=0
        # Only the .apk of the container's own app is mounted at
        # /data/steam_app/base.apk (see setup_mounts), not the ones installed into
        # a development container (`lepton install_app`, auto_install_apps). So
        # check that this container has an app, and that this is its .apk (APK_PATH
        # was resolved with realpath above, so compare it to the resolved path).
        if is_app && [[ "${APK_PATH}" == "$(realpath "$(get_apk_path)")" ]]; then
            # Installed from there, the package manager links the .apk instead of
            # copying it (lepton patch "Link the app's .apk into the install session
            # instead of copying it" in frameworks/base).
            podman_attach --no-term timeout "${INSTALL_TIMEOUT}" pm install -g /data/steam_app/base.apk || INSTALL_RET=$?
        elif is_steamlaunch; then
            # If it's a steamlaunch we can use a shortcut:
            # Since we mount the apk folder into the container,
            # there is no streaming needed.
            podman_attach --no-term timeout "${INSTALL_TIMEOUT}" pm install -g "${APK_PATH}" || INSTALL_RET=$?
        else
            # Stream the apk via stdin. pm needs the size up front for that, and
            # no tty must be allocated, as it would mangle the binary data.
            local APK_SIZE="$(stat -c %s "${APK_PATH}")"
            podman_attach --no-term timeout "${INSTALL_TIMEOUT}" pm install -g -S "${APK_SIZE}" <"${APK_PATH}" || INSTALL_RET=$?
        fi
        if [[ "${INSTALL_RET}" != "0" ]]; then
            if [[ "${INSTALL_RET}" == "124" ]]; then
                println "App installation timed out after ${INSTALL_TIMEOUT} seconds!"
            fi
            println "App installation failed!"
            # We dump logcat if the container exits in less than <30s but just to
            # be safe (in case the startup took longer for some reason), we set
            # LEPTON_DUMP_LOGCAT here, to make sure the logcat is dumped in this
            # error situation.
            export LEPTON_DUMP_LOGCAT=1
            kill_container "${LEPTON_CONTEXT}"

            # Also clear the baked app data, since we need to appbake
            # again if we want to try again.
            clear_baked_app_data "app installation failure"
            ret=1
        fi

        return $ret
    )

    return $?
}

function logcat_container()
{
    local filtered=()

    FULL_LOGCAT=false
    for arg in "$@"; do
        if [[ "$arg" != "--full" ]]; then
            filtered+=("$arg")
        else
            FULL_LOGCAT=true
        fi
    done

    APP_PID="$(guess_app_pid)"

    unlock_lepton
    if [[ "${FULL_LOGCAT}" == "true" ]] || [[ -z "${APP_PID}" ]]; then
        podman_attach logcat -v threadtime,color "${filtered[@]}"
    else
        podman_attach logcat -v threadtime,color --pid="${APP_PID}" "${filtered[@]}"
    fi
}


function parent_pid()
{
    awk '/PPid:/ {print $2}' "/proc/${1}/status" 2>/dev/null
}

function is_ancestor_of()
{
    local PARENT="$1"
    local CHILD="$2"

    if [[ -z "${PARENT}" ]] || [[ ! -d "/proc/${PARENT}" ]] || [[ -z "${CHILD}" ]] || [[ ! -d "/proc/${CHILD}" ]]; then
        return 1
    fi

    while [[ -n "${CHILD}" ]] && [[ "${CHILD}" -gt 1 ]]; do
        if [[ "${CHILD}" == "${PARENT}" ]]; then
            return 0
        fi
        CHILD="$(parent_pid "${CHILD}" || true)"
    done
    return 1
}


function kill_container()
{
    local CONTEXT="${1:-${LEPTON_CONTEXT}}"

    local LEPTON_PID=$(podman inspect -f '{{ index .Config.Labels "lepton_pid" }}' "lepton-${CONTEXT}" 2>/dev/null || true)
    local STATE PREFIX_DIR
    STATE="$(podman inspect -f '{{ .State.Status }}|{{ index .Config.Labels "PREFIX" }}' "lepton-${CONTEXT}" 2>/dev/null || true)"
    PREFIX_DIR="${STATE#*|}"
    STATE="${STATE%%|*}"

    # Tell the `lepton start` of this container that the stop was requested, so
    # that a stop while it is still starting up is a clean shutdown, not a failure.
    # Only while the container is still alive: stopping one that already died
    # (e.g. cleaning up after it crashed during startup) must not turn that crash
    # into a requested stop.
    case "${STATE}" in
        running|created|configured|initialized|paused)
            if [[ -n "${PREFIX_DIR}" && -d "${PREFIX_DIR}" ]]; then
                touch "${PREFIX_DIR}/stop_requested" 2>/dev/null || true
            fi
            ;;
    esac

    # Nothing to stop if the container is gone or has already exited (e.g. the
    # one left over from the last launch): that would just be two failing
    # podman calls on every start.
    case "${STATE}" in
        ""|exited|stopped|removing)
            STOP_OUTPUT=""
            ;;
        *)
            STOP_OUTPUT="$(podman exec -i "lepton-${CONTEXT}" /system/bin/reboot -p 2>&1 || true)"
            STOP_OUTPUT+="$(podman stop -t 0 "lepton-${CONTEXT}" 2>&1 || true)"
            ;;
    esac

    # Can't wait for ourselves:
    if ! is_ancestor_of "${LEPTON_PID}" "$$"; then
        unlock_lepton

        end=$((SECONDS + 15))
        while [[ $SECONDS -lt $end ]] && kill -0 "${LEPTON_PID}" 2>/dev/null; do
            println "Waiting for ""${CONTEXT}"" (PID '${LEPTON_PID}') to exit..."
            sleep 1
        done

        lock_lepton
    fi

    systemctl --user stop "lepton-${CONTEXT}.slice" 2>/dev/null || true
}

function kill_all()
{
    for CONTEXT in $(list_live_contexts); do
        kill_container "${CONTEXT}"
    done
}

function dump_logcat()
{
    # If the context isn't live, we can't dump logcat.
    if is_context_live; then
        local OUTPUT_DIR="${1}"
        mkdir -p "${OUTPUT_DIR}"

        # Dump logcat buffers in parallel
        LOGCAT_PIDS=()
        for BUFFER_NAME in main system kernel crash radio; do
            (podman_attach /bin/logcat -b ${BUFFER_NAME} -d | tee "${OUTPUT_DIR}/logcat-${BUFFER_NAME}.log" >/dev/null) &
            LOGCAT_PIDS+=( $! )
        done
        for PID in "${LOGCAT_PIDS[@]}"; do
            wait "${PID}" 2>/dev/null >/dev/null
        done
    fi
}

# Print the steamapps directory of every mounted Steam library (internal
# storage, SD cards, other drives), once each, in Steam's order.
function list_steamapps_dirs()
{
    local VDF LINE LIBRARY REAL
    local -A SEEN=()
    local LIBRARIES=("${STEAM_PATH}")

    for VDF in "${STEAMAPPS_PATH}/libraryfolders.vdf" "${STEAM_PATH}/config/libraryfolders.vdf"; do
        [[ -r "${VDF}" ]] || continue
        while IFS= read -r LINE; do
            if [[ "${LINE}" =~ ^[[:space:]]*\"path\"[[:space:]]+\"(.*)\"[[:space:]]*$ ]]; then
                # Undo VDF escaping of \ and "
                LIBRARY="${BASH_REMATCH[1]//\\\"/\"}"
                LIBRARIES+=("${LIBRARY//\\\\/\\}")
            fi
        done <"${VDF}"
    done

    for LIBRARY in "${LIBRARIES[@]}"; do
        REAL="$(realpath -e -- "${LIBRARY}/steamapps" 2>/dev/null)" || continue
        [[ -z "${SEEN[${REAL}]:-}" ]] || continue
        SEEN["${REAL}"]=1
        println "${REAL}"
    done
}

# Print the appmanifest of every installed Steam app, across all libraries
function list_appmanifests()
{
    local DIR
    while IFS= read -r DIR; do
        compgen -G "${DIR}/appmanifest_*.acf" || true
    done < <(list_steamapps_dirs)
}

# Print the install directory of the Steam app whose name or install dir is $1
function find_steam_app_dir()
{
    local GAME INSTALLDIR
    while IFS= read -r GAME; do
        INSTALLDIR="$(grep "\"installdir\"" "${GAME}" | cut -d'"' -f4)"
        if [[ "${INSTALLDIR}" == "${1}" ]] || [[ "$(grep "\"name\"" "${GAME}" | cut -d'"' -f4)" == "${1}" ]]; then
            println "$(dirname "${GAME}")/common/${INSTALLDIR}"
            return 0
        fi
    done < <(list_appmanifests)
    return 1
}

function list_android_games()
{
    local GAME INSTALLDIR
    while IFS= read -r GAME; do
        INSTALLDIR="$(grep "\"installdir\"" "${GAME}" | cut -d'"' -f4)"
        if compgen -G "$(dirname "${GAME}")/common/${INSTALLDIR}/*.apk" >/dev/null; then
            println "\"$(grep "\"name\"" "${GAME}" | cut -d'"' -f4)\""
        fi
    done < <(list_appmanifests)
}

function list_live_android_games()
{
    local GAME GAMENAME INSTALLDIR APPID
    while IFS= read -r GAME; do
        GAMENAME="$(grep "\"name\"" "${GAME}" | cut -d'"' -f4)"
        if [[ "${GAMENAME}" == "${1:-}"* ]]; then
            INSTALLDIR="$(grep "\"installdir\"" "${GAME}" | cut -d'"' -f4)"
            APPID="$(grep "\"appid\"" "${GAME}" | cut -d'"' -f4)"
            if is_context_live steamlaunch-"${APPID}" && compgen -G "$(dirname "${GAME}")/common/${INSTALLDIR}/*.apk" >/dev/null; then
                println "\"${GAMENAME}\""
            fi
        fi
    done < <(list_appmanifests)
}

function list_contexts()
{
    podman ps -a \
        --filter label=lepton=true \
        --format "{{.Names}}" | sed "s/lepton-//g"
}

function list_live_contexts()
{
    podman ps -a \
      --filter label=lepton=true \
      --format "{{.Names}} {{.Status}}" | grep "Up" | awk '{print $1}' | sed "s/lepton-//g" || true
}

function is_context_live()
{
    local CONTEXT="${1:-${LEPTON_CONTEXT}}"

    list_live_contexts | grep -Fxq "${CONTEXT}" && return 0

    if ! is_steamlaunch "${CONTEXT}"; then
        local GAME
        while IFS= read -r GAME; do
            if [[ "$(grep "\"name\"" "${GAME}" | cut -d'"' -f4)" == "${CONTEXT}" ]]; then
                local STEAMLAUNCH_CONTEXT="steamlaunch-$(grep "\"appid\"" "${GAME}" | cut -d'"' -f4)"
                list_live_contexts | grep -Fxq "${STEAMLAUNCH_CONTEXT}"
                return $?
            fi
        done < <(list_appmanifests)
    fi

    return 1
}

function list_containers()
{
    local NAME STATUS LEPTON_PID
    # '|' instead of tab: tabs count as whitespace for `read`, so empty fields would collapse and shift the columns
    local FMT='{{.Names}}|{{.Status}}|{{.Label "IP"}}|{{.Label "IP6"}}|{{.Label "adb_port"}}|{{.Label "gdb_port"}}|{{.Label "lldb_port"}}|{{.Label "lepton_pid"}}'

    # Read the list on fd 3 so commands inside the loop (podman exec -i) can't consume it from stdin
    while IFS='|' read -r -u 3 NAME STATUS IP IP6 ADB_PORT GDB_PORT LLDB_PORT LEPTON_PID; do
        CONTEXT="${NAME//lepton-/}"

        # A container stuck in Created whose lepton process is gone will never start
        if [[ "${STATUS}" == Created* && ! ( -n "${LEPTON_PID}" && -d "/proc/${LEPTON_PID}" ) ]]; then
            STATUS="Dead"
        fi

        if [[ "${STATUS}" != Up* && "${STATUS}" != Created* ]]; then
            println "${_RED}${CONTEXT}${_PLAIN}"
            continue
        fi

        [[ -n "${IP}" ]] || IP="<?>"

        APP_STR=""
        # Only query packages once the container is actually running (exec fails on Created)
        if [[ "${LEPTON_PS_PACKAGES:-true}" == true && "${STATUS}" == Up* ]]; then
            PACKAGES="$(LEPTON_CONTEXT="${CONTEXT}" podman_attach_no_context_check pm list packages -3 </dev/null 2>/dev/null |grep -o "package:.*" || true)"
            if [[ -n "${PACKAGES}" ]]; then
                APP_STR="packages: $(println "${PACKAGES}" | sed "s/package://g" | sed -z 's/\r/,/g' | sed "s/,$//g")"
            fi
        fi

        IP_STR="(${IP}, "
        if [[ -n "${IP6}" && "${IP6}" != "<no value>" ]]; then
            IP_STR+="${IP6}, "
        fi
        if [[ -n "${ADB_PORT}" ]]; then
            IP_STR+="adb on ${ADB_PORT}, "
        fi
        if [[ -n "${GDB_PORT}" ]]; then
            IP_STR+="gdb on ${GDB_PORT}, "
        fi
        if [[ -n "${LLDB_PORT}" ]]; then
            IP_STR+="lldb on ${LLDB_PORT}, "
        fi
        IP_STR+="${APP_STR})"
        println "${_GREEN}${CONTEXT} ${IP_STR}${_PLAIN}"
    done 3< <(podman ps -a --filter label=lepton=true --format "${FMT}")
}

function cleanup_container()
{
    local CONTEXT="${1:-${LEPTON_CONTEXT}}"

    # Need to do this before cleaning the container, otherwise the variable
    # won't be available anymore.
    OTHER_STEAM_COMPAT_DATA_PATH="$(podman inspect -f '{{ index .Config.Labels "STEAM_COMPAT_DATA_PATH" }}' "lepton-${CONTEXT}" 2>/dev/null || true)"

    # Kill the container
    kill_container "${CONTEXT}"

    if [[ -n "${OTHER_STEAM_COMPAT_DATA_PATH}" ]]; then
        rm -f "${OTHER_STEAM_COMPAT_DATA_PATH}"/baked/data_overlay/system/users/0/settings_global.xml || true
        rm -f "${OTHER_STEAM_COMPAT_DATA_PATH}"/baked/data_overlay/system/users/0/settings_system.xml || true
        rm -f "${OTHER_STEAM_COMPAT_DATA_PATH}"/baked/data_overlay/system/users/0/settings_secure.xml || true
    fi
}

function cleanup_all()
{
    echo "Cleaning up all contexts and stored state..."

    # In case there are legacy workdirs, we need to also chmod them.
    chmod -R 700 "${LEPTON_DATA_DIR}" || true

    # Stop/cleanup all contexts
    for CONTEXT in $(list_contexts); do
        cleanup_container "${CONTEXT}"

        STEAM_COMPAT_DATA_PATH="$(podman inspect -f '{{ index .Config.Labels "STEAM_COMPAT_DATA_PATH" }}' "lepton-${CONTEXT}" 2>/dev/null || true)"
        if [[ -n "${STEAM_COMPAT_DATA_PATH}" ]] && [[ -d "${STEAM_COMPAT_DATA_PATH}" ]]; then
            clear_baked_app_data "cleanup all" "${CONTEXT}" "${STEAM_COMPAT_DATA_PATH}"
        fi

        podman rm -fi "lepton-${CONTEXT}" || true
    done

    for CONTEXT in "${LEPTON_DATA_DIR}"/*; do
        [[ -e "$CONTEXT" ]] || break

        CONTEXT="$(lepton_basename "${CONTEXT}")"
        cleanup_container "${CONTEXT}"

        STEAM_COMPAT_DATA_PATH="${LEPTON_DATA_DIR}/${CONTEXT}"
        if [[ -n "${STEAM_COMPAT_DATA_PATH}" ]] && [[ -d "${STEAM_COMPAT_DATA_PATH}" ]]; then
            clear_baked_app_data "cleanup all for non steamlaunch container" "${CONTEXT}" "${STEAM_COMPAT_DATA_PATH}"
        fi

        # This may already have been removed
        podman rm -fi "lepton-${CONTEXT}" 2>/dev/null >/dev/null || true
    done

    # Now that the contexts dir does not contain any contexts anymore
    # and thus no files that can't be rm'd due to chmod 0000, we can finally
    # remove all temporary contexts.
    rm -rf "${LEPTON_DATA_DIR}"/*

    if [[ " $@ " != " --keep-logcats " ]]; then
        logcat_debug_clear_all
    fi
}

function extract_file()
{
    local CONTEXT="${1}"
    local FILE_PATH="${2}"
    local DEST_DIR="${3}"

    local DATA_DIR="$(data_mount_path "${CONTEXT}")"

    if [[ "${FILE_PATH}" == "/data/"* ]] && [[ -e "${DATA_DIR}/${FILE_PATH#/data/}" ]]; then
        # File already in `/data`? Copy it out now
        cp -r "${DATA_DIR}/${FILE_PATH#/data/}" "${DEST_DIR}/"
    else
        # Otherwise, get it into `/data`, then copy it out
        podman_attach sh -c "mkdir -p /data/extracted; cp -r '${FILE_PATH}' /data/extracted/"
        cp -r "${DATA_DIR}/extracted/$(lepton_basename "${FILE_PATH}")" "${DEST_DIR}/"
    fi
}

function determine_app()
{
    IS_START=false
    if [[ "$1" == "--start" ]]; then
        IS_START=true
        shift
    fi

    local APP="${1}"

    # If STEAM_COMPAT_CLIENT_INSTALL_PATH is still unset, "guess" it now, to
    # make sure we mount libsteamclient.so if the guessed path is right.
    if [[ -z "${STEAM_COMPAT_CLIENT_INSTALL_PATH:-}" ]]; then
        export STEAM_COMPAT_CLIENT_INSTALL_PATH="${STEAM_PATH}"
    fi

    if ! is_sysbake && [[ "${LEPTON_CONTEXT}" != "dev" ]] && ! is_steamlaunch "${LEPTON_CONTEXT}" && [[ "${LEPTON_CONTEXT}" != *".apk" ]]; then
        # Might be the name of a game, let's see.
        # This might be slow when there's a ton of games, but it's kind of a debug option anyways.
        local GAME GAME_STEAMAPPS
        while IFS= read -r GAME; do
            if [[ "$(grep "\"name\"" "${GAME}" | cut -d'"' -f4)" == "${LEPTON_CONTEXT}" ]]; then
                # The game may live in any Steam library, e.g. on an SD card
                GAME_STEAMAPPS="$(dirname "${GAME}")"
                export SteamAppId="$(grep "\"appid\"" "${GAME}" | cut -d'"' -f4)"
                export STEAM_COMPAT_INSTALL_PATH="${GAME_STEAMAPPS}/common/$(grep "\"installdir\"" "${GAME}" | cut -d'"' -f4)"
                export STEAM_COMPAT_DATA_PATH="${GAME_STEAMAPPS}/compatdata/${SteamAppId}"
                # We don't know what the library paths would be, so just make sure we mount everything
                export STEAM_COMPAT_LIBRARY_PATHS="${GAME_STEAMAPPS}"
                export STEAM_COMPAT_SHADER_PATH="${GAME_STEAMAPPS}/shadercache/${SteamAppId}"
                export STEAM_FOSSILIZE_DUMP_PATH="${GAME_STEAMAPPS}/shadercache/${SteamAppId}/fozpipelinesv6/steamapp_pipeline_cache"
                if [[ -n "${APP}" ]]; then
                    export APP_PATH="${STEAM_COMPAT_INSTALL_PATH}/${APP}"
                else
                    APK_FILES=("${STEAM_COMPAT_INSTALL_PATH}"/*.apk)
                    export APP_PATH="$(println "${APK_FILES[0]}")"
                fi
                LEPTON_CONTEXT="steamlaunch-${SteamAppId}"
                break
            fi
        done < <(list_appmanifests)
    elif [[ "${LEPTON_CONTEXT}" == *".apk" ]]; then
        local APK_FULL_PATH="${LEPTON_CONTEXT}"
        export LEPTON_CONTEXT="$(basename "${APK_FULL_PATH}" | sed 's/[^a-zA-Z0-9_.-]/_/g')"

        if [[ "${IS_START}" == "true" ]]; then
            create_prefix
            local LEPTON_APK_TMPDIR="${LEPTON_PREFIX}/tmp"
            mkdir -p "${LEPTON_APK_TMPDIR}"
            cp "${APK_FULL_PATH}" "${LEPTON_APK_TMPDIR}/"
            cp "$(dirname "${APK_FULL_PATH}")"/steam_appid.txt "${LEPTON_APK_TMPDIR}/" 2>/dev/null || true
            cp "$(dirname "${APK_FULL_PATH}")"/UECommandLine.txt "${LEPTON_APK_TMPDIR}/" 2>/dev/null || true

            if [[ ! -d "$(dirname "${APK_FULL_PATH}")/obb" ]]; then
                echo "WARNING: lepton start foo.apk cannot mount obbs from the same directory as the apk due to overlayfs limitations."
                echo "If you need any obb files, put them into "$(dirname "${APK_FULL_PATH}")/obb", otherwise ignore this message."
            else
                export LEPTON_MOUNT_OBB_DIR="$(cd "$(dirname "${APK_FULL_PATH}")/obb" && pwd)"
            fi

            export APP_PATH="${LEPTON_APK_TMPDIR}/$(basename "${APK_FULL_PATH}")"
            export STEAM_COMPAT_DATA_PATH="${LEPTON_DATA_DIR}/${1:-${LEPTON_CONTEXT}}/compatdata/${LEPTON_CONTEXT}"
            export STEAM_COMPAT_LIBRARY_PATHS="${LEPTON_DATA_DIR}/${1:-${LEPTON_CONTEXT}}/compatdata/${LEPTON_CONTEXT}"
            export STEAM_COMPAT_SHADER_PATH="${LEPTON_DATA_DIR}/${1:-${LEPTON_CONTEXT}}/shadercache/${LEPTON_CONTEXT}"
            export STEAM_FOSSILIZE_DUMP_PATH="${LEPTON_DATA_DIR}/${1:-${LEPTON_CONTEXT}}/shadercache/${LEPTON_CONTEXT}/fozpipelinesv6/steamapp_pipeline_cache"
            mkdir -p "${STEAM_COMPAT_DATA_PATH}"
            mkdir -p "${STEAM_COMPAT_SHADER_PATH}"
        elif is_context_live; then
            export STEAM_COMPAT_DATA_PATH="$(podman inspect -f '{{ index .Config.Labels "STEAM_COMPAT_DATA_PATH" }}' "lepton-${LEPTON_CONTEXT}" 2>/dev/null || true)"
            export STEAM_COMPAT_SHADER_PATH="$(readlink -f "${STEAM_COMPAT_DATA_PATH:-}/../shadercache/${LEPTON_CONTEXT}")"
        fi
    fi

    if is_context_live; then
        export LEPTON_PREFIX="$(podman inspect -f '{{ index .Config.Labels "PREFIX" }}' "lepton-${LEPTON_CONTEXT}" 2>/dev/null || true)"
    elif [[ "${IS_START}" == "true" ]]; then
        create_prefix
    fi
}

function remove_context()
{
    local CONTEXT="${1:-${LEPTON_CONTEXT}}"
    podman rm -fi "lepton-${CONTEXT}" || true
}

function print_apk_info()
{
    local INFO=()
    if [[ "$1" == "${APK_INFO_PATH:-}" ]]; then
        INFO=("${APP_PACKAGE_ID}" "${EXTRACTED_APP_HASH}" "${APP_VERSION}" "${APP_MIN_SDK_VERSION}" "${APP_ACTIVITY}")
    else
        mapfile -t INFO < <(extract_apk_info "$1" || true)
    fi
    echo "APP ID: ${INFO[0]:-}"
    echo "ACTIVITY NAME: ${INFO[4]:-}"
    echo "APP VERSION: ${INFO[2]:-}"
    echo "MIN SDK VERSION: ${INFO[3]:-}"
}
