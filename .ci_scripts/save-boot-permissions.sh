#!/bin/bash
#
# Write two small ACL files with the permissions that Android needs to boot:
# rootfs-boot.acl (init .rc files and property files of the rootfs and the
# rootfs overlay) and sysbake.acl (the parts of the baked /data that init and
# the property service check). Unlike compat_tool.acl and images/rootfs.acl,
# lepton restores these on every start, as they are small. The full ones are
# only restored when the compat tool or the rootfs changed.
#
# Usage: save-boot-permissions.sh <lepton install dir> <output dir>
#
# The paths in the ACL files are relative to the lepton install directory.

set -euo pipefail

if [[ $# -ne 2 ]]; then
    grep -m1 '^# Usage:' "${BASH_SOURCE[0]}" | sed 's/^# //' >&2
    exit 1
fi

OUT_DIR="$(realpath "${2}")"
cd "${1}"

shopt -s nullglob

ROOTFS=images/rootfs
OVERLAY=images/rootfs_overlay
# The sysbake directory is mounted as /data
SYSBAKE=sysbake

# setfacl --restore needs a blank line after each entry, or it merges the next
# entry into this one.
function acl_entry()
{
    printf '# file: %s\nuser::%s\ngroup::%s\nother::%s\n\n' "$1" "$2" "$3" "$4"
}

# The rootfs files keep the permissions they have in the rootfs and the rootfs
# overlay (as in images/rootfs.acl and compat_tool.acl), so that restoring the
# boot permissions after the full ones does not change anything.
ROOTFS_BOOT_FILES=()

function rc_files()
{
    local f
    for f in "$1"/*.rc "$1"/*.32rc "$1"/*.33rc "$1"/*.34rc; do
        if [[ -f "${f}" ]]; then
            ROOTFS_BOOT_FILES+=("${f}")
        fi
    done
}

for root in "${ROOTFS}" "${OVERLAY}"; do
    for dir in \
        system/etc/init \
        system/etc/init/hw \
        system/system_ext/etc/init \
        system/system_ext/etc/init/hw \
        vendor/etc/init \
        vendor/etc/init/hw \
        vendor/etc
    do
        if [[ -d "${root}/${dir}" ]]; then
            rc_files "${root}/${dir}"
        fi
    done

    for apex in "${root}"/system/apex/* "${root}"/vendor/apex/*; do
        if [[ -d "${apex}/etc" ]]; then
            rc_files "${apex}/etc"
        fi
    done
done

for file in \
    system/build.prop \
    system/etc/prop.default \
    system/etc/ftrace_synthetic_events.conf \
    system/system_ext/build.prop \
    vendor/build.prop \
    vendor/default.prop \
    vendor/etc/prop.default \
    vendor/etc/boringssl_self_test.zygote64.rc \
    vendor/odm/etc/build.prop \
    system/product/build.prop \
    init.environ.rc
do
    if [[ -f "${ROOTFS}/${file}" ]]; then
        ROOTFS_BOOT_FILES+=("${ROOTFS}/${file}")
    fi
done

# Same format as save-permissions.sh
if [[ ${#ROOTFS_BOOT_FILES[@]} -gt 0 ]]; then
    getfacl --physical --numeric -- "${ROOTFS_BOOT_FILES[@]}" |
        grep -v -e '^# owner: ' -e '^# group: ' > "${OUT_DIR}/rootfs-boot.acl"
else
    : > "${OUT_DIR}/rootfs-boot.acl"
fi

{
    for dir in \
        "" \
        system \
        misc \
        misc/recovery \
        misc/recovery/proc
    do
        if [[ -d "${SYSBAKE}/${dir}" ]]; then
            acl_entry "${SYSBAKE}${dir:+/${dir}}" rwx r-x r-x
        fi
    done

    for file in \
        system/entropy.dat \
        misc/recovery/ro.build.fingerprint \
        misc/recovery/proc/version
    do
        if [[ -f "${SYSBAKE}/${file}" ]]; then
            acl_entry "${SYSBAKE}/${file}" rw- r-- r--
        fi
    done

    if [[ -d "${SYSBAKE}/property" ]]; then
        acl_entry "${SYSBAKE}/property" rwx --- ---

        for f in "${SYSBAKE}"/property/*; do
            if [[ -f "${f}" ]]; then
                acl_entry "${f}" rw- --- ---
            fi
        done
    fi
} > "${OUT_DIR}/sysbake.acl"

echo "Saved the boot permissions of $(grep -c '^# file: ' "${OUT_DIR}/rootfs-boot.acl") rootfs files and $(grep -c '^# file: ' "${OUT_DIR}/sysbake.acl") sysbake files in ${OUT_DIR}"
