#!/bin/bash
# Grow an image's root partition and filesystem offline, standing in for the
# first-boot resize that Raspberry Pi OS does in its own initramfs (which the
# VM doesn't use).
#
# Usage: sudo test/vm/grow.sh IMAGE [SIZE]    (SIZE for truncate, default 8G)
# Needs: root (loop device), sfdisk, e2fsprogs. Linux only.

set -euo pipefail

IMAGE="${1:?usage: sudo grow.sh IMAGE [SIZE]}"
SIZE="${2:-8G}"

truncate -s "$SIZE" "$IMAGE"
echo ', +' | sfdisk -q -N 2 --no-reread "$IMAGE"
loop=$(losetup -fP --show "$IMAGE")
trap 'losetup -d "$loop"' EXIT
e2fsck -fy "${loop}p2" >/dev/null || [ $? -le 1 ]
resize2fs "${loop}p2" >/dev/null
echo "Grew $IMAGE to $SIZE"
