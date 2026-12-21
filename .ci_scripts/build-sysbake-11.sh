#!/bin/bash

set -euo pipefail

OWD=$(pwd)

WORKDIR="/home/steamos/.local/share/Steam/steamapps/lepton"
mkdir -p "${WORKDIR}"

pushd "${WORKDIR}"

sudo tee /etc/containers/containers.conf >/dev/null <<'EOF'
[engine]
cgroup_manager = "cgroupfs"
EOF

tar -xpf "${OWD}"/compat_tool.tar.zst
stat -c '%a %A %u:%g %n' \
  images/rootfs_overlay/system/etc/init/binder.rc

tar --version
id
umask
findmnt -T images/rootfs_overlay/system/etc/init/binder.rc


tar -xpf "${OWD}"/rootfs.tar.zst

stat -c '%a %A %u:%g %n' \
  images/rootfs_overlay/system/etc/init/binder.rc

tar --version
id
umask
findmnt -T images/rootfs_overlay/system/etc/init/binder.rc

export XDG_RUNTIME_DIR=/run/user/$(id -u)
mkdir -p $XDG_RUNTIME_DIR
chmod 700 $XDG_RUNTIME_DIR

weston --socket=gamescope-0 --backend=headless --renderer=pixman &

sleep 5

podman system reset --force

sudo touch "${OWD}/sysbake-dmesg.txt"
sudo touch "${OWD}/sysbake-logcat.txt"
sudo touch "${OWD}/lepton-sysbake-trace.txt"
sudo touch "${OWD}/lepton-logcat-trace.txt"
sudo chown steamos:steamos "${OWD}/sysbake-dmesg.txt"
sudo chown steamos:steamos "${OWD}/sysbake-logcat.txt"
sudo chown steamos:steamos "${OWD}/lepton-sysbake-trace.txt"
sudo chown steamos:steamos "${OWD}/lepton-logcat-trace.txt"

sudo mkdir -p /home/steamos/.steam
sudo touch /home/steamos/.steam/steam.pipe
sudo chown steamos:steamos -R /home/steamos/.steam

sudo mount -t tracefs tracefs /sys/kernel/tracing
sudo chown -R steamos:steamos /sys/kernel/tracing

# Makes it easier to figure out if something is wrong on gitlab ci:
(
    sudo dmesg -w > "${OWD}/sysbake-dmesg.txt"
) &
(
while true; do
    sleep 1
    exec {xtrace_fd_logcat}> "${OWD}/lepton-logcat-trace.txt"
    export BASH_XTRACEFD="${xtrace_fd_logcat}"
    export PS4='+ pid=$$ tid=? '
    LEPTON_DEBUG=true ./lepton logcat sysbake > "${OWD}/sysbake-logcat.txt" || true
done) &

(
    while ! pidof init; do
        echo "Waiting for lepton rootfs init";
    done
    sudo strace -fF -p $(pgrep init | head -n1) -s 4096 -o "${OWD}/lepton-sysbake-strace.txt"
) &

sudo chmod 777 /dev/kmsg
sudo chown steamos:steamos /dev/kmsg

exec {xtrace_fd}> "${OWD}/lepton-sysbake-trace.txt"
export BASH_XTRACEFD="${xtrace_fd}"
stat -c '%a %A %u:%g %n' \
  images/rootfs_overlay/system/etc/init/binder.rc

tar --version
id
umask
findmnt -T images/rootfs_overlay/system/etc/init/binder.rc

LEPTON_ALLOW_KMSG=true LEPTON_FORCE_SOFTWARE=true LEPTON_DEBUG=true timeout 120s ./lepton sysbake

"${OWD}"/.ci_scripts/check-sysbake.sh "${WORKDIR}/sysbake"

stat -c '%a %A %u:%g %n' \
  images/rootfs_overlay/system/etc/init/binder.rc

tar --version
id
umask
findmnt -T images/rootfs_overlay/system/etc/init/binder.rc

# fuse-overlayfs doesn't like this directory:
rm -rf "${WORKDIR}/sysbake/ssh"
sudo mkdir -p "${OWD}"/install
sudo chown steamos:steamos -R "${OWD}"/install
cp -ra "${WORKDIR}"/sysbake "${OWD}"/install

tar --xattrs --zstd -cf "${OWD}"/install/sysbake.tar.zst -C "${WORKDIR}"/sysbake .

pushd "${WORKDIR}"
# Delete (broken) directory symlinks to avoid issues with getfacl
find . -type l ! -exec test -e {} \; -delete
getfattr -R -d -m '-' sysbake > "${OWD}"/install/sysbake.xattrs
"${OWD}"/.ci_scripts/save-boot-permissions.sh "${WORKDIR}" "${OWD}"/install
popd

popd

