#!/bin/bash

set -euo pipefail

CI_DIR="$( cd -- "$( dirname -- "${BASH_SOURCE[0]}" )" &> /dev/null && pwd )"
PROJECT_DIR="${CI_DIR}/../"

LEPTON_VERSION="$(git describe --tags --always)"

ARCH=aarch64

pushd compat_tool/liblepton/apk_extractor
make
popd

pushd compat_tool/liblepton/mdns_publisher
make
popd

pushd compat_tool/liblepton/binderctl
make
popd

mkdir -p install
pushd install

cp ${PROJECT_DIR}/compat_tool/lepton .

# temp symlink
ln -sf lepton fauxdroid

cp -ra ${PROJECT_DIR}/compat_tool/toolmanifest.vdf .
cp -ra ${PROJECT_DIR}/README.md .
cp -ra ${PROJECT_DIR}/LICENSE.md .
cp -ra ${PROJECT_DIR}/LICENSES .
mkdir -p liblepton
cp -a ${PROJECT_DIR}/compat_tool/liblepton/*.sh liblepton
cp -a ${PROJECT_DIR}/compat_tool/liblepton/lepton.seccomp.json liblepton
cp -a ${PROJECT_DIR}/compat_tool/liblepton/soreplacements.txt liblepton
cp -ra ${PROJECT_DIR}/compat_tool/liblepton/perfetto liblepton
mkdir -p images
cp -ra ${PROJECT_DIR}/compat_tool/images/rootfs_overlay images

mkdir -p liblepton/apk_extractor/bin
install -m755 ${PROJECT_DIR}/compat_tool/liblepton/apk_extractor/bin/apk-info-extractor liblepton/apk_extractor/bin/apk-info-extractor
mkdir -p liblepton/mdns_publisher/bin
install -m755 ${PROJECT_DIR}/compat_tool/liblepton/mdns_publisher/bin/lepton-mdns-publish liblepton/mdns_publisher/bin/lepton-mdns-publish
mkdir -p liblepton/images/rootfs_overlay/vendor/bin
install -m755 ${PROJECT_DIR}/compat_tool/liblepton/binderctl/bin/binderctl images/rootfs_overlay/vendor/bin/binderctl
echo "${LEPTON_VERSION}" > version.txt

# The runner may reuse the checkout of a job that ran with umask 0000. Git does not notice, it only
# tracks the executable bit.
chmod -R u=rwX,go=rX .

# Steam does not restore file permissions, lepton restores them at startup.
"${CI_DIR}"/save-permissions.sh . compat_tool.acl

tar --zstd -cf "${PROJECT_DIR}"/compat_tool.tar.zst .

popd
