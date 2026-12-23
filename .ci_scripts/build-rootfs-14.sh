#!/bin/bash

set -euo pipefail

PROJECT_DIR="$( cd -- "$( dirname -- "${BASH_SOURCE[0]}" )" &> /dev/null && pwd )"

IMAGE_DIR=image-14 "${PROJECT_DIR}/../buildscripts/build_image.sh" --ci "$@"

LEPTON_ROOTFS_VERSION="$(git describe --tags --always)"

echo "${LEPTON_ROOTFS_VERSION}" > image-14/version.txt
