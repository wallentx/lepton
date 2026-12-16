#!/bin/bash
#
# Deploy the compat tool, the Android rootfs and the sysbake of a GitLab pipeline
# to a device.
#
# Usage: deploy-pipeline.sh [--symbols] <11|14> <pipeline id or URL> [device IP or host name]
#
# Downloads compat_tool.tar.zst (build-compat-tool-job) and rootfs.tar.zst
# (prepare-rootfs-job for Android 11, prepare-rootfs-14-job for Android 14) from
# the pipeline, decompresses them, rsyncs them to /home/steamos/compat_tool.tar
# and /home/steamos/rootfs-<11|14>.tar on steamos@<device> and extracts them
# there into the directory that `cdf` (Android 11) or `cdf14` (Android 14)
# changes to in the device's shell, after emptying that directory.
#
# From sysbake-job (Android 11) or sysbake-14-job (Android 14) it also deploys
# install/sysbake.tar.zst (extracted to sysbake/), sysbake.xattrs and the boot
# permission files sysbake.acl and rootfs-boot.acl. The full permission files
# compat_tool.acl and images/rootfs.acl are part of the tarballs.
#
# With --symbols (or -s) it also deploys the debug symbols of the Android image:
# symbols.tar.zst of build-rootfs-job (Android 11) or build-rootfs-14-job
# (Android 14) gets unpacked here, and every binary in it with a build id is
# copied to ~/.cache/debuginfod_client/<build id>.debug on the device. That is
# the cache of the debuginfod client that symbolizes crash backtraces in
# Lepton's containers (lepton mounts it as /debuginfo.cache in developer mode),
# and the client uses files there without asking any debuginfod server. So this
# works with the lepton of any pipeline, without changing it or Steam's
# environment. The symbols that the previous --symbols deploy of the same
# Android version put there are removed (unless the other version uses them).
# Needs python3 here.
#
# Fails before changing anything on the device if one of these jobs did not
# succeed or lacks one of these artifacts.
#
# Without a device address, the device that answers to frame.local over mDNS is
# used (as steamos@frame, or steamos@frame.local if plain "frame" doesn't resolve).
#
# Needs a GitLab personal access token with read_api scope: GITLAB_TOKEN, else
# the contents of ~/.config/gitlab.token, else the token of a `docker login` or
# `podman login` to the GitLab instance or its registry, from ~/.config/docker.json,
# ~/.docker/config.json or the podman auth files (an "auth" entry; credential
# helpers are not supported).
# Optional: GITLAB_URL (default https://gitlab.steamos.cloud),
#           GITLAB_PROJECT (default deckard/lepton),
#           LEPTON_DEPLOY_CACHE (default ~/.cache/lepton-deploy; downloads are kept
#           there per pipeline, so a second deploy of the same pipeline skips them).

set -euo pipefail

usage() {
    grep -m1 '^# Usage:' "${BASH_SOURCE[0]}" | sed 's/^# //' >&2
    exit 1
}

WITH_SYMBOLS=false
while [[ $# -gt 0 && "${1}" == -* ]]; do
    case "${1}" in
        -s|--symbols) WITH_SYMBOLS=true; shift ;;
        --) shift; break ;;
        *) echo "Unknown option '${1}'" >&2; usage ;;
    esac
done
[[ $# -eq 2 || $# -eq 3 ]] || usage
ANDROID_VERSION="${1}"
PIPELINE="${2}"
case "${ANDROID_VERSION}" in
    11) ROOTFS_JOB=prepare-rootfs-job;    SYSBAKE_JOB=sysbake-job;    SYMBOLS_JOB=build-rootfs-job;    CD_COMMAND=cdf ;;
    14) ROOTFS_JOB=prepare-rootfs-14-job; SYSBAKE_JOB=sysbake-14-job; SYMBOLS_JOB=build-rootfs-14-job; CD_COMMAND=cdf14 ;;
    *) echo "Android version must be 11 or 14, not '${ANDROID_VERSION}'" >&2; usage ;;
