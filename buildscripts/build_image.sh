#!/bin/bash
#
# Build system.img and vendor.img of ${IMAGE_DIR} (inside the builder container).
#   build_image.sh [--ci] [lunch target]

set -euo pipefail

source "$( cd -- "$( dirname -- "${BASH_SOURCE[0]}" )" &> /dev/null && pwd )/common.sh"

require_container

IS_CI=false
DO_UPDATE=true
LUNCH_TARGET=""

while [[ $# -gt 0 ]]; do
    case "$1" in
        --ci)
            set +u
            source ~/.bashrc
            set -euo pipefail
            IS_CI=true
            ;;
        --no-update)
            DO_UPDATE=false
            ;;
        -*)
            echo "Unknown argument: $1" >&2
            exit 1
            ;;
        *)
            if [[ -n "$LUNCH_TARGET" ]]; then
                echo "Only one lunch target is allowed." >&2
                exit 1
            fi
            LUNCH_TARGET="$1"
            ;;
    esac
    shift
done

# The checkout and the patches give all files the current time. Make everything that is unchanged
# since the cached build look old, so that only the changes are rebuilt. The files copied by
# copy_vendored_projects.sh always count as changed.
# The .repo and out caches must be from the same build, otherwise changes would be missed.
restore_unchanged_file_times()
{
    # Nothing to reuse
    [[ -d out/soong ]] || return 0

    # Projects without the ref are new or replaced by our copies
    repo forall -v -c '
        git rev-parse -q --verify refs/lepton/built >/dev/null 2>&1 || exit 0
        changed=$(git -c core.quotePath=false diff --name-only --no-renames refs/lepton/built HEAD) &&
        git ls-tree -r -t -z --name-only HEAD | xargs -0 touch -c -h -d 2000-01-01 -- . || exit 1
        [ -n "$changed" ] || exit 0
        echo "$REPO_PATH: $(echo "$changed" | wc -l) changed files"
        { echo "$changed"; echo "$changed" | xargs -d "\n" dirname --; } | xargs -d "\n" touch -c -h --'
}

if [[ "${IS_CI}" != "false" ]]; then
    # The cached projects are still at the patched HEAD of the last build, remember it
    if [[ -d "${IMAGE_DIR}/output/.repo/projects" ]]; then
        find "${IMAGE_DIR}/output/.repo/projects" -type d -name '*.git' -prune \
            -exec git --git-dir={} update-ref refs/lepton/built HEAD \;
    fi

    if [[ "${DO_UPDATE}" == "false" ]]; then
        echo "Checking out the cached sources"
        (cd "${IMAGE_DIR}/output" && repo sync -l)
    else
        echo "Running 'update_repositories.sh'"
        "${BUILDSCRIPTS_DIR}/update_repositories.sh" --ci
    fi
elif [[ ! -f "${IMAGE_DIR}/output/.repo/manifest.xml" ]]; then
    echo "Running 'update_repositories.sh'"
    "${BUILDSCRIPTS_DIR}/update_repositories.sh"
fi

echo "Sources have been checked out."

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

    set +u

    # Apply all our patches
    source build/envsetup.sh

    ${PATCH_COMMAND}

    if [[ "$IS_CI" == "true" ]]; then
        echo "Restoring build cache timestamps."
        restore_unchanged_file_times
        echo "Restored build cache timestamps."
    fi

    # Set target
    lunch "${LUNCH_TARGET:-${DEFAULT_LUNCH_TARGET}}"
    get_build_var BUILD_FINGERPRINT

    set -euo pipefail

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
