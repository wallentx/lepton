#!/bin/bash

set -euo pipefail

TESTS_DIR=$( cd -- "$( dirname -- "${BASH_SOURCE[0]}" )" &> /dev/null && pwd )
source "$TESTS_DIR"/test-common.sh

prepare_tests

APP_ID=com.example.neon42

function packages_xml_has()
{
    [[ -s "$1" ]] && grep -aq "$2" "$1"
}

test_log "Checking the sysbake packages.xml"
SYSBAKE_PACKAGES_XML="$(pwd)/sysbake/system/packages.xml"
for PACKAGE in android com.android.systemui com.android.settings; do
    if ! packages_xml_has "${SYSBAKE_PACKAGES_XML}" "${PACKAGE}"; then
        test_log "Bake test failed, ${PACKAGE} is missing from ${SYSBAKE_PACKAGES_XML}!"
        test_failure
    fi
done

export STEAM_COMPAT_INSTALL_PATH="/home/steamos/.local/share/Steam/steamapps/common/testapp"
export STEAM_COMPAT_CLIENT_INSTALL_PATH=/home/steamos/.local/share/Steam
export STEAM_COMPAT_DATA_PATH=/home/steamos/.local/share/Steam/steamapps/compatdata/testapp
export STEAM_COMPAT_SHADER_PATH=/home/steamos/.local/share/Steam/steamapps/shadercache/testapp
export STEAM_FOSSILIZE_DUMP_PATH=/home/steamos/.local/share/Steam/steamapps/shadercache/testapp/fozpipelinesv6/steamapp_pipeline_cache
export SteamAppId=testapp

mkdir -p "${STEAM_COMPAT_INSTALL_PATH}"
mkdir -p "${STEAM_COMPAT_CLIENT_INSTALL_PATH}"
mkdir -p "${STEAM_COMPAT_DATA_PATH}"
mkdir -p "${STEAM_COMPAT_SHADER_PATH}"
mkdir -p "${STEAM_FOSSILIZE_DUMP_PATH}"

cp tests/test-apk.apk "${STEAM_COMPAT_INSTALL_PATH}"

tee /home/steamos/.local/share/Steam/steamapps/appmanifest_testapp.acf <<EOF2
"AppState"
{
	"appid"     		"testapp"
	"name"		        "testapp"
	"installdir"		"testapp"
}
EOF2

monitor_logcat testapp &
LOGCAT_PID="$!"

test_log "Checking the appbake packages.xml"
(lepton start || test_failure) &

wait_for_boot testapp

wait_for_app testapp "${APP_ID}"

# The app only launches after install_app succeeded, so the marker must be there.
if [[ ! -f "${STEAM_COMPAT_DATA_PATH}/baked/app_install_complete" ]]; then
    test_log "Bake test failed, app_install_complete was not written!"
    test_failure
fi

# The package manager writes packages.xml shortly (not right) after an install.
# This is the container's live /data, so check while the app is still running:
# stopping within 30s of the start would count as an early exit and clear the bake.
APP_PACKAGES_XML="${STEAM_COMPAT_DATA_PATH}/baked/data_overlay/system/packages.xml"
END=$((SECONDS + 30))
until packages_xml_has "${APP_PACKAGES_XML}" "${APP_ID}"; do
    if (( SECONDS >= END )); then
        test_log "Bake test failed, ${APP_ID} did not show up in ${APP_PACKAGES_XML}!"
        test_failure
    fi
    sleep 1
done

for PACKAGE in android com.android.systemui; do
    if ! packages_xml_has "${APP_PACKAGES_XML}" "${PACKAGE}"; then
        test_log "Bake test failed, ${PACKAGE} is missing from ${APP_PACKAGES_XML}!"
        test_failure
    fi
done

# And the package manager inside the container agrees.
if [[ "$(lepton run testapp pm path "${APP_ID}" 2>/dev/null)" != *"package:"* ]]; then
    test_log "Bake test failed, the package manager does not know ${APP_ID}!"
    test_failure
fi

lepton stop testapp

kill "${LOGCAT_PID}" || true

test_log "bake test finished"
