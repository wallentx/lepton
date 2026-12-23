#!/bin/bash
#
# Build an image: IMAGE_DIR=image-14 buildscripts/do_build.sh [--update]
# (or simply image-14/do_build.sh [--update]).

source "$( cd -- "$( dirname -- "${BASH_SOURCE[0]}" )" &> /dev/null && pwd )/common.sh"

if ! podman image exists "${BUILDER_IMAGE}"; then
    podman build -t "${BUILDER_IMAGE}" --build-arg ANDROID_VERSION="${ANDROID_VERSION}" \
        -f "${REPO_ROOT}/builder_image/Containerfile" "${REPO_ROOT}"
fi

if [[ ! -f "${STATE_DIR}/.bashrc" ]]; then
    echo "Baking .bashrc..."
    "${BUILDSCRIPTS_DIR}/bake_bashrc.sh"
fi

if [[ " $@ " == *" --update "* ]]; then
    "${BUILDSCRIPTS_DIR}/container.sh" "/workspace/buildscripts/update_repositories.sh"
fi

"${BUILDSCRIPTS_DIR}/container.sh" "/workspace/buildscripts/build_image.sh" --ci && \
"${BUILDSCRIPTS_DIR}/package_rootfs.sh"
