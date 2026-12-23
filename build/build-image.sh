#!/bin/bash
# Build a ready-to-use BirdNET-PiPy image from Raspberry Pi OS Lite (64-bit).
#
# The app is installed for real, by its own installer, inside a KVM VM that
# boots the image under construction (test/vm/). The VM boots a dedicated
# systemd target instead of the normal boot, so Raspberry Pi OS's first-boot
# work (cloud-init, the user rename, SSH host keys, the partition resize) is
# left for the user's first boot. That boot then runs birdnet-pipy-firstboot,
# which re-points the install at the user chosen in Imager.
#
# Usage: sudo build/build-image.sh BASE.img.xz [OUT_DIR]
# Env:   APP_BRANCH (main)
#        APP_SOURCE (a local app checkout: bake APP_BRANCH's last commit from
#        there and build its Docker images in the VM, for testing code that
#        isn't published. Unset: install from GitHub with published images)
#        GROW_MB (6144, or 12288 with APP_SOURCE: room for the install,
#        trimmed after)
#        HEADROOM_MB (256: free space left in the shrunk filesystem)
#        IMAGE_NAME (birdnet-pipy-YYYY-MM-DD)
#        IMAGE_BASE_URL (where the .img.xz will be published, for the Imager
#        manifest; unset: the manifest points at the local file)
#        KERNEL_DIR, VM_CPUS, VM_MEMORY (see test/vm/boot.sh)
# Needs: root, an arm64 host with KVM (Pi 5), qemu, e2fsprogs, sfdisk, xz,
#        and test/vm/build-kernel.sh run once.

set -euo pipefail

BASE="${1:?usage: sudo build/build-image.sh BASE.img.xz [OUT_DIR]}"
OUT="${2:-deploy}"
APP_BRANCH="${APP_BRANCH:-main}"
APP_SOURCE="${APP_SOURCE:-}"
if [ -n "$APP_SOURCE" ]; then
    APP_SOURCE="$(cd "$APP_SOURCE" && pwd)"
    # Building the images needs space for the build cache, and RAM for npm
    GROW_MB="${GROW_MB:-12288}"
    export VM_MEMORY="${VM_MEMORY:-3072}"
fi
GROW_MB="${GROW_MB:-6144}"
HEADROOM_MB="${HEADROOM_MB:-256}"

HERE="$(cd "$(dirname "$0")" && pwd)"
REPO="$(dirname "$HERE")"
export KERNEL_DIR="${KERNEL_DIR:-$REPO/test/vm/.cache/kernel}"
export VM_CPUS="${VM_CPUS:-4}"

[ "$(id -u)" -eq 0 ] || { echo "Run as root (sudo)" >&2; exit 1; }
[ -f "$KERNEL_DIR/vmlinuz" ] || { echo "No VM kernel; run test/vm/build-kernel.sh first" >&2; exit 1; }

log() { echo "==> $*"; }

mkdir -p "$OUT"
NAME="${IMAGE_NAME:-birdnet-pipy-$(date +%Y-%m-%d)}"
IMG="$OUT/$NAME.img"
WORK="$(mktemp -d)"
MNT="$WORK/mnt"
mkdir -p "$MNT"
LOOP=""

detach() {
    mountpoint -q "$MNT/boot/firmware" && umount "$MNT/boot/firmware"
    mountpoint -q "$MNT" && umount "$MNT"
    [ -n "$LOOP" ] && losetup -d "$LOOP"
    LOOP=""
}
cleanup() {
    detach || true
    rm -rf "$WORK"
    [ -n "${SUDO_USER:-}" ] && chown -R "$SUDO_USER:" "$OUT"
}
trap cleanup EXIT

attach() {
    LOOP=$(losetup -fP --show "$IMG")
    mount "${LOOP}p2" "$MNT"
    mount "${LOOP}p1" "$MNT/boot/firmware"
}

# --- 1. Base image, grown so the install fits -------------------------------
log "Unpacking $BASE"
xz -dc "$BASE" > "$IMG"
truncate -s "+${GROW_MB}M" "$IMG"
echo ', +' | sfdisk -q -N 2 --no-reread "$IMG"
LOOP=$(losetup -fP --show "$IMG")
e2fsck -fy "${LOOP}p2" >/dev/null || [ $? -le 1 ]
resize2fs "${LOOP}p2" >/dev/null
losetup -d "$LOOP"; LOOP=""

