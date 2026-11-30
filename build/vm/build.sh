#!/bin/bash
# Runs inside the build VM: installs BirdNET-PiPy for the placeholder `pi`
# account with the app's own installer, then powers off. The host reads the
# result from /var/lib/birdnet-image-build/result.

set -uo pipefail

# shellcheck source=/dev/null
. /usr/local/lib/birdnet-image-build/env      # APP_BRANCH
RESULT=/var/lib/birdnet-image-build/result
log() { echo "[image-build] $*"; }

finish() {
    echo "$1" > "$RESULT"
    sync
    systemctl poweroff --no-block
    exit 0
}

# TEMPORARY until the app's install.sh fix (BirdNET-PiPy 539b91b on dev) ships on main:
# git refuses root access to the user-owned checkout without sudo's SUDO_UID
export GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=safe.directory GIT_CONFIG_VALUE_0="/home/pi/BirdNET-PiPy"

log "Waiting for the network..."
for _ in $(seq 60); do
    curl -fsS --max-time 5 -o /dev/null https://github.com && break
    sleep 5
done

log "Installing BirdNET-PiPy ($APP_BRANCH) for pi"
if ! curl -fsSL "https://raw.githubusercontent.com/Suncuss/BirdNET-PiPy/$APP_BRANCH/install.sh" \
        | bash -s -- --unattended --user pi --branch "$APP_BRANCH"; then
    finish "failed: install.sh"
fi

# Pre-built images, never a local build: an image built in this VM would
# work, but a failed pull means the release isn't ready to bake
if ! grep -q "Images pulled successfully" /var/log/birdnet-pipy-install.log; then
    finish "failed: images were not pulled from the registry"
fi

# First boot re-enables it once the service file names the real user
systemctl disable birdnet-pipy.service
systemctl stop docker.service docker.socket containerd.service

commit=$(git -c safe.directory="*" -C /home/pi/BirdNET-PiPy rev-parse HEAD)
finish "ok $APP_BRANCH $commit"
