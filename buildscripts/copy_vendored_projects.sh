#!/bin/bash
#
# Copy the image's vendored projects into the Android tree (run from build_image.sh).

set -eo pipefail

source "$( cd -- "$( dirname -- "${BASH_SOURCE[0]}" )" &> /dev/null && pwd )/common.sh"

ANDROID_ROOT="${IMAGE_DIR}/output"

# Force-copy over the contents of our vendored projects, so that local changes
# are reflected without needing to push changes up to the actual repositories.
mkdir -p "${ANDROID_ROOT}/device/valve/lepton"
rsync -Pa --delete "${IMAGE_DIR}/android_device_valve_lepton/" "${ANDROID_ROOT}/device/valve/lepton"
# Sources shared by all images (see image-common/README.md)
mkdir -p "${ANDROID_ROOT}/device/valve/lepton-common"
rsync -Pa --delete "${REPO_ROOT}/image-common/" "${ANDROID_ROOT}/device/valve/lepton-common"
mkdir -p "${ANDROID_ROOT}/hardware/waydroid"
rsync -Pa --delete "${IMAGE_DIR}/android_hardware_waydroid/" "${ANDROID_ROOT}/hardware/waydroid"
mkdir -p "${ANDROID_ROOT}/vendor/extra"
# Only Android 11 builds on top of the Waydroid vendor tree
if [[ -d "${IMAGE_DIR}/android_vendor_waydroid" ]]; then
    rsync -Pa --delete "${IMAGE_DIR}/android_vendor_waydroid/" "${ANDROID_ROOT}/vendor/extra"
fi
if [[ "${VENDOR_VALVE_RSYNC_DELETE}" == "true" ]]; then
    rsync -Pa --delete "${IMAGE_DIR}/android_vendor_valve/" "${ANDROID_ROOT}/vendor/extra"
else
    rsync -Pa "${IMAGE_DIR}/android_vendor_valve/" "${ANDROID_ROOT}/vendor/extra"
fi

for copy in "${EXTRA_FILE_COPIES[@]}"; do
    cp "${IMAGE_DIR}/${copy%%:*}" "${ANDROID_ROOT}/${copy#*:}"
done
