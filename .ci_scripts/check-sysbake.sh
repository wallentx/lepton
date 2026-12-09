#!/bin/bash
#
# Sanity-check a sysbake directory: the package manager must have written
# system/packages.xml, and it must know the system packages. Android 12+ may store
# packages.xml as binary XML, so this greps the raw bytes for package names.
#   check-sysbake.sh <sysbake dir>

set -euo pipefail

PACKAGES_XML="${1:?usage: $0 <sysbake dir>}/system/packages.xml"

if [[ ! -s "${PACKAGES_XML}" ]]; then
    echo "check-sysbake: ${PACKAGES_XML} is missing or empty!" >&2
    exit 1
fi

for PACKAGE in android com.android.systemui com.android.settings; do
    if ! grep -aq "${PACKAGE}" "${PACKAGES_XML}"; then
        echo "check-sysbake: ${PACKAGE} is missing from ${PACKAGES_XML}!" >&2
        exit 1
    fi
done

echo "check-sysbake: ${PACKAGES_XML} looks good."
