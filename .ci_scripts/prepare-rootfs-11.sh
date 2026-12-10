#!/bin/bash

CI_DIR="$( cd -- "$( dirname -- "${BASH_SOURCE[0]}" )" &> /dev/null && pwd )"
PROJECT_DIR="${CI_DIR}/../"

IMAGE_DIR=image-11 "${PROJECT_DIR}/buildscripts/package_rootfs.sh"

mkdir -p install-rootfs/images/rootfs
cp -ra "${PROJECT_DIR}"/compat_tool/images/rootfs/* install-rootfs/images/rootfs
cp -ra "${PROJECT_DIR}"/compat_tool/images/NOTICE.txt install-rootfs/images
cp -ra "${PROJECT_DIR}"/image-11/version.txt install-rootfs/images

# Steam does not restore file permissions, lepton restores them at startup.
"${CI_DIR}"/save-permissions.sh install-rootfs images/rootfs.acl || exit 1

tar --zstd -cf "${PROJECT_DIR}"/rootfs.tar.zst -C install-rootfs .
