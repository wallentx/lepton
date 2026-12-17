#!/bin/bash
#
# Build system.img and vendor.img of ${IMAGE_DIR} (inside the builder container).
#   build_image.sh [--ci] [lunch target]

set -eo pipefail

source "$( cd -- "$( dirname -- "${BASH_SOURCE[0]}" )" &> /dev/null && pwd )/common.sh"

require_container

IS_CI=false
if [[ "${1:-}" == "--ci" ]]; then
    source ~/.bashrc
    IS_CI=true
    shift
fi

if [[ ! -f "${IMAGE_DIR}/output/.repo/manifest.xml" ]] || [[ "${IS_CI}" != "false" ]]; then
    echo "Android source checkout not found, automatically running 'update_repositories.sh'"
    if [[ "${IS_CI}" != "false" ]]; then
        "${BUILDSCRIPTS_DIR}/update_repositories.sh" --ci
    else
        "${BUILDSCRIPTS_DIR}/update_repositories.sh"
    fi
fi

# Android loves to strip, if you aren't a fan of stripping,
# uncomment this line to make it stop.
# cp "${BUILDSCRIPTS_DIR}/strip-stub.sh" "${IMAGE_DIR}/output/build/soong/scripts/strip.sh"

# Build switches of this image (BUILD_ENV in image.conf)
if (( ${#BUILD_ENV[@]} )); then
    export "${BUILD_ENV[@]}"
fi

pushd "${IMAGE_DIR}/output" >/dev/null
    # Copy in vendored projects
    "${BUILDSCRIPTS_DIR}/copy_vendored_projects.sh"

    # Apply all our patches
    source build/envsetup.sh
    ${PATCH_COMMAND}

    # Set target
    lunch "${1:-${DEFAULT_LUNCH_TARGET}}"
    get_build_var BUILD_FINGERPRINT

    num_procs=$(nproc)
    if [[ "$IS_CI" == "true" ]]; then
        make installclean -j${num_procs} | grep --line-buffered -o "[0-9]\+%" | stdbuf -oL -eL uniq || true
        # PREBUILD_TARGETS (image.conf); if this fails, the image build below shows the error
        if (( ${#PREBUILD_TARGETS[@]} )); then
            echo "Building host tools first: ${PREBUILD_TARGETS[*]##*/}"
            make "${PREBUILD_TARGETS[@]}" -j${num_procs} 2>&1 | grep --line-buffered -o "[0-9]\+%" | stdbuf -oL -eL uniq || true
        fi
        echo "Starting build... (logs will be in output/out/verbose.log.gz)"
        make systemimage vendorimage -j${num_procs} 2>&1 | grep --line-buffered -o "[0-9]\+%" | stdbuf -oL -eL uniq
    else
        make installclean -j${num_procs} || true
        if (( ${#PREBUILD_TARGETS[@]} )); then
            make "${PREBUILD_TARGETS[@]}" -j${num_procs} 2>&1 || true
        fi
        make systemimage vendorimage -j${num_procs} 2>&1
    fi

    "./${NOTICE_PYTHON}" build/tools/generate-notice-files.py -s "${OUT}/obj/NOTICE_FILES/src" --title "Lepton Android Licenses" --text "${OUT}/NOTICE.txt"

    # Convert sparse images to dense images that we can mount.  Place them in our root directory.
    rm -f "${IMAGE_DIR}/system.img" "${IMAGE_DIR}/vendor.img"
    simg2img "${OUT}/system.img" "${IMAGE_DIR}/system.img"
    simg2img "${OUT}/vendor.img" "${IMAGE_DIR}/vendor.img"
    tar -I 'zstd -T0' -cf "${IMAGE_DIR}/symbols.tar.zst" -C "${OUT}/symbols" .
    cp "${OUT}/NOTICE.txt" "${IMAGE_DIR}"
popd >/dev/null
