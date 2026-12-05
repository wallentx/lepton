# Sourced by every script in buildscripts/: finds the repository, the image being
# built and that image's settings (image.conf).
#
# The image is selected with IMAGE_DIR, either absolute or relative to the current
# directory or the repository root, e.g. IMAGE_DIR=image-14. The image-*/do_build.sh
# wrappers and container.sh set it; GitLab CI sets it in the job variables.

BUILDSCRIPTS_DIR="$( cd -- "$( dirname -- "${BASH_SOURCE[0]}" )" &> /dev/null && pwd )"
REPO_ROOT="$(dirname "${BUILDSCRIPTS_DIR}")"

if [[ -z "${IMAGE_DIR:-}" ]]; then
    echo "IMAGE_DIR is not set, e.g. IMAGE_DIR=image-14 $0" >&2
    exit 1
elif [[ -d "${IMAGE_DIR}" ]]; then
    IMAGE_DIR="$(cd -- "${IMAGE_DIR}" && pwd)"
elif [[ -d "${REPO_ROOT}/${IMAGE_DIR}" ]]; then
    IMAGE_DIR="$(cd -- "${REPO_ROOT}/${IMAGE_DIR}" && pwd)"
else
    echo "IMAGE_DIR ${IMAGE_DIR} does not exist" >&2
    exit 1
fi
export IMAGE_DIR
IMAGE_NAME="$(basename "${IMAGE_DIR}")"
# Generated per-image state (baked .bashrc, ssh-agent setup), gitignored
STATE_DIR="${IMAGE_DIR}/.buildstate"
BUILDER_IMAGE="lepton-builder-${IMAGE_NAME}"

if [[ ! -f "${IMAGE_DIR}/image.conf" ]]; then
    echo "${IMAGE_DIR}/image.conf not found" >&2
    exit 1
fi
source "${IMAGE_DIR}/image.conf"

require_container()
{
    if [ ! -f /run/.containerenv ] && [ ! -f /.dockerenv ]; then
        echo "You must run me inside podman or docker! I do things to git config --global and such, you REALLY don't want me touching your stuff."
        exit 1
    fi
}