esac
if [[ $# -eq 3 ]]; then
    DEVICE="steamos@${3}"
elif getent hosts frame.local >/dev/null 2>&1; then
    # No address given, but a device announces itself as frame.local over mDNS
    if getent hosts frame >/dev/null 2>&1; then
        DEVICE="steamos@frame"
    else
        DEVICE="steamos@frame.local"
    fi
else
    echo "No device address given and frame.local does not resolve (mDNS)" >&2
    usage
fi

COMPAT_TOOL_JOB=build-compat-tool-job

# Accept both a plain id and a pipeline URL (.../-/pipelines/12345)
PIPELINE_ID="${PIPELINE%%\?*}"
PIPELINE_ID="${PIPELINE_ID%/}"
PIPELINE_ID="${PIPELINE_ID##*/}"
if ! [[ "${PIPELINE_ID}" =~ ^[0-9]+$ ]]; then
    echo "Cannot get a pipeline id out of '${PIPELINE}'" >&2
    exit 1
fi

GITLAB_URL="${GITLAB_URL:-https://gitlab.steamos.cloud}"
GITLAB_PROJECT="${GITLAB_PROJECT:-deckard/lepton}"
API="${GITLAB_URL%/}/api/v4/projects/${GITLAB_PROJECT//\//%2F}"

for tool in curl jq zstd rsync ssh base64; do
    command -v "${tool}" >/dev/null || { echo "${tool} is not installed" >&2; exit 1; }
done
SYMBOLS_BY_BUILD_ID="$(dirname -- "${BASH_SOURCE[0]}")/symbols-by-build-id.py"
if [[ "${WITH_SYMBOLS}" == true ]]; then
    command -v python3 >/dev/null || { echo "--symbols needs python3, which is not installed" >&2; exit 1; }
    [[ -f "${SYMBOLS_BY_BUILD_ID}" ]] || { echo "${SYMBOLS_BY_BUILD_ID} is missing" >&2; exit 1; }
fi

if [[ -z "${GITLAB_TOKEN:-}" && -f "${HOME}/.config/gitlab.token" ]]; then
    GITLAB_TOKEN="$(tr -d '[:space:]' < "${HOME}/.config/gitlab.token")"
fi
# Otherwise take the token of a docker/podman login to the GitLab
# host or its registry (the "auth" entry is base64 of "user:token").
if [[ -z "${GITLAB_TOKEN:-}" ]]; then
    GITLAB_HOST="${GITLAB_URL#*://}"
    GITLAB_HOST="${GITLAB_HOST%%/*}"
    for auth_file in "${HOME}/.config/docker.json" "${HOME}/.docker/config.json" \
                     "${XDG_RUNTIME_DIR:-/nonexistent}/containers/auth.json" \
                     "${HOME}/.config/containers/auth.json"; do
        [[ -f "${auth_file}" ]] || continue
        auth="$(jq -r --arg h "${GITLAB_HOST}" '
            .auths // {} | to_entries
            | map(select((.key | sub("^https?://"; "") | sub("/.*$"; "")) as $k
                         | $k == $h or $k == "registry." + $h))
            | map(.value.auth // empty) | first // empty' "${auth_file}")"
        if [[ -n "${auth}" ]]; then
            GITLAB_TOKEN="$(base64 -d <<<"${auth}" 2>/dev/null | cut -d: -f2-)"
            [[ -n "${GITLAB_TOKEN}" ]] && { echo "Using the GitLab login from ${auth_file}"; break; }
        fi
    done
fi
if [[ -z "${GITLAB_TOKEN:-}" ]]; then
    echo "Set GITLAB_TOKEN or put a GitLab access token with read_api scope into ~/.config/gitlab.token" >&2
    exit 1
fi

api() {
    curl --fail --silent --show-error --location --header "PRIVATE-TOKEN: ${GITLAB_TOKEN}" "$@"
}

# One ssh connection for all steps, so a password is asked for at most once.
SSH_CONTROL_DIR="$(mktemp -d)"
trap 'ssh -o ControlPath="${SSH_CONTROL_DIR}/ctl" -O exit "${DEVICE}" 2>/dev/null || true; rm -rf "${SSH_CONTROL_DIR}"' EXIT
SSH=(ssh -o ControlMaster=auto -o ControlPath="${SSH_CONTROL_DIR}/ctl" -o ControlPersist=10m)

# Find the device's target directory first, so a typo in the IP or a missing
# cdf14 shows up before gigabytes get downloaded. cdf/cdf14 are aliases of the
# device's interactive shell, hence bash -i.
TARGET_DIR="$("${SSH[@]}" "${DEVICE}" "bash -ic '${CD_COMMAND} >/dev/null && pwd'" 2>/dev/null | tail -n1 || true)"
if [[ -z "${TARGET_DIR}" ]] || ! "${SSH[@]}" "${DEVICE}" "test -d '${TARGET_DIR}'"; then
    echo "Could not find the directory behind '${CD_COMMAND}' on ${DEVICE}." >&2
    echo "Is the device reachable and is ${CD_COMMAND} defined in its ~/.bashrc?" >&2
    exit 1
fi
# It gets emptied before the extraction: only accept an empty directory or an
# existing Lepton install, never the home directory or anything near /.
if ! "${SSH[@]}" "${DEVICE}" "d='${TARGET_DIR}'
        case \"\$d\" in /|/home|/home/*/|\"\$HOME\"|\"\$HOME/\") exit 1 ;; esac
        [ \"\$(echo \"\$d\" | tr -cd / | wc -c)\" -ge 3 ] || exit 1
        [ -f \"\$d/lepton\" ] || [ -z \"\$(ls -A \"\$d\")\" ]"; then
    echo "${DEVICE}:${TARGET_DIR} (from ${CD_COMMAND}) is neither empty nor a Lepton install; not emptying it" >&2
    exit 1
fi
if [[ "${WITH_SYMBOLS}" == true ]] && ! "${SSH[@]}" "${DEVICE}" 'test -e /etc/steamos-devkit-enabled'; then
    echo "Note: ${DEVICE} is not in developer mode; Lepton only uses the debug symbols in developer mode" >&2
fi
echo "Deploying pipeline ${PIPELINE_ID} (Android ${ANDROID_VERSION}) to ${DEVICE}:${TARGET_DIR}"

echo "Looking up the jobs of pipeline ${PIPELINE_ID} ..."
JOBS="$(api "${API}/pipelines/${PIPELINE_ID}/jobs?per_page=100")"

job_id() {
    local id status
    id="$(jq -r --arg n "$1" '[.[] | select(.name == $n)] | max_by(.id) | .id // empty' <<<"${JOBS}")"
    status="$(jq -r --arg n "$1" '[.[] | select(.name == $n)] | max_by(.id) | .status // empty' <<<"${JOBS}")"
    if [[ -z "${id}" ]]; then
        echo "Pipeline ${PIPELINE_ID} has no $1" >&2
        return 1
    fi
    if [[ "${status}" != "success" ]]; then
        echo "$1 (job ${id}) of pipeline ${PIPELINE_ID} is '${status}', not 'success'" >&2
        return 1
    fi
    echo "${id}"
}
COMPAT_TOOL_JOB_ID="$(job_id "${COMPAT_TOOL_JOB}")"
ROOTFS_JOB_ID="$(job_id "${ROOTFS_JOB}")"
SYSBAKE_JOB_ID="$(job_id "${SYSBAKE_JOB}")"
if [[ "${WITH_SYMBOLS}" == true ]]; then
    SYMBOLS_JOB_ID="$(job_id "${SYMBOLS_JOB}")"
fi

CACHE_DIR="${LEPTON_DEPLOY_CACHE:-${XDG_CACHE_HOME:-${HOME}/.cache}/lepton-deploy}/pipeline-${PIPELINE_ID}-android${ANDROID_VERSION}"
mkdir -p "${CACHE_DIR}"

# fetch <job id> <artifact name> [<artifact dir>]: download [<dir>/]<name>.tar.zst
# and decompress it to <name>.tar
fetch() {
    local job="$1" name="$2" dir="${3:+${3}/}"
    if [[ -f "${CACHE_DIR}/${name}.tar" ]]; then
        echo "${name}.tar already downloaded"
        return
    fi
    echo "Downloading ${name}.tar.zst from job ${job} ..."
    if ! api --progress-bar --output "${CACHE_DIR}/${name}.tar.zst.part" \
            "${API}/jobs/${job}/artifacts/${dir}${name}.tar.zst"; then
        rm -f "${CACHE_DIR}/${name}.tar.zst.part"
        echo "Could not download the artifact ${dir}${name}.tar.zst of job ${job}" >&2
        exit 1
    fi
    mv "${CACHE_DIR}/${name}.tar.zst.part" "${CACHE_DIR}/${name}.tar.zst"
    echo "Decompressing ${name}.tar.zst ..."
    unzstd -f -q -o "${CACHE_DIR}/${name}.tar.part" "${CACHE_DIR}/${name}.tar.zst"
    mv "${CACHE_DIR}/${name}.tar.part" "${CACHE_DIR}/${name}.tar"
    rm -f "${CACHE_DIR}/${name}.tar.zst"
}

# fetch_file <job id> <artifact path>: download a small artifact file into the
# cache, under its file name.
fetch_file() {
    local job="$1" path="$2"
    local name="${path##*/}"
    if [[ -f "${CACHE_DIR}/${name}" ]]; then
        echo "${name} already downloaded"
        return 0
    fi
    if ! api --output "${CACHE_DIR}/${name}.part" "${API}/jobs/${job}/artifacts/${path}"; then
        rm -f "${CACHE_DIR}/${name}.part"
        echo "Could not download the artifact ${path} of job ${job}" >&2
        exit 1
    fi
    mv "${CACHE_DIR}/${name}.part" "${CACHE_DIR}/${name}"
    echo "Downloaded ${name} from job ${job}"
}

# Fetch the small files first, so a pipeline without them fails fast.
SYSBAKE_FILES=()
for name in sysbake.xattrs sysbake.acl rootfs-boot.acl; do
    fetch_file "${SYSBAKE_JOB_ID}" "install/${name}"
    SYSBAKE_FILES+=("${CACHE_DIR}/${name}")
done
# fetch_symbols: download symbols.tar.zst of the rootfs build job and turn it
# into symbols-by-build-id/<build id>.debug, listed in symbols-by-build-id.list
# (written last, so it marks a complete result).
fetch_symbols() {
    local by_id="${CACHE_DIR}/symbols-by-build-id"
    if [[ -f "${by_id}.list" ]]; then
        echo "Debug symbols already downloaded"
        return
    fi
    if [[ ! -f "${CACHE_DIR}/symbols.tar.zst" ]]; then
        echo "Downloading symbols.tar.zst from job ${SYMBOLS_JOB_ID} ..."
        if ! api --progress-bar --output "${CACHE_DIR}/symbols.tar.zst.part" \
                "${API}/jobs/${SYMBOLS_JOB_ID}/artifacts/image-${ANDROID_VERSION}/symbols.tar.zst"; then
            rm -f "${CACHE_DIR}/symbols.tar.zst.part"
            echo "Could not download the artifact symbols.tar.zst of job ${SYMBOLS_JOB_ID}" >&2
            exit 1
        fi
        mv "${CACHE_DIR}/symbols.tar.zst.part" "${CACHE_DIR}/symbols.tar.zst"
    fi
    echo "Unpacking symbols.tar.zst and sorting it by build id ..."
    rm -rf "${CACHE_DIR}/symbols" "${by_id}"
    mkdir "${CACHE_DIR}/symbols"
    unzstd -c -q "${CACHE_DIR}/symbols.tar.zst" | tar -C "${CACHE_DIR}/symbols" -xf -
    python3 -B "${SYMBOLS_BY_BUILD_ID}" "${CACHE_DIR}/symbols" "${by_id}"
    # The .debug files are hard links (or copies), the tree is not needed anymore.
    rm -rf "${CACHE_DIR}/symbols" "${CACHE_DIR}/symbols.tar.zst"
    (cd "${by_id}" && find . -maxdepth 1 -name '*.debug' -printf '%f\n' | sort) > "${by_id}.list.part"
    mv "${by_id}.list.part" "${by_id}.list"
}

if [[ "${WITH_SYMBOLS}" == true ]]; then
    fetch_symbols
fi
fetch "${COMPAT_TOOL_JOB_ID}" compat_tool
fetch "${ROOTFS_JOB_ID}" rootfs
fetch "${SYSBAKE_JOB_ID}" sysbake install

echo "Copying the tarballs to ${DEVICE}:/home/steamos ..."
REMOTE_ROOTFS="/home/steamos/rootfs-${ANDROID_VERSION}.tar"
rsync -P -e "${SSH[*]}" "${CACHE_DIR}/compat_tool.tar" "${DEVICE}:/home/steamos/compat_tool.tar"
rsync -P -e "${SSH[*]}" "${CACHE_DIR}/rootfs.tar" "${DEVICE}:${REMOTE_ROOTFS}"
REMOTE_SYSBAKE="/home/steamos/sysbake-${ANDROID_VERSION}.tar"
rsync -P -e "${SSH[*]}" "${CACHE_DIR}/sysbake.tar" "${DEVICE}:${REMOTE_SYSBAKE}"

echo "Emptying ${TARGET_DIR} and extracting them into it ..."
"${SSH[@]}" "${DEVICE}" "set -e
    find '${TARGET_DIR}' -mindepth 1 -maxdepth 1 -exec chmod -R u+rwx {} + 2>/dev/null || true
    find '${TARGET_DIR}' -mindepth 1 -maxdepth 1 -exec rm -rf {} + 2>/dev/null || true
    tar -C '${TARGET_DIR}' -xpf /home/steamos/compat_tool.tar
    tar -C '${TARGET_DIR}' -xpf '${REMOTE_ROOTFS}'
    mkdir '${TARGET_DIR}/sysbake'
    tar --xattrs -C '${TARGET_DIR}/sysbake' -xpf '${REMOTE_SYSBAKE}'"

echo "Copying sysbake.xattrs, sysbake.acl and rootfs-boot.acl to ${DEVICE}:${TARGET_DIR} ..."
rsync --chmod=F644 -e "${SSH[*]}" "${SYSBAKE_FILES[@]}" "${DEVICE}:${TARGET_DIR}/"

if [[ "${WITH_SYMBOLS}" == true ]]; then
    REMOTE_DEBUGINFO_CACHE=/home/steamos/.cache/debuginfod_client
    # Which .debug files each Android version's last --symbols deploy put
    # there; kept outside of the cache, which debuginfod clients may clean.
    REMOTE_SYMBOLS_STATE=/home/steamos/.local/share/lepton-deploy
    echo "Removing the debug symbols of the previous deploy from ${DEVICE}:${REMOTE_DEBUGINFO_CACHE} ..."
    "${SSH[@]}" "${DEVICE}" "mkdir -p '${REMOTE_DEBUGINFO_CACHE}' '${REMOTE_SYMBOLS_STATE}'"
    rsync -e "${SSH[*]}" "${CACHE_DIR}/symbols-by-build-id.list" \
        "${DEVICE}:${REMOTE_SYMBOLS_STATE}/symbols-android${ANDROID_VERSION}.list.new"
    "${SSH[@]}" "${DEVICE}" bash -s -- "${REMOTE_DEBUGINFO_CACHE}" "${REMOTE_SYMBOLS_STATE}" "${ANDROID_VERSION}" <<'REMOTE'
set -euo pipefail
CACHE="$1" STATE="$2" VERSION="$3"
OLD="${STATE}/symbols-android${VERSION}.list"
NEW="${OLD}.new"
if [[ -f "${OLD}" ]]; then
    # Keep what this deploy or another Android version's deploy still needs.
    KEEP="$(mktemp)"
    trap 'rm -f "${KEEP}"' EXIT
    for list in "${STATE}"/symbols-android*.list "${NEW}"; do
        [[ "${list}" == "${OLD}" || ! -f "${list}" ]] || cat "${list}"
    done | sort -u > "${KEEP}"
    sort -u "${OLD}" | comm -23 - "${KEEP}" | while read -r name; do
        [[ "${name}" =~ ^[0-9a-f]+\.debug$ ]] && rm -f "${CACHE}/${name}"
    done
fi
mv "${NEW}" "${OLD}"
REMOTE
    echo "Copying the debug symbols to ${DEVICE}:${REMOTE_DEBUGINFO_CACHE} ..."
    rsync -rt --info=progress2 --chmod=F644 -e "${SSH[*]}" \
        "${CACHE_DIR}/symbols-by-build-id/" "${DEVICE}:${REMOTE_DEBUGINFO_CACHE}/"
fi

echo "Done: pipeline ${PIPELINE_ID} (Android ${ANDROID_VERSION}) is in ${DEVICE}:${TARGET_DIR}"
