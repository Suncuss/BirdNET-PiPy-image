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

log "Waiting for the network..."
for _ in $(seq 60); do
    curl -fsS --max-time 5 -o /dev/null https://github.com && break
    sleep 5
done

# Debian security updates (settings: files/etc/apt/apt.conf.d/20auto-upgrades)
apt-get update || finish "failed: apt-get update"
DEBIAN_FRONTEND=noninteractive apt-get install -y \
    -o Dpkg::Options::=--force-confold unattended-upgrades \
    || finish "failed: unattended-upgrades"

APP=/home/pi/BirdNET-PiPy
log "Installing BirdNET-PiPy ($APP_BRANCH) for pi"
if [ -d "$APP/.git" ]; then
    # build-image.sh baked a local checkout (APP_SOURCE): the installer builds
    # the Docker images here, since a test branch has no published ones
    bash "$APP/install.sh" --unattended --user pi --branch "$APP_BRANCH" \
        || finish "failed: install.sh"
    want="Application built successfully"
    # Drop the build cache; the images themselves stay
    docker builder prune -af
    docker image prune -f
    rm -rf /home/pi/.docker
else
    curl -fsSL "https://raw.githubusercontent.com/Suncuss/BirdNET-PiPy/$APP_BRANCH/install.sh" \
        | bash -s -- --unattended --user pi --branch "$APP_BRANCH" \
        || finish "failed: install.sh"
    # Published code gets published images, never a local build: one built in
    # this VM would work, but a failed pull means the release isn't ready
    want="Images pulled successfully"
fi
docker images

# files/etc/docker/daemon.json: the newer containerd store also keeps every
# layer compressed, ~510MB more to download
driver=$(docker info -f '{{.Driver}}')
[ "$driver" = overlay2 ] || finish "failed: Docker uses $driver, not overlay2"

if ! grep -qE "$want" /var/log/birdnet-pipy-install.log; then
    finish "failed: no Docker images ($want)"
fi

# First boot re-enables it once the service file names the real user
systemctl disable birdnet-pipy.service
systemctl stop docker.service docker.socket containerd.service

commit=$(git -c safe.directory="*" -C "$APP" rev-parse HEAD)
finish "ok $APP_BRANCH $commit"
