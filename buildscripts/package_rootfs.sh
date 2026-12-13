#!/bin/bash

set -euo pipefail

source "$( cd -- "$( dirname -- "${BASH_SOURCE[0]}" )" &> /dev/null && pwd )/common.sh"

OUTPUT_DIR="${REPO_ROOT}/compat_tool/images"

for IMG_FILE in system.img vendor.img; do
    if [[ ! -f "${IMAGE_DIR}/${IMG_FILE}" ]]; then
        echo "ERROR: Cannot find ${IMG_FILE}" >&2
        exit 1
    fi
done

TMP_DIR="$(mktemp -d)"

function cleanup()
{
    rm -rf "${TMP_DIR}"
}
trap cleanup EXIT

# Slurp this up into a tarball:
echo -n "Copying rootfs to ${OUTPUT_DIR}..."

# Convert using sqfs2tar (avoids using root to mount) to tar and combine
# system
sqfs2tar "${IMAGE_DIR}/system.img" > "${TMP_DIR}/rootfs.tar"
# vendor
sqfs2tar -r vendor "${IMAGE_DIR}/vendor.img" > "${TMP_DIR}/vendor.tar"
# combine
tar -A --file="${TMP_DIR}/rootfs.tar" "${TMP_DIR}/vendor.tar"

rm -rf "${OUTPUT_DIR}/rootfs"
mkdir -p "${OUTPUT_DIR}/rootfs"
tar -xf "${TMP_DIR}/rootfs.tar" -C "${OUTPUT_DIR}/rootfs"
cp "${IMAGE_DIR}/NOTICE.txt" "${OUTPUT_DIR}"

# Convert apex to flattened apex
function flatten_apexes()
{
    shopt -s nullglob

    for f in *.apex; do
        fnosuffix="${f%.apex}"
        mkdir -p "$f.unzip"
        mkdir -p "${fnosuffix}" "$f.mount"
        unzip $f -d "$f.unzip" >/dev/null
        if [[ -n "${GITLAB_CI:-}" ]]; then
            debugfs -R "rdump / $f.mount" "$f.unzip/apex_payload.img"
        else
            fuse2fs -o fakeroot "$f.unzip/apex_payload.img" "$f.mount"
        fi
        rsync -a --exclude='lost+found' "$f.mount"/* "${fnosuffix}"/
        chown -R $(id -u):$(id -g) "${fnosuffix}"
        if [[ -z "${GITLAB_CI:-}" ]]; then
            fusermount3 -u "$f.mount"
        fi
        rm -r "$f.unzip"
        rm -r "$f.mount"
        rm "$f"
    done
}

if [[ "${FLATTEN_APEXES}" == "true" ]]; then
    pushd "${OUTPUT_DIR}"/rootfs/system/apex >/dev/null
    flatten_apexes
    popd >/dev/null

    pushd "${OUTPUT_DIR}"/rootfs/vendor/apex >/dev/null
    flatten_apexes
    popd >/dev/null
fi

if [[ "${REMOVE_BLUETOOTH_APKS}" == "true" ]]; then
    find "${OUTPUT_DIR}" -type f -iname '*Bluetooth*.apk' -delete
fi

shopt -s nullglob
for APEX_APP in "${REMOVE_APEX_APPS[@]}"; do
    if [[ "${FLATTEN_APEXES}" != "true" ]]; then
        echo "ERROR: REMOVE_APEX_APPS needs FLATTEN_APEXES=true" >&2
        exit 1
    fi
    # Apps in APEXes are installed as <name>@<version>
    APEX_APP_DIRS=("${OUTPUT_DIR}/rootfs/system/apex/${APEX_APP}"@*)
    if (( ${#APEX_APP_DIRS[@]} == 0 )); then
        echo "WARNING: ${APEX_APP} not found, can't remove it" >&2
    fi
    rm -rf "${APEX_APP_DIRS[@]}"
done

echo "Done!"
