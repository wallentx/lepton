#!/bin/bash

set -euo pipefail

TESTS_DIR=$( cd -- "$( dirname -- "${BASH_SOURCE[0]}" )" &> /dev/null && pwd )
source "$TESTS_DIR"/test-common.sh

prepare_tests --keep-colors

sudo pacman -Sy --noconfirm tesseract tesseract-data imagemagick

test_log "Testing screen contents"

cp tests/test-apk.apk .

monitor_logcat test-apk.apk &
LOGCAT_PID="$!"

(lepton start test-apk.apk || test_failure) &

wait_for_boot test-apk.apk

wait_for_app test-apk.apk com.example.neon42

screen_deadline=$((SECONDS + 30))
while true; do
    lepton run test-apk.apk screencap -p > screen.png

    convert screen.png -alpha off -colorspace RGB -fx "(r > 0.5 && g < 0.2 && b < 0.2) ? 1 : 0" screen_filtered.png
    convert screen_filtered.png -negate screen_filtered_negated.png

    screen_text="$(tesseract screen_filtered_negated.png stdout --psm 7 -c tessedit_char_whitelist=0123456789)"
    if [[ "${screen_text}" == "42" ]]; then
        break
    fi

    if (( SECONDS >= screen_deadline )); then
        test_log "screen contents not as expected after 30 seconds! ${screen_text}"
        print_screen test-apk.apk
        test_failure
    fi
    sleep 1
done

lepton stop test-apk.apk

kill "${LOGCAT_PID}"

test_log "screen contents test finished"