# --- 2. Add the first-boot service and the build-only units -----------------
attach
grep -qw resize "$MNT/boot/firmware/cmdline.txt" || { echo "Base image has no first-boot resize flag" >&2; exit 1; }

# gpu_mem only takes effect at boot, so if the installer adds it during the
# first boot, a Zero 2W runs its whole first session ~48MB short. The installer
# skips a config.txt that has any gpu_mem line, so cover the Pi 3 family here
# too. The comment is the installer's marker: uninstall.sh removes it and the
# line after it. It also strips a trailing [all], so end on a comment: settings
# added later must not land in [pi3].
{
    for board in pi02 pi3; do
        printf '\n[%s]\n' "$board"
        echo "# BirdNET-PiPy: headless low-RAM device, reclaim GPU memory for the OS"
        echo "gpu_mem=16"
    done
    printf '\n[all]\n# Settings below apply to every board\n'
} >> "$MNT/boot/firmware/config.txt"

cp -a "$MNT/etc/machine-id" "$WORK/machine-id"
cp -a "$MNT/etc/resolv.conf" "$WORK/resolv.conf"
[ ! -e "$MNT/var/swap" ] || touch "$WORK/had-var-swap"

cp -r --preserve=mode "$HERE/files/." "$MNT/"
ln -sf ../birdnet-pipy-firstboot.service \
    "$MNT/etc/systemd/system/multi-user.target.wants/birdnet-pipy-firstboot.service"

install -m 644 "$HERE/vm/birdnet-image-build.target" "$HERE/vm/birdnet-image-build.service" \
    "$MNT/etc/systemd/system/"
install -d "$MNT/usr/local/lib/birdnet-image-build" "$MNT/var/lib/birdnet-image-build"
install -m 755 "$HERE/vm/build.sh" "$MNT/usr/local/lib/birdnet-image-build/build.sh"
echo "APP_BRANCH=$APP_BRANCH" > "$MNT/usr/local/lib/birdnet-image-build/env"

if [ -n "$APP_SOURCE" ]; then
    log "Baking $APP_BRANCH from $APP_SOURCE"
    checkout="$MNT/home/pi/BirdNET-PiPy"
    # Committed code only, as a shallow clone like the installer's own.
    # origin is the public repo, so in-app updates work as usual.
    git clone -q --depth 1 -b "$APP_BRANCH" "file://$APP_SOURCE" "$checkout"
    git -C "$checkout" remote set-url origin https://github.com/Suncuss/BirdNET-PiPy.git
    chown -R 1000:1000 "$checkout"
fi

# A machine-id for the build boot only: an "uninitialized" one would make
# that boot systemd's first boot (presets, ConditionFirstBoot units)
tr -d - < /proc/sys/kernel/random/uuid > "$MNT/etc/machine-id"

touch "$WORK/stamp"
sleep 1
detach

# --- 3. Install the app in the VM ------------------------------------------
log "Booting the build VM (console: $IMG.console.log)"
EXTRA_APPEND="systemd.unit=birdnet-image-build.target" \
    timeout 3h "$REPO/test/vm/boot.sh" "$IMG" --batch

attach
result=$(cat "$MNT/var/lib/birdnet-image-build/result" 2>/dev/null || echo "failed: no result (VM crashed or timed out)")
log "Build result: $result"
if [[ "$result" != ok* ]]; then
    tail -40 "$IMG.console.log" >&2
    exit 1
fi
read -r _ app_branch app_commit <<< "$result"

