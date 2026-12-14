#!/system/bin/sh

APP_ID=$1
# Optional: the app's install directory, if the caller already knows it.
# Saves a slow `pm path` round trip through the package manager.
APP_PATH="$2"

if [[ -z "${APP_PATH}" ]]; then
    APP_PATH="$(pm path ${APP_ID} | sed "s/^package://g" | sed "s/\/base.apk$//g")";
fi

local OBB_INNER_PATH="${APP_PATH}"

# If the obb dir is empty we use the main directory
rmdir "${OBB_INNER_PATH}/obb" || true

if [[ -d "${OBB_INNER_PATH}/obb" ]]; then
    OBB_INNER_PATH="${APP_PATH}/obb"
fi
rm -f /data/media/0/Android/obb/${APP_ID} || true
rmdir /data/media/0/Android/obb/${APP_ID} || true

ln -sv ${OBB_INNER_PATH} /data/media/0/Android/obb/${APP_ID};
