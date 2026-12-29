#!/bin/bash

set -euo pipefail

TESTS_DIR=$( cd -- "$( dirname -- "${BASH_SOURCE[0]}" )" &> /dev/null && pwd )
source "$TESTS_DIR"/test-common.sh

prepare_tests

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

function extract_app_hash()
{
    liblepton/apk_extractor/bin/apk-info-extractor --print-app-hash "$1"
}

cp tests/test-apk.apk "${STEAM_COMPAT_INSTALL_PATH}"

tee /home/steamos/.local/share/Steam/steamapps/appmanifest_testapp.acf <<EOF
"AppState"
{
	"appid"     		"testapp"
	"name"		        "testapp"
	"installdir"		"testapp"
}
EOF

monitor_logcat testapp &
LOGCAT_PID="$!"

(lepton start || test_failure) &

wait_for_boot testapp

wait_for_app testapp com.example.neon42

if [[ -z "$(lepton ps | grep "testapp" | grep "${_GREEN}")" ]]; then
    test_log "version test failed, lepton ps inconsistent (1)!"
    test_failure
fi

# Sleep to prevent 30s early exit bake clear timeout
sleep 80

lepton stop testapp

kill "${LOGCAT_PID}"

if [[ "$(extract_app_hash tests/test-apk.apk)" != "$(cat ${STEAM_COMPAT_DATA_PATH}/baked/app_hash)" ]]; then
    test_log "app_depot_version was stored improperly $(extract_app_hash tests/test-apk.apk) != $(cat ${STEAM_COMPAT_DATA_PATH}/baked/app_hash) (1)."
    test_failure
fi

cp tests/test-apk2.apk "${STEAM_COMPAT_INSTALL_PATH}"/test-apk.apk

monitor_logcat testapp &
LOGCAT_PID="$!"

(lepton start || test_failure) &

wait_for_boot testapp

wait_for_app testapp com.example.neon42

if [[ -z "$(lepton ps | grep "testapp" | grep "${_GREEN}")" ]]; then
    test_log "version test failed, lepton ps inconsistent (1)!"
    test_failure
fi

# Sleep to prevent 30s early exit bake clear timeout
sleep 80

lepton stop testapp

if [[ "$(extract_app_hash tests/test-apk2.apk)" != "$(cat ${STEAM_COMPAT_DATA_PATH}/baked/app_hash)" ]]; then
    test_log "app_depot_version was stored improperly $(extract_app_hash tests/test-apk2.apk) != $(cat ${STEAM_COMPAT_DATA_PATH}/baked/app_hash) (2)."
    test_failure
fi

if [[ "$(extract_app_hash tests/test-apk.apk)" != "$(cat ${STEAM_COMPAT_DATA_PATH}/baked/app_hash)" ]]; then
    test_log "stored app_depot_version did not change."
    test_failure
fi

kill "${LOGCAT_PID}"

unset STEAM_COMPAT_INSTALL_PATH
unset STEAM_COMPAT_CLIENT_INSTALL_PATH
unset STEAM_COMPAT_DATA_PATH
unset STEAM_COMPAT_SHADER_PATH
unset STEAM_FOSSILIZE_DUMP_PATH
unset SteamAppId

test_log "Testing too high sdk version."

# adb is only served in devmode.
sudo /usr/bin/steamos-polkit-helpers/steamos-devkit-mode --enable

monitor_logcat dev &
LOGCAT_PID="$!"

(lepton start dev || test_failure) &

wait_for_boot dev

connect_adb dev
if /usr/lib/android-sdk/platform-tools/adb -s localhost:6555 install tests/test-apk3.apk; then
    test_log "adb install with too high sdk version failed since adb install succeeded."
    test_failure
fi

lepton stop dev

kill "${LOGCAT_PID}"

export STEAM_COMPAT_INSTALL_PATH="/home/steamos/.local/share/Steam/steamapps/common/testapp"
export STEAM_COMPAT_CLIENT_INSTALL_PATH=/home/steamos/.local/share/Steam
export STEAM_COMPAT_DATA_PATH=/home/steamos/.local/share/Steam/steamapps/compatdata/testapp
export STEAM_COMPAT_SHADER_PATH=/home/steamos/.local/share/Steam/steamapps/shadercache/testapp
export STEAM_FOSSILIZE_DUMP_PATH=/home/steamos/.local/share/Steam/steamapps/shadercache/testapp/fozpipelinesv6/steamapp_pipeline_cache
export SteamAppId=testapp

monitor_logcat testapp &
LOGCAT_PID="$!"

echo "Testing different lepton depot version."

(lepton start || test_failure) &

wait_for_boot testapp

wait_for_app testapp com.example.neon42

if [[ -z "$(lepton ps | grep "testapp" | grep "${_GREEN}")" ]]; then
    test_log "version test failed, lepton ps inconsistent (1)!"
    test_failure
fi

# Sleep to prevent 30s early exit bake clear timeout
sleep 80

lepton stop testapp

kill "${LOGCAT_PID}"

FIRST_DEPOT_VERSION="$(cat ${STEAM_COMPAT_DATA_PATH}/baked/app_last_depot_version)"

echo "DIFFERENT_VERSION_TEST_ROOTFS" > images/version.txt
echo "DIFFERENT_VERSION_TEST_COMPAT_TOOL" > version.txt

monitor_logcat testapp &
LOGCAT_PID="$!"

(lepton start || test_failure) &

wait_for_boot testapp

wait_for_app testapp com.example.neon42

if [[ -z "$(lepton ps | grep "testapp" | grep "${_GREEN}")" ]]; then
    test_log "version test failed, lepton ps inconsistent (1)!"
    test_failure
fi

# Sleep to prevent 30s early exit bake clear timeout
sleep 80

lepton stop testapp

SECOND_DEPOT_VERSION="$(cat ${STEAM_COMPAT_DATA_PATH}/baked/app_last_depot_version)"

if [[ "${FIRST_DEPOT_VERSION}" == "${SECOND_DEPOT_VERSION}" ]] || [[ -z "${FIRST_DEPOT_VERSION}" ]] || [[ -z "${SECOND_DEPOT_VERSION}" ]]; then
    test_log "app/depot version test failed due to empty depot version or match: \"${FIRST_DEPOT_VERSION}\", \"${SECOND_DEPOT_VERSION}\""
fi

kill "${LOGCAT_PID}"

test_log "testapp app version test finished"

