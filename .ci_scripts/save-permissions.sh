#!/bin/bash

set -euo pipefail

if [[ $# -ne 2 ]]; then
    echo "Usage: ${BASH_SOURCE[0]} directory aclfile"
    exit 1
fi

DIR="${1}"
ACL_FILE="${2}"

pushd "${DIR}" > /dev/null

TMP_FILE="$(mktemp)"
trap 'rm -f "${TMP_FILE}"' EXIT

find . -mindepth 1 \
    \( -type l -prune \) -o \
    \( ! -path "./${ACL_FILE}" -printf '%P\0' \) |
    xargs -0 -r getfacl --physical --numeric -- |
    grep -v -e '^# owner: ' -e '^# group: ' > "${TMP_FILE}"

# The ACL file goes into DIR, as its paths are relative to DIR.
mkdir -p "$(dirname "${ACL_FILE}")"
mv "${TMP_FILE}" "${ACL_FILE}"
chmod 644 "${ACL_FILE}"

echo "Saved the permissions of $(grep -c '^# file: ' "${ACL_FILE}") files in ${DIR}/${ACL_FILE}"

popd > /dev/null
