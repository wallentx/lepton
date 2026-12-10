#!/bin/bash

set -euo pipefail

TESTS_DIR=$( cd -- "$( dirname -- "${BASH_SOURCE[0]}" )" &> /dev/null && pwd )
source "$TESTS_DIR"/test-common.sh

prepare_tests

# The lepton install directory: the tests run from it.
LEPTON_INSTALL_DIR="$(pwd)"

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

# Checks that the files listed in an ACL file have the permissions it lists.
function check_acl_file()
{
    local ACL_FILE="$1"
    local ACTUAL="$(mktemp)"

    (
        cd "${LEPTON_INSTALL_DIR}"
        sed -n 's/^# file: //p' "${ACL_FILE}" | tr '\n' '\0' |
            xargs -0 -r getfacl --physical --numeric -- 2>&1 |
            grep -v -e '^# owner: ' -e '^# group: '
    ) > "${ACTUAL}"

    # getfacl writes a blank line after each entry; ignore blank lines on both sides.
    if ! diff <(grep -v '^$' "${LEPTON_INSTALL_DIR}/${ACL_FILE}") <(grep -v '^$' "${ACTUAL}") > "${ACTUAL}.diff"; then
        test_log "Permissions do not match ${ACL_FILE}:"
        test_log "$(head -n 50 "${ACTUAL}.diff")"
        rm -f "${ACTUAL}" "${ACTUAL}.diff"
        return 1
    fi
    rm -f "${ACTUAL}" "${ACTUAL}.diff"
    test_log "Permissions match ${ACL_FILE}"
}

# Starts testapp, waits until it runs and keeps it running long enough to count
# as baked, then stops it.
function run_testapp()
{
    (lepton start || test_failure) &

    wait_for_boot testapp 120 || test_failure
    wait_for_app testapp com.example.neon42 || test_failure

    # Sleep to prevent the early exit bake clear timeout
    sleep 80

    lepton stop testapp
}

for ACL_FILE in compat_tool.acl images/rootfs.acl rootfs-boot.acl sysbake.acl; do
    if [[ ! -f "${ACL_FILE}" ]]; then
        test_log "${ACL_FILE} is missing"
        test_failure
    fi
done

monitor_logcat testapp &
LOGCAT_PID="$!"

test_log "Testing the full permission restore with everything set to 777."

# Simulate a Steam depot that does not keep any permissions.
chmod -R 777 "${LEPTON_INSTALL_DIR}"

run_testapp

for ACL_FILE in compat_tool.acl images/rootfs.acl rootfs-boot.acl sysbake.acl; do
    check_acl_file "${ACL_FILE}" || test_failure
done

test_log "Testing that only the boot permissions are restored when the depot did not change."

# A file that is only in the full ACL files, and one that is in the boot ones.
FULL_ONLY_FILE=images/NOTICE.txt
BOOT_FILE="$(grep -m1 '^# file: ' rootfs-boot.acl | sed 's/^# file: //')"
chmod 777 "${FULL_ONLY_FILE}" "${BOOT_FILE}"

run_testapp

check_acl_file rootfs-boot.acl || test_failure
check_acl_file sysbake.acl || test_failure

if [[ "$(stat -c '%a' "${FULL_ONLY_FILE}")" != "777" ]]; then
    test_log "The full permission restore ran although the depot did not change"
    test_failure
fi

test_log "Testing that the full permissions are restored after a depot update."

# A new compat tool comes with a new version.txt, which changes the depot version.
chmod -R 777 "${LEPTON_INSTALL_DIR}"
echo "permissions-test" >> version.txt

run_testapp

for ACL_FILE in compat_tool.acl images/rootfs.acl rootfs-boot.acl sysbake.acl; do
    check_acl_file "${ACL_FILE}" || test_failure
done

test_log "permissions test finished"

kill ${LOGCAT_PID} || true
