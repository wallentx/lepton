#!/bin/bash
#
# Initialize/update the Android source checkout in ${IMAGE_DIR}/output with repo.

set -eo pipefail

source "$( cd -- "$( dirname -- "${BASH_SOURCE[0]}" )" &> /dev/null && pwd )/common.sh"

IS_CI=false
if [[ "${1:-}" == "--ci" ]]; then
    IS_CI=true
    shift
fi

require_container

mkdir -p "${IMAGE_DIR}/output"
pushd "${IMAGE_DIR}/output" >/dev/null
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
        repo init $REPO_INIT_ARGS -u "${MANIFEST_URL}" -b "${MANIFEST_BRANCH}" "${REPO_INIT_EXTRA_ARGS[@]}" --git-lfs
    fi

    mkdir -p .repo/local_manifests
    for dir in "${LOCAL_MANIFEST_DIRS[@]}"; do
        cp "${IMAGE_DIR}/${dir}"/*.xml .repo/local_manifests
    done

    # From here on out, use the repo that it itself downloads
    REPO="${IMAGE_DIR}/output/.repo/repo/repo"

    REPO_SYNC_ARGS=
    if [[ "$IS_CI" == "true" ]]; then
        REPO_SYNC_ARGS="--current-branch --no-tags --no-clone-bundle --jobs-network=16 --jobs-checkout=$(nproc)"
    fi

    if ! ${REPO} sync $REPO_SYNC_ARGS --force-sync --force-checkout --force-remove-dirty --jobs-network=4 --jobs-checkout=$(nproc); then
        ${REPO} sync $REPO_SYNC_ARGS --force-sync --force-checkout --force-remove-dirty -j1 --jobs-network=1 --jobs-checkout=$(nproc)
    fi
popd >/dev/null