# --- 4. Reset everything the build boot left behind -------------------------
log "Cleaning up"
rm -f "$MNT/etc/systemd/system/birdnet-image-build."{target,service}
rm -rf "$MNT/usr/local/lib/birdnet-image-build" "$MNT/var/lib/birdnet-image-build"
cp -a "$WORK/machine-id" "$MNT/etc/machine-id"
cp -a "$WORK/resolv.conf" "$MNT/etc/resolv.conf"
rm -f "$MNT"/etc/ssh/ssh_host_*
rm -f "$MNT/var/lib/systemd/credential.secret" "$MNT/var/lib/systemd/random-seed"
rm -f "$MNT"/var/lib/systemd/timers/stamp-*
# Raspberry Pi OS creates its swap file at boot, sized for the board it's on
[ -e "$WORK/had-var-swap" ] || rm -f "$MNT/var/swap"
rm -rf "$MNT"/var/log/journal/*
rm -f "$MNT"/var/cache/apt/*.bin "$MNT"/var/cache/apt/archives/*.deb
# ~28MB of the download; the next apt update fetches them again
rm -rf "$MNT"/var/lib/apt/lists/*
rm -rf "$MNT"/var/lib/NetworkManager/*
mv "$MNT/var/log/birdnet-pipy-install.log" "$MNT/var/log/birdnet-pipy-image-build.log"

# Per-station secrets (auth, session, media and share keys) are created in
# data/ when the app first runs, so the build must never have run it
APP="$MNT/home/pi/BirdNET-PiPy"
unexpected=$(cd "$APP/data" && find . -type f ! -path ./version.json ! -path './flags/*')
if [ -n "$unexpected" ]; then
    echo "data/ holds files the app only writes when it runs:" >&2
    echo "$unexpected" >&2
    exit 1
fi

app_version=$(sed -n 's/.*"version": *"\([^"]*\)".*/\1/p' "$APP/data/version.json")
cat > "$MNT/etc/birdnet-pipy-image" <<EOF
IMAGE=$NAME
BASE_IMAGE=$(basename "$BASE")
APP_BRANCH=$app_branch
APP_COMMIT=$app_commit
APP_VERSION=$app_version
BUILT=$(date -Is)
EOF
cp "$MNT/etc/birdnet-pipy-image" "$IMG.info"

# Everything else the build touched, for review: the expected bulk (packages,
# Docker storage, the checkout) is filtered out
find "$MNT" -xdev -newer "$WORK/stamp" \( -type f -o -type l \) -printf '/%P\n' \
    | grep -vE '^/(usr|var/lib/(docker|containerd|dpkg|apt)|var/cache|home/pi/BirdNET-PiPy)/' \
    | sort > "$IMG.changes.txt"
log "Other files the build changed: $IMG.changes.txt ($(wc -l < "$IMG.changes.txt") paths)"

# Zero the freed blocks (deleted packages, swap) so they compress away
fstrim "$MNT" >/dev/null 2>&1 || true

# --- 5. Shrink to the used size; the first boot grows it to the card --------
detach
LOOP=$(losetup -fP --show "$IMG")
e2fsck -fy "${LOOP}p2" >/dev/null || [ $? -le 1 ]
resize2fs -M "${LOOP}p2" >/dev/null
block_size=$(dumpe2fs -h "${LOOP}p2" 2>/dev/null | awk -F: '/^Block size/ {print $2+0}')
blocks=$(dumpe2fs -h "${LOOP}p2" 2>/dev/null | awk -F: '/^Block count/ {print $2+0}')
fs_bytes=$(( blocks * block_size + HEADROOM_MB * 1024 * 1024 ))
resize2fs "${LOOP}p2" "$(( fs_bytes / 1024 ))K" >/dev/null
losetup -d "$LOOP"; LOOP=""

start=$(sfdisk -d "$IMG" | awk -F'[=,]' '/img2/ {gsub(/ /,"",$2); print $2}')
sectors=$(( (fs_bytes + 511) / 512 ))
sectors=$(( (sectors + 2047) / 2048 * 2048 ))    # whole MiB
echo "$start, $sectors" | sfdisk -q -N 2 --no-reread "$IMG"
truncate -s $(( (start + sectors) * 512 )) "$IMG"

# --- 6. Compress -------------------------------------------------------------
log "Compressing"
xz -T0 -6 -f -k "$IMG"
(cd "$OUT" && sha256sum "$NAME.img.xz" > "$NAME.img.xz.sha256")

# The Imager manifest: what brings back Imager's customisation steps (user,
# Wi-Fi, SSH). IMAGE_BASE_URL is where the .img.xz will be downloaded from;
# without it the manifest points at the local file.
log "Writing the Imager manifest"
"$HERE/make-manifest.py" "$IMG.xz" ${IMAGE_BASE_URL:+--base-url "$IMAGE_BASE_URL"}

log "Done: $OUT/$NAME.img.xz ($(du -h "$OUT/$NAME.img.xz" | cut -f1); $(du -h --apparent-size "$IMG" | cut -f1) unpacked)"
log "App: $app_branch $app_commit"
