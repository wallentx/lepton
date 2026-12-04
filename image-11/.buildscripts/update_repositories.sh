#!/bin/bash

set -eo pipefail

ROOT_DIR="$(dirname "$( cd -- "$( dirname -- "${BASH_SOURCE[0]}" )" &> /dev/null && pwd )" )"

IS_CI=false
if [[ "${1:-}" == "--ci" ]]; then
    IS_CI=true
fi

if [ ! -f /run/.containerenv ] && [ ! -f /.dockerenv ]; then
    echo "You must run me inside podman or docker! I do things to git config --global and such, you REALLY don't want me touching your stuff."
    exit 1
fi


# Initialize/Update repositories with `repo`
mkdir -p "${ROOT_DIR}/output"
pushd "${ROOT_DIR}/output" >/dev/null
    REPO_INIT_ARGS=
    if [[ "$IS_CI" == "true" ]]; then
        # CI always starts from a clean checkout and builds once: fetch only the
        # pinned revision of each project, no history, no tags, no clone bundles
        # (bundles carry full history). --partial-clone saves nothing at depth 1
        # since the checkout needs every blob anyway.
        REPO_INIT_ARGS="--depth=1 --current-branch --no-tags --no-clone-bundle"
    fi
    if [[ -f .repo/manifest.xml ]]; then
        repo forall -c 'git reset --hard ; git clean -ffdx' || true
    else
        repo init $REPO_INIT_ARGS -u https://github.com/LineageOS/android.git -b lineage-18.1 --git-lfs
    fi

    mkdir -p "${ROOT_DIR}"/output/.repo/local_manifests
    cp "${ROOT_DIR}"/android_vendor_waydroid/manifest_scripts/manifests-30/*.xml "${ROOT_DIR}"/output/.repo/local_manifests
    cp "${ROOT_DIR}"/android_vendor_valve/manifest_scripts/manifests-30/*.xml "${ROOT_DIR}"/output/.repo/local_manifests

    # From here on out, use the repo that it itself downloads
    REPO=${ROOT_DIR}/output/.repo/repo/repo

    REPO_SYNC_ARGS=
    if [[ "$IS_CI" == "true" ]]; then
        REPO_SYNC_ARGS="--current-branch --no-tags --no-clone-bundle --jobs-network=16 --jobs-checkout=$(nproc)"
    fi

    if ! ${REPO} sync $REPO_SYNC_ARGS --force-sync --force-checkout --force-remove-dirty --jobs-network=4 --jobs-checkout=$(nproc); then
        ${REPO} sync $REPO_SYNC_ARGS --force-sync --force-checkout --force-remove-dirty -j1 --jobs-network=1 --jobs-checkout=$(nproc)
    fi
popd >/dev/null
