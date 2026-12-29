#!/bin/bash

LEPTON_IMAGE_DIR=$(realpath "${LEPTON_DIR}/../images")

PODMAN_CMDLINE=()
function podman_cmdline()
{
    PODMAN_CMDLINE+=("$@")
}
function podman_mount_entry_optional()
{
    local SRC="${1}"
    local DST="${2}"
    local OPT="${3}"
    if [[ -e "${SRC}" ]]; then
        podman_cmdline --mount "type=bind,source=${SRC},destination=${DST},${OPT}"
    fi
}
function podman_mount_entry()
{
    local SRC="${1}"
    local DST="${2}"
    local OPT="${3}"
    podman_cmdline --mount "type=bind,source=${SRC},destination=${DST},${OPT}"
}
function podman_mount_entry_type()
{
    local TYPE="${1}"
    local DST="${2}"
    local OPT="${3}"
    podman_cmdline --mount "type=${TYPE},destination=${DST},${OPT}"
}

BASE_APK=base.apk

function android_sdk_version()
{
    cat "${LEPTON_DIR}"/../images/rootfs/system/build.prop | grep ro.build.version.sdk= | sed "s/.*=//g"
}

function setup_mounts()
{
    mkdir -p "$(data_mount_path)"
    mkdir -p "$(data_mount_path)/steam_app"

    local APP_ID="$(get_app_id)"

    if is_app; then
        BASE_APK=base.apk
        APP_APK_DIR="$(dirname "$(get_apk_path)")"
        if [[ -n "${APP_APK_DIR}" ]]; then
            # Annoyingly, our `.apk` needs to be called `base.apk`, since Appdome expects that.
            # Android always does this, but Android is also totally okay with loading a random
            # `.apk` name.
            mapfile -t APKS < <(compgen -G "${APP_APK_DIR}/*.apk" || true)
            if (( ${#APKS[@]} == 1 )); then
                # APP_APK_DIR is the directory of the app's .apk, so if it's the
                # only one there, no need to run apk_extractor on it again.
                BASE_APK="$(lepton_basename "${APKS[0]}")"
            else
                for APK in "${APKS[@]}"; do
                    if [[ "$(extract_app_id "${APK}")" == "${APP_ID}" ]]; then
                        BASE_APK="$(lepton_basename "${APK}")"
                    fi
                done
            fi
        fi
    else
        APP_APK_DIR="$(get_baked_app_data_dir)/app_lowerdir"
        mkdir -p "${APP_APK_DIR}"
    fi

    if steamos_devmode_enabled; then
        mkdir -p "${HOME}/.cache/debuginfod_client"
        podman_mount_entry "${HOME}/.cache/debuginfod_client" "/debuginfo.cache" rw

        # Lepton's configuration on the host, e.g. the keys of the hosts paired for adb
        # (ro.lepton.adb_keys_dir), which outlive the baked data.
        mkdir -p "${HOME}/.config/lepton/keys"
        podman_mount_entry "${HOME}/.config/lepton" "/lepton/config" rw
    fi

    println "Setting up overlays"

    LEPTON_ROOTFS="${LEPTON_DIR}"/../images/rootfs
    LEPTON_OVERLAY="${LEPTON_DIR}"/../images/rootfs_overlay

    # Mount some directories that are overlays over our rootfs
    # However do this using bind mounts because we cannot use multiple
    # lowerdirs with the rootfs
    GUESTOS_OVERLAY="/usr/share/guestos/android"

    for OVERLAY in "${LEPTON_OVERLAY}" "${GUESTOS_OVERLAY}"; do
        pushd "${OVERLAY}" >/dev/null || exit
        while IFS= read -r -d '' file; do
            DST="${file#./}"

            # Don't mount in `XrApiLayer_VALVE_fdm_injection.json` unless the FDM layer is enabled
            if [[ "$(lepton_basename "${DST}")" == "XrApiLayer_VALVE_fdm_injection.json" ]] && ! vulkan_layer_enabled "${FDM_INJECTION_LAYER_NAME}" ; then
                continue
            fi

            podman_mount_entry "${OVERLAY}/${DST}" "/${DST}" ro
        done < <(find . -type f -print0)
        popd > /dev/null || exit
    done

    # If we're baked, put our app in the correct location, otherwise just plop it into `/data/steam_app`
    # for future installation.  NOTE: Do not call this `APP_MOUNT_DIR` as then the `local` takes no effect
    # as there's already a global `APP_MOUNT_DIR` and we end up confusing `get_app_mount_dir`.  Sigh.
    local APP_MOUNT_TARGET="data/steam_app"
    if is_app_baked; then
        APP_MOUNT_TARGET="$(get_app_mount_dir)"
    fi

    if is_sysbake; then
        podman_cmdline --mount "type=bind,source="$(data_mount_path)",target=/data"
    else
        local DATA_OVERLAY_UPPERDIR="$(data_mount_path)"
        local DATA_WORKDIR="$(data_workdir)"
        mkdir -p "${DATA_OVERLAY_UPPERDIR}"
        mkdir -p "${DATA_WORKDIR}"
        podman_cmdline -v "${BAKED_SYSTEM_DATA_DIR}:/data:O,upperdir=${DATA_OVERLAY_UPPERDIR},workdir=${DATA_WORKDIR}"

        # We need to mount this dir for dev contexts/*.apk contexts
        mkdir -p "${LEPTON_DATA_DIR}"
        podman_mount_entry "${LEPTON_DATA_DIR}" "${LEPTON_DATA_DIR}" rw

        # Also mount the whole STEAM_COMPAT_CLIENT_INSTALL_PATH into the container to avoid having to do path translations
        if [[ -n "${STEAM_COMPAT_CLIENT_INSTALL_PATH:-}" ]]; then
            podman_mount_entry "${STEAM_COMPAT_CLIENT_INSTALL_PATH}" "${STEAM_COMPAT_CLIENT_INSTALL_PATH}" rw
        fi

        # Now mount the apps library paths
        IFS=: read -ra library_paths <<< "${STEAM_COMPAT_LIBRARY_PATHS:-}"
        for library_path in "${library_paths[@]}"; do
            podman_mount_entry "${library_path}" "${library_path}" rw
        done

        # Symlink the /data/media/0 external storage location and mount relevant xdg dirs
        if [[ -d "${STEAM_COMPAT_DATA_PATH:-}" ]]; then
            if [[ -d "${STEAM_COMPAT_DATA_PATH}/media0" ]]; then
                if [[ ! -d "${STEAM_COMPAT_DATA_PATH}/external" ]]; then
                    mv "${STEAM_COMPAT_DATA_PATH}/media0" "${STEAM_COMPAT_DATA_PATH}/external"
                fi
            fi
            mkdir -p "${STEAM_COMPAT_DATA_PATH}/external"
        fi
        rm -rf "$(data_mount_path)/media/0"
        mkdir -p "$(data_mount_path)/media"
        local TARGET_PATH="$(data_mount_path)/media/0"
        if [[ -d "${STEAM_COMPAT_DATA_PATH:-}" ]]; then
            TARGET_PATH="${STEAM_COMPAT_DATA_PATH}/external"
        else
            mkdir -p "${TARGET_PATH}"
        fi
        if [[ -d "${HOME}/Documents" ]]; then
            rm -rf "${TARGET_PATH}/Documents"
            ln -s "${HOME}/Documents" "${TARGET_PATH}/Documents"
        fi
        if [[ -d "${HOME}/Downloads" ]]; then
            rm -rf "${TARGET_PATH}/Download"
            ln -s "${HOME}/Downloads" "${TARGET_PATH}/Download"
        fi
        if [[ -d "${HOME}/Videos" ]]; then
            rm -rf "${TARGET_PATH}/Movies"
            ln -s "${HOME}/Videos" "${TARGET_PATH}/Movies"
        fi
        if [[ -d "${STEAM_COMPAT_DATA_PATH:-}" ]]; then
            ln -s "${STEAM_COMPAT_DATA_PATH}/external" "$(data_mount_path)/media/0"
        fi
        podman_mount_entry_optional "${HOME}/Documents" "${HOME}/Documents" rw
        podman_mount_entry_optional "${HOME}/Videos" "${HOME}/Videos" rw
        podman_mount_entry_optional "${HOME}/Downloads" "${HOME}/Downloads" rw
    fi

    if steamos_devmode_enabled; then
        if perfetto_installed; then
            podman_mount_entry_optional /tmp/perfetto-producer /dev/socket/traced_producer rw
        else
            echo "Skipping perfetto setup due to missing tracebox binary ('sudo pacman -S perfetto perfetto-android' if you need it)"
        fi
    fi

    if ! is_sysbake; then
        local APP_WORKDIR="$(app_workdir)"
        local APP_OVERLAY_UPPERDIR="$(app_datadir)"
        mkdir -p "${APP_WORKDIR}"
        mkdir -p "${APP_OVERLAY_UPPERDIR}"
        podman_cmdline -v "${APP_APK_DIR}:/${APP_MOUNT_TARGET#/}:O,upperdir=${APP_OVERLAY_UPPERDIR},workdir=${APP_WORKDIR}"

        # Mount our `.apk` as `base.apk` (see above). Renaming it in the overlay
        # would copy the whole file into the upper dir.
        if is_app && [[ "${BASE_APK}" != "base.apk" ]]; then
            podman_mount_entry "${APP_APK_DIR}/${BASE_APK}" "/${APP_MOUNT_TARGET#/}/base.apk" ro
        fi

        # The install dir of a baked app is known up front, so mount the enabled vulkan
        # layers into its libdir right away. (Unbaked apps get them mounted by the
        # post-install steps of `cmd package install`.) Mounted from the launch script
        # instead, the app only saw the empty files underneath on Android 14.
        if is_app_baked; then
            local LAYER_PATH
            for LAYER_PATH in "${ENABLED_VULKAN_LAYER_PATHS[@]}"; do
                podman_mount_entry "${LAYER_PATH}" "/${APP_MOUNT_TARGET#/}/lib/arm64/$(lepton_basename "${LAYER_PATH}")" ro
            done
        fi
    fi

    if [[ -n "${LEPTON_MOUNT_OBB_DIR:-}" ]]; then
        podman_mount_entry "${LEPTON_MOUNT_OBB_DIR}" "/${APP_MOUNT_TARGET}/obb" ro
    fi

    podman_mount_entry "${HOME}/.steam/steam.pipe" "/lepton/steam.pipe" rw
}

# Give podman some of its boilerplate information
function setup_podman_base()
{
    # namespaces
    podman_cmdline --pid=private --ipc=private --uts=private

    if [[ "$(android_sdk_version)" != "30" ]]; then
        if [[ -d "/sys/fs/cgroup/lepton-${LEPTON_CONTEXT}" ]]; then
            # On gitlab CI
            podman_cmdline --cgroupns=host
            podman_cmdline --cgroup-parent="/lepton-${LEPTON_CONTEXT}"
            podman_mount_entry "/sys/fs/cgroup/lepton-${LEPTON_CONTEXT}" "/sys/fs/cgroup" rw
        else
            systemctl --user start "lepton-${LEPTON_CONTEXT}.slice"

            podman_cmdline --cgroupns=host
            podman_cmdline --cgroup-parent="lepton-${LEPTON_CONTEXT}".slice
            podman_mount_entry "/sys/fs/cgroup/$(systemctl --user show -P ControlGroup "lepton-${LEPTON_CONTEXT}.slice")" "/sys/fs/cgroup" rw,U
        fi
    else
        podman_cmdline --cgroupns=private
    fi

    # nice rlimit (prevents binder messages in dmesg)
    podman_cmdline --ulimit nice=20:20

    # capabilities
    podman_cmdline --cap-drop ALL
    podman_cmdline --cap-add audit_control
    podman_cmdline --cap-add sys_nice
    podman_cmdline --cap-add wake_alarm
    podman_cmdline --cap-add setpcap
    podman_cmdline --cap-add setgid
    podman_cmdline --cap-add setuid
    podman_cmdline --cap-add sys_ptrace
    podman_cmdline --cap-add sys_admin
    podman_cmdline --cap-add block_suspend
    podman_cmdline --cap-add sys_time
    podman_cmdline --cap-add net_admin
    podman_cmdline --cap-add net_raw
    podman_cmdline --cap-add net_bind_service
    podman_cmdline --cap-add kill
    podman_cmdline --cap-add dac_override
    podman_cmdline --cap-add dac_read_search
    podman_cmdline --cap-add fsetid
    podman_cmdline --cap-add mknod
    podman_cmdline --cap-add syslog
    podman_cmdline --cap-add chown
    podman_cmdline --cap-add sys_resource
    podman_cmdline --cap-add fowner
    podman_cmdline --cap-add ipc_lock
    podman_cmdline --cap-add sys_chroot

    # hostname
    podman_cmdline --hostname "lepton-${LEPTON_CONTEXT}"

    # seccomp
    podman_cmdline --security-opt seccomp="${LEPTON_DIR}"/lepton.seccomp.json
}

function podman_extract_rootfs_file()
{
    local FILE="$1"
    local TARGET="$2"
    cp "${LEPTON_DIR}"/../images/rootfs/"${FILE}" "${TARGET}"
}

function generate_app_launch_rc()
{
    local APP_LAUNCH_RC="$(prefix "${1:-}")/lepton_app_launch.rc"

    local APP_MOUNT_TARGET="data/steam_app"
    if is_app_baked; then
        APP_MOUNT_TARGET="$(get_app_mount_dir)"
    fi

    # Our `.apk` is mounted as `base.apk` (see setup_mounts). Hide the other `.apk`s
    # (including the original one) in the overlay, since they end up in the app's
    # install dir, where the package manager would take them for further base APKs
    # of the app on the next boot and fail to parse it. (This only creates whiteouts
    # in the upper dir, which are part of the bake.)
    if ! is_app_baked && [[ "${BASE_APK}" != "base.apk" ]]; then
        println "on early-init" >>"${APP_LAUNCH_RC}"
        println "    exec -- /system/bin/sh -c \"find \"/${APP_MOUNT_TARGET#/}\" -name '*.apk' -a ! -name 'base.apk' -type f -exec rm -f {} +\"" >>"${APP_LAUNCH_RC}"
    fi

    # Only do this if we actually have an app we're trying to launch
    if is_app; then
        # Point /data/data/<app id> at the app's persistent data before the package
        # manager starts (every boot, in case the path moved). installd accepts the
        # symlink as the app's data directory from then on, also when the app gets
        # installed (lepton patch "Accept a symlinked app data directory" in
        # frameworks/native).
        println "on post-fs-data" >>"${APP_LAUNCH_RC}"
        println "    exec -- /system/bin/sh -c \"$(link_app_data_commands)\"" >>"${APP_LAUNCH_RC}"

        # The launch steps run from one script with exec_background. With a plain
        # `exec` per step, init's main loop would be blocked for the whole sequence
        # while the game starts: no other property triggers, and no ctl.start /
        # ctl.interface_start (e.g. lazy HALs, idmap2d) are handled in the meantime.
        local HOST_APP_LAUNCH_SCRIPT="$(prefix "${1:-}")/lepton_app_launch.sh"
        local CONTAINER_APP_LAUNCH_SCRIPT="/vendor/bin/lepton_app_launch.sh"
        local APP_ID="$(get_app_id)"

        # For a baked app we already know where the package manager installed it
        # (its codePath, which is where its overlay gets mounted), so nothing below
        # needs to ask `pm path` for it.
        local APP_DIR=""
        if is_app_baked; then
            APP_DIR="/${APP_MOUNT_TARGET#/}"
            APP_DIR="${APP_DIR%/}"
        fi

        {
            println "#!/system/bin/sh"
            println "# Generated by lepton (generate_app_launch_rc)"

            # The app must only be started once the primary storage is mounted, so
            # that it sees it as mounted from the start (getExternalStorageState(),
            # getExternalFilesDir(), which OpenXR/OpenVR rely on for their paths).
            # StorageManagerService sets this property right before it broadcasts
            # the state change, after MediaProvider has processed it. It only gets
            # mounted after boot_completed, so wait for it in the background while
            # preparing everything else.
            println "/system/bin/waitforprop -t 10 lepton.primary_storage_state mounted &"

            # Make sure the obb symlink is in order.
            println "/vendor/bin/fix_obb_symlink.sh \"${APP_ID}\" \"${APP_DIR}\" &"

            # Settings for the vulkan layers (gpu_debug_app etc.), which must be in
            # place before the app process starts.
            println "/system/bin/sh /vendor/share/vulkan_layer_setup.sh &"

            println "wait"
        } >"${HOST_APP_LAUNCH_SCRIPT}"

        # Add install commands for vulkan layers
        local HOST_LAYER_INSTALL_SCRIPT="$(prefix "${1:-}")/vulkan_layer_setup.sh"
        local CONTAINER_LAYER_INSTALL_SCRIPT="/vendor/share/vulkan_layer_setup.sh"
        generate_vulkan_settings_script > "${HOST_LAYER_INSTALL_SCRIPT}"
        chmod 0755 "${HOST_LAYER_INSTALL_SCRIPT}"
        podman_mount_entry "${HOST_LAYER_INSTALL_SCRIPT}" "${CONTAINER_LAYER_INSTALL_SCRIPT}" ro,U

        if debugger_wait_enabled || strace_enabled; then
            println "Adding debugger wait to app launch"
            println "$(debugger_wait_commands)" >>"${HOST_APP_LAUNCH_SCRIPT}"
        fi

        # Run the actual app
        println "$(run_app_commands)" >>"${HOST_APP_LAUNCH_SCRIPT}"

        chmod 0755 "${HOST_APP_LAUNCH_SCRIPT}"
        podman_mount_entry "${HOST_APP_LAUNCH_SCRIPT}" "${CONTAINER_APP_LAUNCH_SCRIPT}" ro,U

        println "on property:sys.boot_completed=1 && property:ro.lepton.app_baked=1" >>"${APP_LAUNCH_RC}"
        println "    exec_background -- /system/bin/sh ${CONTAINER_APP_LAUNCH_SCRIPT}" >>"${APP_LAUNCH_RC}"

        if strace_enabled; then
            println "Adding strace to app launch"
            println "on property:ro.lepton.ready_for_debugger=true" >>"${APP_LAUNCH_RC}"
            # strace only returns once the app exits, so never block init on it
            println "    exec_background -- /system/bin/sh -c \"$(strace_zygote_commands)\"" >>"${APP_LAUNCH_RC}"
        fi
    fi
    # Android `init` ignores .rc files that are writable by group or others
    touch "${APP_LAUNCH_RC}"
    chmod 0644 "${APP_LAUNCH_RC}"
    podman_mount_entry "${APP_LAUNCH_RC}" "/vendor/etc/init/$(lepton_basename "${APP_LAUNCH_RC}")" ro,U
}


function generate_zygote_launch_rc()
{
    local TURNIP_VARS=(
        TU_GPU_TRACEPOINT
        _TU_DEBUG
        TU_BREADCRUMBS
        TU_DEBUG_STALE_REGS_RANGE
        TU_DEBUG_STALE_REGS_FLAGS
        FD_DEV_FEATURES
        FD_RD_DUMP
        IR3_SHADER_DEBUG
        IR3_SHADER_OVERRIDE_PATH
        MESA_VK_ABORT_ON_DEVICE_LOSS
        MESA_GPU_TRACES
        MESA_VK_ENABLE_SUBMIT_THREAD
        MESA_VK_TRACE
        MESA_VK_TRACE_TRIGGER
        NIR_DEBUG
        NIR_SKIP
    )
    local ZINK_VARS=(
        MESA_EXTENSION_OVERRIDE
        MESA_GLSL_VERSION_OVERRIDE
        MESA_GLES_VERSION_OVERRIDE
        MESA_SHADER_CACHE_MAX_SIZE
        MESA_DISK_CACHE_SINGLE_FILE
        MESA_DISK_CACHE_READ_ONLY_FOZ_DBS
        ZINK_DEBUG
        ZINK_DESCRIPTORS
        ZINK_RENDERDOC
        GALLIUM_THREAD
        ZINK_HANG_ABORT
    )
    local PASSTHROUGH_VARS=(
        "${TURNIP_VARS[@]}"
        "${ZINK_VARS[@]}"

        # FDM injection layer debug options
        FDM_DEBUG
        FOVE_LEVEL

        # Pass through `SteamAppId` so `steamvr` can get at it in `CVRClient::SendConnectMessage()`
        SteamAppId

        # Pass through debugging variables that vrclient can use
        EnableFrameEndMarkers
        DisableTimelineSemaphoreWait

        # Pass through proxy variables
        HTTP_PROXY
        HTTPS_PROXY
        http_proxy
        https_proxy
        NO_PROXY
        no_proxy

        # Pass through home since we mount some config directories in the same
        # locations as on the host such that things can find them the same way
        # as on regular Linux/SteamOS.
        HOME
    )
    local ZYGOTE_LAUNCH_RC="$(prefix "${1:-}")/init.zygote64.rc"
    podman_extract_rootfs_file "/system/etc/init/hw/init.zygote64.rc" "${ZYGOTE_LAUNCH_RC}"
    for VAR in ${PASSTHROUGH_VARS[@]}; do
        if [[ -v "${VAR}" ]]; then
            println "    setenv ${VAR} ${!VAR}" >> "${ZYGOTE_LAUNCH_RC}"
        fi
    done

    # User LEPTON_ENV_* passthrough variables.
    for VAR in $(compgen -v); do
        if [[ "${VAR}" == "LEPTON_ENV_"* ]]; then
            VARNAME="${VAR#LEPTON_ENV_}"
            println "    setenv ${VARNAME} ${!VAR}" >> "${ZYGOTE_LAUNCH_RC}"
        fi
    done

    # provide a vr config file
    podman_mount_entry_optional "$HOME/.config/openvr/openvrpaths.vrpath" "$HOME/.config/openvr/openvrpaths.vrpath" ro,U
    if ! is_sysbake; then
        # Now mount the apps compat mount paths
        # This includes for example the SteamVR directory
        IFS=: read -ra compat_mounts <<< "${STEAM_COMPAT_MOUNTS:-}"
        for compat_mount in "${compat_mounts[@]}"; do
            podman_mount_entry "${compat_mount}" "${compat_mount}" rw
        done

        if [[ -n "$(which steamvr)" ]]; then
            # Each `steamvr ...` call runs several processes, so ask once per path
            local STEAMVR_PATH STEAMVR_LOGPATH STEAMVR_CONFIGPATH
            STEAMVR_PATH="$(steamvr path)"
            STEAMVR_LOGPATH="$(steamvr logpath)"
            STEAMVR_CONFIGPATH="$(steamvr configpath)"

            podman_mount_entry "${STEAMVR_PATH}" "${STEAMVR_PATH}" rw
            # vrclient.so hardcodes this path
            podman_mount_entry "${STEAMVR_PATH}" "/data/steamvr/runtime" rw
            podman_mount_entry "${STEAMVR_LOGPATH}" "${STEAMVR_LOGPATH}" rw
            podman_mount_entry "${STEAMVR_CONFIGPATH}" "${STEAMVR_CONFIGPATH}" ro

            # vrclient falls back to /data/steamvrconfig (not mounted) when unset.
            println "    setenv VR_CONFIG_PATH ${STEAMVR_CONFIGPATH}" >> "${ZYGOTE_LAUNCH_RC}"
            println "    setenv VR_LOG_PATH ${STEAMVR_LOGPATH}" >> "${ZYGOTE_LAUNCH_RC}"
        fi
    fi

    podman_mount_entry "${STEAM_LOG_PATH}" "${STEAM_LOG_PATH}" rw

    # If we're on a Steam new enough to use the unix domain socket, use that!  Otherwise, fall back to TCP.
    local STEAM_SOCKET_PATH="${HOME}/.steam/Steam3Master.sock"
    if [[ -S "${STEAM_SOCKET_PATH}" ]]; then
        podman_mount_entry "${STEAM_SOCKET_PATH}" "${STEAM_SOCKET_PATH}" rw
    else
        STEAM_SOCKET_PATH="$(podman_subnet).1:57343"
    fi
    println "    setenv Steam3Master ${STEAM_SOCKET_PATH}" >> "${ZYGOTE_LAUNCH_RC}"

    chmod 0644 "${ZYGOTE_LAUNCH_RC}"
    podman_mount_entry "${ZYGOTE_LAUNCH_RC}" "/system/etc/init/hw/init.zygote64.rc" ro,U
}

function disable_default_allocator()
{
    println "<manifest version=\"1.0\" type=\"device\"></manifest>" > $(prefix)/allocator.xml
    podman_mount_entry "$(prefix)/allocator.xml" "/vendor/etc/vintf/manifest/android.hardware.graphics.allocator@4.0.xml" rw,U
}

function disable_minigbm()
{
    rm -f $(prefix)/minigbm_msm.rc
    touch $(prefix)/minigbm_msm.rc
    podman_mount_entry "$(prefix)/minigbm_msm.rc" "/vendor/etc/init/allocator.rc" rw,U
    podman_mount_entry "$(prefix)/minigbm_msm.rc" "/vendor/etc/init/android.hardware.graphics.allocator@4.0-service.minigbm_msm.rc" rw,U
}

function disable_qti_display()
{
    println "<manifest version=\"1.0\" type=\"device\"></manifest>" > $(prefix)/qti-display.xml
    rm -f $(prefix)/qti-display.rc
    touch $(prefix)/qti-display.rc
    podman_mount_entry "$(prefix)/qti-display.xml" "/vendor/etc/vintf/manifest/android.hardware.graphics.mapper-impl-qti-display.xml" rw,U
    podman_mount_entry "$(prefix)/qti-display.xml" "/vendor/etc/vintf/manifest/vendor.qti.hardware.display.allocator-service.xml" rw,U
    podman_mount_entry "$(prefix)/qti-display.rc" "/vendor/etc/init/vendor.qti.hardware.display.allocator-service.rc" rw,U
}

function setup_podman_mounts()
{
    local PREFIX="$(prefix)"

    # Tell podman to setup a bunch of dev and bind-mounts for us, mostly dev nodes and whatnot.
    # We obviously can't bake these into the `.img` files, which is why we ask podman to do them at container creation time.

    # Set the rootfs path

    podman_cmdline --env-file /dev/null

    # tmpfs mounts.  `/dev` is special, as it's going to get `dev` devices so it can't be `nodev`.
    local TMPFS_NODES=(tmp var run)
    podman_cmdline --tmpfs /dev:rw,nosuid,noexec,U
    podman_cmdline --tmpfs /dev/socket:rw,nosuid,noexec,U

    for tmpfs in "${TMPFS_NODES[@]}"; do
        podman_cmdline --tmpfs /"${tmpfs}":rw,nosuid,nodev,noexec,U
    done
    podman_cmdline --tmpfs /waydroid/xdg

    local DEV_NODES=(
        zero null full fuse tty char

        # Shared memory
        shm

        # Sound
        snd

        # Necessary for adb
        uhid

        # Necessary for VPN
        net/tun

        random urandom
    )

    # On gitlab we run via swiftshader.
    if [[ "${LEPTON_FORCE_SOFTWARE:-}" != "true" ]]; then
        for dev in renderD128 card0; do
            if [[ -e "/dev/dri/${dev}" ]]; then
                podman_mount_entry "/dev/dri/${dev}" "/dev/dri/${dev}" rw
            fi
        done

        # Mount `/dev/dri/renderD128` as `/dev/kgsl-3d0` for KGSL blob driver usage
        podman_mount_entry "/dev/dri/renderD128" "/dev/kgsl-3d0" rw
    fi

    for dev in "${DEV_NODES[@]}"; do
        if [[ -e "/dev/${dev}" ]]; then
            podman_mount_entry "/dev/${dev}" "/dev/${dev}" rw
        fi
    done

    # v4l2_codec2 only tries the first 10 devices
    local i=0
    for _device in video-dec0 video-enc0; do
        device="$(realpath "/dev/${_device}")"
        if [[ -e "${device}" ]]; then
            podman_mount_entry "${device}" "/dev/video$i" rw
            i=$((i + 1))
        fi
    done

    # By default, we do not allow writes to msg
    local KMSG_MOUNT="/dev/null"
    if [[ "${LEPTON_ALLOW_KMSG:-false}" != "false" ]]; then
        KMSG_MOUNT="/dev/kmsg"
    fi
    podman_mount_entry "${KMSG_MOUNT}" /dev/container_kmsg rw
    podman_mount_entry "${KMSG_MOUNT}" /dev/kmsg rw

    # devpts mount
    podman_mount_entry_type "devpts" /dev/pts "mode=644,ptmxmode=666"

    # debugfs mount
    podman_mount_entry "/sys/kernel/debug" "/sys/kernel/debug" rw
    podman_mount_entry "/sys/kernel/tracing" "/sys/kernel/tracing" rw
    podman_cmdline --tmpfs /sys/fs/bpf:rw,mode=700

    podman_mount_entry_optional "${APK_AUTO_INSTALL_DIR}" "/data/auto_install" rw,U

    DATA_OVERLAY="$(data_mount_path)"

    # Generate `ipconfig.txt` for our ethernet device:
    generate_ipconfig_txt > "$(prefix)/ipconfig.txt"
    mkdir -p "${DATA_OVERLAY}/misc/ethernet"
    touch "${DATA_OVERLAY}/misc/ethernet/ipconfig.txt"
    podman_mount_entry "$(prefix)/ipconfig.txt" "/data/misc/ethernet/ipconfig.txt" rw
    podman_mount_entry "$(prefix)/ipconfig.txt" "/data/misc/apexdata/com.android.tethering/misc/ethernet/ipconfig.txt" rw

    # Mount shader cache directory
    if [[ -d "${STEAM_COMPAT_SHADER_PATH:-}" ]]; then
        podman_mount_entry "${STEAM_COMPAT_SHADER_PATH}" "/data/shaders" rw,U
    fi

    # Mount persistent data path
    if [[ -d "${STEAM_COMPAT_DATA_PATH:-}" ]]; then
        PERSISTENT_DATA_PATH="${STEAM_COMPAT_DATA_PATH}/internal/$(get_app_id)"
        if [[ -d "${STEAM_COMPAT_DATA_PATH}/$(get_app_id)" ]]; then
            if [[ ! -d "${PERSISTENT_DATA_PATH}" ]]; then
                mkdir -p "$(dirname "${PERSISTENT_DATA_PATH}")"
                mv "${STEAM_COMPAT_DATA_PATH}/$(get_app_id)" "${PERSISTENT_DATA_PATH}"
            fi
        fi
        mkdir -p "${PERSISTENT_DATA_PATH}"
        chmod 700 "${PERSISTENT_DATA_PATH}"
    fi

    mkdir -p "${PREFIX}/mounts"
    # Mount steamclient.so directory.  Note that we have to add `libsteamclient` and friends
    # to `/system/etc/public.libraries.txt` so that it's all loadable.
    podman_extract_rootfs_file "/system/etc/public.libraries.txt" "${PREFIX}/mounts/public.libraries.txt"
    if [[ -f "${STEAM_COMPAT_CLIENT_INSTALL_PATH:-}/androidarm64/libsteamclient.so" ]]; then
        for LIBNAME in "${STEAM_COMPAT_CLIENT_INSTALL_PATH}/androidarm64/"*.so; do
            LIBNAME="$(lepton_basename "${LIBNAME}")"
            println "${LIBNAME} nopreload" >>"${PREFIX}/mounts/public.libraries.txt"
            podman_mount_entry "${STEAM_COMPAT_CLIENT_INSTALL_PATH}/androidarm64/${LIBNAME}" "/system/lib64/${LIBNAME}" ro,U
        done
    fi
    podman_mount_entry "${PREFIX}/mounts/public.libraries.txt" "/system/etc/public.libraries.txt" ro,U

    # We need to insert our vulkan loader libraries here so that libopenxr_loader.so can load them.
    # The vulkan loader can load them no problem (sigh) but our plebian libopenxr_loader.so cannot.
    for LIBPATH in "${ENABLED_VULKAN_LAYER_PATHS[@]}"; do
        podman_mount_entry "${LIBPATH}" "/vendor/enabled_vulkan_layers/$(lepton_basename "${LIBPATH}")" ro
    done

    # If we have renderdoc .apk's, mount them in to where we expect them within the container
    if vulkan_layer_enabled "${RENDERDOC_LAYER_NAME}" && [[ -f "/usr/share/renderdoc/plugins/android/${RENDERDOC_APP_ID}.apk" ]]; then
        println "Mounting in renderdoc .apk"
        podman_mount_entry "/usr/share/renderdoc/plugins/android/${RENDERDOC_APP_ID}.apk" "/vendor/apps_to_install/${RENDERDOC_APP_ID}.apk" ro
    fi

    # Mount in our prop file
    podman_mount_entry "$(props_file)" "/vendor/waydroid.prop" ro,U

    # Next, mounts for things like pulse, wayland, etc...
    podman_mount_entry "${XDG_RUNTIME_DIR}/${WAYLAND_DISPLAY}" "/waydroid/xdg/wayland-0" rw,U
    if ! is_sysbake; then
        podman_mount_entry "${PULSE_RUNTIME_PATH}/native" "/waydroid/xdg/pulse/native" rw,U
    fi

    # Disable incompatible services depending on the gfx mode.
    if [[ "${LEPTON_FORCE_SOFTWARE:-}" == "true" ]]; then
        if [[ "$(android_sdk_version)" == "30" ]]; then
            disable_default_allocator
        fi
        disable_minigbm
        disable_qti_display
    else
        if [[ "${LEPTON_USE_QCOM_DRIVER:-false}" == "true" ]]; then
            disable_minigbm
        else
            disable_qti_display
        fi
    fi

    if [[ -n "${DEBUGINFOD_URLS:-}" ]]; then
        # Tell crash dump the debuginfod urls (env does not get inherited from zygote).
        println "${DEBUGINFOD_URLS}" > "$(prefix)/debuginfod_urls.txt"
        podman_mount_entry "$(prefix)/debuginfod_urls.txt" "/vendor/etc/debuginfod_urls.txt" rw,U
    fi
}

function log_moved_dirs()
{
    if [[ -n "${1:-}" ]]; then
        echo "WARNING: lepton moved some files because they had incorrect permissions."
        echo "If you lost something, try looking here: ${1:-}"
    fi
}

MOVED_INACCESSIBLE=""
# The Steam depot does not keep file permissions, so the CI saves them with
# getfacl into these files (paths relative to the Lepton install directory).
# The full ones cover every file of the compat tool and the rootfs: they are
# restored for app launches into a new depot (see restore_permissions --full).
LEPTON_FULL_ACL_FILES=(compat_tool.acl images/rootfs.acl)
# The boot ones cover the few files that Android checks while booting: they
# are restored on every start.
LEPTON_BOOT_ACL_FILES=(rootfs-boot.acl sysbake.acl)

# Restores the permissions from the given ACL files that exist, relative to the
# Lepton install directory. Returns 1 if one of them failed.
function restore_acl_files()
{
    local ACL_FILE
    local RESULT=0
    for ACL_FILE in "$@"; do
        if [[ -f "${ACL_FILE}" ]]; then
            if ! setfacl --restore="${ACL_FILE}"; then
                println "WARNING: Failed to restore some file permissions from ${ACL_FILE}."
                RESULT=1
            fi
        fi
    done
    return "${RESULT}"
}

# restore_permissions [--full]: restores the boot permissions, and with --full
# first the permissions of every file of the compat tool and the rootfs.
function restore_permissions()
{
    if ! command -v setfacl >/dev/null; then
        println "WARNING: setfacl not found, cannot restore the file permissions."
        return 0
    fi

    pushd "${LEPTON_DIR}/.." >/dev/null || return 0

    if [[ "${1:-}" == "--full" ]]; then
        println "Restoring all file permissions..."
        restore_acl_files "${LEPTON_FULL_ACL_FILES[@]}" || true
    fi

    restore_acl_files "${LEPTON_BOOT_ACL_FILES[@]}" || true

    popd >/dev/null || true
}

function ensure_permissions_ok()
{
    local APP_ID="$(get_app_id)"
    if ! is_sysbake && [[ "${LEPTON_CONTEXT:-}" == "steamlaunch-"* ]]; then
        if [[ -n "${STEAM_LOG_PATH}" ]]; then
            # Log files we touch but are not owned by us will cause trouble
            for not_owned_by_us in $(find "${STEAM_LOG_PATH}" ! -uid "$(id -u)" -name "*app_process64*" -type f); do
                # Since the dir is owned by us, we can rm files within it.
                rm -f "${not_owned_by_us}"
            done

            if [[ -n "${APP_ID}" ]]; then
                for not_owned_by_us in $(find "${STEAM_LOG_PATH}" ! -uid "$(id -u)" -name "*${APP_ID}*" -type f); do
                    # Since the dir is owned by us, we can rm files within it.
                    rm -f "${not_owned_by_us}"
                done
            fi
        fi

        if [[ -n "${STEAM_COMPAT_DATA_PATH:-}" ]]; then
            COMPAT_DATA_PATH_STAT="$(stat --format "%u:%g" "${STEAM_COMPAT_DATA_PATH:-}" 2>/dev/null || true)"
            if [[ -n "${COMPAT_DATA_PATH_STAT}" ]] && [[ "${COMPAT_DATA_PATH_STAT}" != "$(id -u):$(id -g)" ]]; then
                # If it's a directory it may not be empty, so we can't rm it => move it.
                mv "${STEAM_COMPAT_DATA_PATH:-}" "${STEAM_COMPAT_DATA_PATH:-}"-backup
                MOVED_INACCESSIBLE+="${STEAM_COMPAT_DATA_PATH:-}-backup "
            fi
            for not_owned_by_us in $(find "${STEAM_COMPAT_DATA_PATH:-}" -maxdepth 1 -type d \( ! -uid "$(id -u)" -a ! -name "*-backup" \) 2>/dev/null || true); do
                # If it's a directory it may not be empty, so we can't rm it => move it.
                mv "${not_owned_by_us}" "${not_owned_by_us}"-backup
                MOVED_INACCESSIBLE+="${not_owned_by_us}-backup "
            done
        fi
        if [[ -n "${STEAM_COMPAT_SHADER_PATH:-}" ]]; then
            SHADER_PATH_STAT="$(stat --format "%u:%g" "${STEAM_COMPAT_SHADER_PATH:-}" 2>/dev/null || true)"
            if [[ -n "${SHADER_PATH_STAT}" ]] && [[ "${SHADER_PATH_STAT}" != "$(id -u):$(id -g)" ]]; then
                # If it's a directory it may not be empty, so we can't rm it => move it.
                mv "${STEAM_COMPAT_SHADER_PATH:-}" "${STEAM_COMPAT_SHADER_PATH:-}"-backup
                MOVED_INACCESSIBLE+="${STEAM_COMPAT_SHADER_PATH:-}-backup "
            fi
            for not_owned_by_us in $(find "${STEAM_COMPAT_SHADER_PATH:-}" -maxdepth 1 -type d ! -uid "$(id -u)" 2>/dev/null || true); do
                # If it's a directory it may not be empty, so we can't rm it => move it.
                # Also since we mount the whole dir as is, we cannot just mv
                # the subdirectories since podman wants to lchown the whole dir
                mv "${STEAM_COMPAT_SHADER_PATH:-}" "${STEAM_COMPAT_SHADER_PATH:-}"-backup
                MOVED_INACCESSIBLE+="${STEAM_COMPAT_SHADER_PATH:-}-backup "
                break
            done
        fi
    fi
}

# Point /data/data/<app id> at the persistent data path of the app, see
# generate_app_launch_rc.
function link_app_data_commands()
{
    print "rm -rf /data/data/$(get_app_id); ln -s '${STEAM_COMPAT_DATA_PATH}/internal/$(get_app_id)' /data/data/$(get_app_id)"
}

function continue_boot_after_bake()
{
    # Allow the launch to proceed.
    podman_attach sh -c "setprop ro.lepton.app_baked 1"
}
