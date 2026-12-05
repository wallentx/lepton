#!/bin/bash
# Build this image; see buildscripts/do_build.sh (pass --update to sync the sources first).
IMAGE_DIR="$( cd -- "$( dirname -- "${BASH_SOURCE[0]}" )" &> /dev/null && pwd )" \
    exec "$(dirname "${BASH_SOURCE[0]}")/../buildscripts/do_build.sh" "$@"
