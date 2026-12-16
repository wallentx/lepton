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
    if [[ "$IS_CI" == "true" ]] && [[ -d .repo/projects ]]; then
        # The CI cache must hold shallow projects only. repo never makes a project that
        # was once fetched with full history shallow again (it drops --depth when a cached
        # project has no "shallow" file), so one full fetch would stay in the cache forever.
        # If the cache has such projects, start over from an empty checkout.
        FULL_HISTORY_PROJECTS="$(find .repo/projects -type d -name '*.git' -prune ! -exec test -e '{}/shallow' ';' -print)"
        if [[ -n "${FULL_HISTORY_PROJECTS}" ]]; then
            echo "Cached checkout has $(wc -l <<< "${FULL_HISTORY_PROJECTS}") projects with full history, e.g.:"
            head -n 10 <<< "${FULL_HISTORY_PROJECTS}"
            echo "Discarding the cached checkout and syncing shallow from scratch."
            find . -mindepth 1 -maxdepth 1 ! -name out -exec rm -rf {} +
        fi
    fi

    REPO_INIT_ARGS=
    if [[ "$IS_CI" == "true" ]]; then
        # CI always starts from a clean checkout and builds once: fetch only the
        # pinned revision of each project, no history, no tags, no clone bundles
        # (bundles carry full history). --partial-clone saves nothing at depth 1
        # since the checkout needs every blob anyway.
        REPO_INIT_ARGS="--depth=1 --current-branch --no-tags --no-clone-bundle"
    fi
    repo init $REPO_INIT_ARGS -u "${MANIFEST_URL}" -b "${MANIFEST_BRANCH}" "${REPO_INIT_EXTRA_ARGS[@]}" --git-lfs

    mkdir -p .repo/local_manifests
    for dir in "${LOCAL_MANIFEST_DIRS[@]}"; do
        cp "${IMAGE_DIR}/${dir}"/*.xml .repo/local_manifests
    done

    # From here on out, use the repo that it itself downloads
    REPO="${IMAGE_DIR}/output/.repo/repo/repo"

    REPO_SYNC_ARGS=
    if [[ "$IS_CI" == "true" ]]; then
        REPO_SYNC_ARGS="--current-branch --no-tags --no-clone-bundle"
    fi

    if ! ${REPO} sync $REPO_SYNC_ARGS --optimized-fetch --force-sync --force-checkout --force-remove-dirty -j$(nproc); then
        ${REPO} sync $REPO_SYNC_ARGS --optimized-fetch --force-sync --force-checkout --force-remove-dirty -j1
    fi

    if [[ "$IS_CI" == "true" ]]; then
        # repo sync deletes the checkouts of projects that left the manifest but keeps their
        # git data in .repo; drop it so it doesn't pile up in the CI cache.
        if ${REPO} help gc >/dev/null 2>&1; then
            ${REPO} gc --yes
        fi
    fi
popd >/dev/null
