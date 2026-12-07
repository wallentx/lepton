#!/bin/bash
#
# Bake the builder container's .bashrc (valve preamble + the container's own) into
# the image's state dir; container.sh mounts it as /root/.bashrc.

set -eo pipefail

source "$( cd -- "$( dirname -- "${BASH_SOURCE[0]}" )" &> /dev/null && pwd )/common.sh"

mkdir -p "${STATE_DIR}"
rm -f "${STATE_DIR}/.bashrc"
"${BUILDSCRIPTS_DIR}/container.sh" "cat ~/.bashrc > .buildstate/.bashrc_temp"
cat "${BUILDSCRIPTS_DIR}/valve_bashrc.preamble" > "${STATE_DIR}/.bashrc"
echo >> "${STATE_DIR}/.bashrc"
cat "${STATE_DIR}/.bashrc_temp" >> "${STATE_DIR}/.bashrc"
rm -f "${STATE_DIR}/.bashrc_temp"
