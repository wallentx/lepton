#!/bin/bash

function props_file()
{
    print "$(prefix)/lepton.prop"
}

function setup_props()
{
    local CONTEXT="${1:-${LEPTON_CONTEXT}}"
    PROPS_FILE="$(props_file)"
    PROPERTIES=""
    SOREPLACEMENTS_FILE="${LEPTON_DIR}/soreplacements.txt"
    function props_echo()
    {
        PROPERTIES+="$@"$'\n'
    }
    rm -f "${PROPS_FILE}"

    # Parse the list of so file replacements based on their buildid
    while read -r BUILDID SONAME; do
        [[ "${BUILDID}" == \#* ]] && continue
        props_echo "ro.lepton.soreplace.${BUILDID}=${SONAME}"
    done < "${SOREPLACEMENTS_FILE}"

    # If we don't have `ashmem`, tell android to use `memfd` instead.
    if [[ ! -e /dev/ashmem ]]; then
        props_echo "sys.use_memfd=true"
    fi

    if steamos_devmode_enabled; then
        props_echo "ro.lepton.devmode=true"
    else
        props_echo "ro.lepton.devmode=false"
    fi

    # Android 12+ writes packages.xml etc. as binary XML by default; lepton parses
    # packages.xml with grep/sed, so keep it as text.
    if [[ "$(android_sdk_version)" != "30" ]]; then
        props_echo "persist.sys.binary_xml=false"
    fi

    props_echo "ro.vendor.v4l2_codec2.encoder.supported.h264=true"
    props_echo "ro.vendor.v4l2_codec2.encoder.supported.vp8=true"
    props_echo "ro.vendor.v4l2_codec2.encoder.supported.vp9=true"
    props_echo "ro.vendor.v4l2_codec2.decoder.supported.h264=true"
    props_echo "ro.vendor.v4l2_codec2.decoder.supported.vp8=true"
    props_echo "ro.vendor.v4l2_codec2.decoder.supported.vp9=true"
    props_echo "ro.vendor.v4l2_codec2.decoder.supported.hevc=true"
    props_echo "ro.vendor.v4l2_codec2.decoder.supported.av1=true"
    props_echo "ro.vendor.v4l2_codec2.decoder.supported.h264.secure=true"
    props_echo "ro.vendor.v4l2_codec2.decoder.supported.vp8.secure=true"
    props_echo "ro.vendor.v4l2_codec2.decoder.supported.vp9.secure=true"
    props_echo "ro.vendor.v4l2_codec2.decoder.supported.hevc.secure=true"

    local VAR
    for VAR in $(compgen -A variable LEPTON_GFXRECON_); do
        local OPTION="${VAR#LEPTON_GFXRECON_}"
        local VALUE="${!VAR}"
        props_echo "debug.gfxrecon.${OPTION,,}=${VALUE}"
    done

    # Unpriv single user mode
    # bpfloader is disabled
    props_echo "bpf.progs_loaded=1"
    # ueventd is disabled
    props_echo "ro.cold_boot_done=true"

    # We have to use dex2oat64 as we are 64-bit only.
    props_echo "dalvik.vm.dex2oat64.enabled=true"
    props_echo "dalvik.vm.usejit=true"

    # Video/Rendering props
    props_echo "debug.stagefright.ccodec=4"
    props_echo "debug.stagefright.c2-poolmask=0xfe0000"

    props_echo "ro.opengles.version=196609"
    props_echo "ro.hardware.camera=v4l2"

    if [[ "${LEPTON_FORCE_SOFTWARE:-}" == "true" ]]; then
        # sysbake on gitlab
        if [[ "$(android_sdk_version)" == "30" ]]; then
            props_echo "ro.hardware.egl=swiftshader"
        else
            props_echo "ro.hardware.egl=angle"
            props_echo "ro.hardware.vulkan=pastel"
        fi
        props_echo "ro.hardware.gralloc=default"
        # tests on gitlab
        props_echo "ro.hardware.vulkan=pastel"
    else
        # Default to using turnip as our driver, but allow using the qcom driver
        if [[ "${LEPTON_USE_QCOM_DRIVER:-false}" == "true" ]]; then
            props_echo "ro.hardware.egl=angle"
            props_echo "ro.hardware.vulkan=adreno"
            props_echo "ro.hardware.gralloc=qti-display"
            props_echo "vendor.gralloc.disable_ubwc=1"
        else
            props_echo "ro.hardware.egl=mesa"
            props_echo "ro.hardware.vulkan=freedreno"
            props_echo "ro.hardware.gralloc=minigbm_msm"
        fi

        # Zink + disable kopper to work with mesa
        props_echo "mesa.loader.driver.override=zink"
        props_echo "mesa.libgl.kopper.disable=true"

        # Tell Fossilize to write out shaders to this directory
        if is_app && [[ -n "${STEAM_FOSSILIZE_DUMP_PATH:-}" ]]; then
            local DUMP_SUBPATH="${STEAM_FOSSILIZE_DUMP_PATH#"${STEAM_COMPAT_SHADER_PATH}"/}"
            props_echo "debug.fossilize.dump_path=/data/shaders/${DUMP_SUBPATH}"
            props_echo "mesa.shader.cache.disable=false"
            props_echo "mesa.shader.cache.dir=/data/shaders"
        fi
    fi

    props_echo "ro.vndk.lite=true"
    props_echo "ro.product.model=Lepton"
    props_echo "ro.product.manufacturer=Valve"

    props_echo "ro.steam.running_in_app_container=true"

    # Set logcat to use a specific buffer size (useful when debugging)
    props_echo "ro.logd.size=${LEPTON_LOGCAT_BUFFER_SIZE:-256K}"
    props_echo "ro.logd.filter=disable"
    # Don't log the kernel dmesg in logcat (we don't mount it anyways in a normal launch)
    props_echo "ro.logd.kernel=false"

    # Perhaps someday enable iorapd for I/O prefetching on apps
    # NOTE: In my testing, iorapd is so slow to start, we have to wait an extra 400ms
    # for it to be ready, which is a non-starter for us, as we always start from boot!
    #props_echo "ro.iorapd.enable=true"
    #props_echo "ro.iorapd.dexopt.enable=true"
    #props_echo "ro.iorapd.perfetto.enable=true"
    #props_echo "ro.iorapd.readahead.enable=true"

    # This is queried by the Android Vulkan loader at startup time
    # and is set by SurfaceFlinger. Our SurfaceFlinger is run using Zink.
    # Thus, set this ourselves to avoid a deadlock.
    props_echo "service.sf.present_timestamp=0"

    # Disable services we don't actually need
    # android/frameworks/base/services/java/com/android/server/SystemServer.java
    # prevents "connecting to camera service" spam
    props_echo "config.disable_cameraservice=true"
    props_echo "config.disable_otadexopt=true"
    props_echo "config.disable_networktime=true"

    # Disable boot animation
    props_echo "debug.sf.nobootanimation=1"

    # Don't let SurfaceFlinger prime its RenderEngine shader cache at boot.
    # Lepton boots on every launch and SurfaceFlinger rarely does client
    # composition (the hwcomposer forwards app buffers to the host), so this
    # work is wasted. It is also on the critical path: RenderEngine runs the
    # priming on its thread, SystemUI's Application.onCreate blocks on
    # SurfaceControl.getGPUContextPriority() (which queues behind it), and
    # SurfaceFlinger::bootFinished() waits for it. In the Android 14 sysbake it
    # took 23s ("Shader cache generated 120 shaders in 23457 ms"), got SystemUI
    # killed for an ANR, and delayed boot_completed by about as much.
    props_echo "service.sf.prime_shader_cache=0"

    props_echo "waydroid.xdg_runtime_dir=/waydroid/xdg"
    props_echo "waydroid.pulse_runtime_path=/waydroid/xdg/pulse"
    props_echo "waydroid.stub_sensors_hal=1"

    # Lepton is never headless. The hwcomposer only ever shows the windows of
    # `lepton.active_app_id` (and whatever is on top of them) in a single window, and only
    # once that app has actually drawn something itself (splash screens don't count).
    # Apps that never display anything (e.g. VR apps) therefore never get a window, and
    # neither do containers without an app (e.g. when baking).
    if is_dev_container; then
        # Development containers show the whole Android UI instead, even when an app has
        # been installed into them (which sets `lepton.active_app_id`).
        props_echo "lepton.show_full_ui=true"
        props_echo "waydroid.background_start=false"
    fi

    props_echo "lepton.active_app_launch_timeout=${LEPTON_APP_LAUNCH_TIMEOUT:-60}"

    # Tell `libsteam_api.so` where to find `libsteamclient.so`
    props_echo "lepton.steamclient.path=/system/lib64/libsteamclient.so"

    # SteamVR uses the UID as a key for a number of IPC mechanisms.  We override what
    # getuid() returns inside the container, so we pass in some oracle information here.
    props_echo "lepton.steamvr.ipcpipe_uid=$(id -u)"

    # Tell renderdoc to flip certain behavioral switches for us:
    props_echo "debug.renderdoc.autograntpermissions=1"

    # Enable traced
    props_echo "persist.traced.enable=1"
    if is_app; then
        props_echo "debug.atrace.app_0=$(get_app_id)"
    fi

    # We have a system service that watches for a process exit matching
    # this package name, and then shuts down the container.
    if is_app; then
        props_echo "lepton.app_id=$(get_app_id)"

        # This one isn't watched by the process observer, but it is
        # used by other tools like the perfetto and renderdoc integrations
        props_echo "lepton.active_app_id=$(get_app_id)"
    fi

    if is_app_baked; then
        props_echo "ro.lepton.app_baked=1"
    fi

    # Set correct timezone
    local TIMEZONE_STR="$(readlink /etc/localtime)"
    TIMEZONE_STR="${TIMEZONE_STR#/usr/share/zoneinfo/}"
    props_echo "persist.sys.timezone=${TIMEZONE_STR}"

    # adb over TLS, to paired hosts, on a fixed port (adbd), with wireless debugging
    # pairing without Wi-Fi on a fixed port (Settings > Developer options > Wireless
    # debugging), so that a stock host adb auto-connects after pairing once (see
    # debugging.md). Only in devmode, like the mDNS publishing; otherwise adbd doesn't
    # listen on the network at all (ro.lepton.adb_tls_port=0).
    if steamos_devmode_enabled && [[ -n "${LEPTON_ADB_TLS_PORT:-}" ]] &&
        [[ -n "${LEPTON_ADB_PAIRING_PORT:-}" ]]; then
        props_echo "ro.lepton.adb_tls_port=${LEPTON_ADB_TLS_PORT}"
        props_echo "ro.lepton.adb_pairing_port=${LEPTON_ADB_PAIRING_PORT}"
        props_echo "ro.lepton.adb_guid=$(adb_guid "${CONTEXT}")"
        # The keys of the paired hosts, in ${HOME}/.config/lepton/keys on the host (see
        # setup_mounts), so that pairings survive clearing the baked data and a host paired
        # with one context may connect to all of them.
        props_echo "ro.lepton.adb_keys_dir=/lepton/config/keys"
        # Unencrypted adb, as before (`adb tcpip`). Only forwarded to the USB network link to the
        # development machine (see forward_ports).
        if [[ -n "${LEPTON_ADB_PORT:-}" ]]; then
            props_echo "service.adb.tcp.port=${LEPTON_ADB_PORT}"
            # No key needed, like over a USB cable. Only if unencrypted adb is only forwarded from
            # the USB network links, with pesto.
            if command -v pesto >/dev/null; then
                props_echo "ro.lepton.adb_unencrypted_no_auth=1"
            fi
        fi
    else
        props_echo "ro.lepton.adb_tls_port=0"
    fi

    println "${PROPERTIES}" >"${PROPS_FILE}"

    # Android `init` refuses to load a file with group-writable permissions
    chmod 0644 "${PROPS_FILE}"
}
