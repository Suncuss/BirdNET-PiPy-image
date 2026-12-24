#!/usr/bin/env python3
"""Write a Raspberry Pi Imager manifest (repository JSON) for a built image.

Imager only offers OS customisation (hostname, user and password, Wi-Fi, SSH,
locale) for images it has metadata for. A file picked with "Use custom" gets
none, so the image would boot with no user and no network. Opening this
manifest in Imager lists the image with that metadata and brings the
customisation steps back: double-click the .rpi-imager-manifest file, or
App Options > Content Repository > Use custom file / URL, or
`rpi-imager --repo FILE_OR_URL`.

Usage: build/make-manifest.py IMAGE.img.xz [--url URL | --base-url URL | --local-dir DIR]
  --url        where the .img.xz will be downloaded from
  --base-url   the same, as a directory (the image's file name is appended)
  --local-dir  the directory the .img.xz will be in on the computer running
               Imager, for a manifest that flashes a local copy
  (default)    the image's own path on this machine
  --sublist    also write the list the official Imager repository reads
               (imager/os_list.json); needs --url or --base-url

Reads IMAGE.img.info (written by build-image.sh) for the app version and the
build date. Schema: https://github.com/raspberrypi/rpi-imager/blob/main/doc/schema-notes.md
"""

import argparse
import datetime
import hashlib
import json
import pathlib
import subprocess
import sys
import urllib.parse

ICON = "https://raw.githubusercontent.com/Suncuss/BirdNET-PiPy-image/main/imager/icon.png"
WEBSITE = "https://github.com/Suncuss/BirdNET-PiPy"

# Imager's device picker, copied from the official repository
# (downloads.raspberrypi.com/os_list_imagingutility_v4.json). Only the 64-bit
# boards the app supports; Zero 2 W shares the Pi 3 tags.
DEVICES = [
    {"name": "Raspberry Pi 5", "tags": ["pi5-64bit", "pi5-32bit"],
     "icon": "https://downloads.raspberrypi.com/imager/icons/RPi_5.png",
     "description": "Raspberry Pi 5, 500 / 500+, and Compute Module 5",
     "matching_type": "exclusive", "capabilities": []},
    {"name": "Raspberry Pi 4", "tags": ["pi4-64bit", "pi4-32bit"], "default": False,
     "icon": "https://downloads.raspberrypi.com/imager/icons/RPi_4.png",
     "description": "Raspberry Pi 4 Model B, 400, and Compute Module 4 / 4S",
     "matching_type": "inclusive", "capabilities": []},
    {"name": "Raspberry Pi 3", "tags": ["pi3-64bit", "pi3-32bit"], "default": False,
     "icon": "https://downloads.raspberrypi.com/imager/icons/RPi_3.png",
     "description": "Raspberry Pi 3 Model A+ / B / B+ and Compute Module 3 / 3+",
     "matching_type": "inclusive", "capabilities": []},
    {"name": "Raspberry Pi Zero 2 W", "tags": ["pi3-64bit", "pi3-32bit"], "default": False,
     "icon": "https://downloads.raspberrypi.com/imager/icons/RPi_Zero_2_W.png",
     "description": "Raspberry Pi Zero 2 W",
     "matching_type": "inclusive", "capabilities": []},
]


def sha256_of(stream):
    h = hashlib.sha256()
    size = 0
    for chunk in iter(lambda: stream.read(1 << 20), b""):
        h.update(chunk)
        size += len(chunk)
    return h.hexdigest(), size


def read_info(path):
    info = {}
    if path.exists():
        for line in path.read_text().splitlines():
            key, sep, value = line.partition("=")
            if sep:
                info[key.strip()] = value.strip()
    return info


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("image", type=pathlib.Path, help="the .img.xz")
    where = ap.add_mutually_exclusive_group()
    where.add_argument("--url")
    where.add_argument("--base-url")
    where.add_argument("--local-dir")
    ap.add_argument("--out", type=pathlib.Path, help="default: next to the image")
    ap.add_argument("--sublist", type=pathlib.Path)
    args = ap.parse_args()
    if args.sublist and not (args.url or args.base_url):
        ap.error("--sublist needs --url or --base-url")

    image = args.image.resolve()
    if not image.name.endswith(".img.xz"):
        sys.exit("expected a .img.xz")
    stem = image.name[: -len(".img.xz")]
    info = read_info(image.with_name(stem + ".img.info"))

    if args.url:
        url = args.url
    elif args.base_url:
        url = args.base_url.rstrip("/") + "/" + urllib.parse.quote(image.name)
    elif args.local_dir:
        url = pathlib.PurePosixPath(args.local_dir, image.name).as_uri()
    else:
        url = image.as_uri()

    with image.open("rb") as f:
        download_sha256, download_size = sha256_of(f)
    xz = subprocess.Popen(["xz", "-dc", "-T0", str(image)], stdout=subprocess.PIPE)
    extract_sha256, extract_size = sha256_of(xz.stdout)
    if xz.wait() != 0:
        sys.exit("xz failed to decompress " + str(image))

    built = info.get("BUILT")
    release_date = (built[:10] if built else
                    datetime.date.fromtimestamp(image.stat().st_mtime).isoformat())
    version = info.get("APP_VERSION")
    app = f"BirdNET-PiPy {version}" if version else "BirdNET-PiPy"
    branch = info.get("APP_BRANCH", "main")
    if branch != "main":
        # A test build carries the last release's version number
        app += f" ({branch} {info.get('APP_COMMIT', '')[:7]})"

    entry = {
        "name": "BirdNET-PiPy",
        "description": f"Raspberry Pi OS Lite (64-bit) with {app} installed. "
                       "Opens the setup wizard on first boot.",
        "icon": ICON,
        "website": WEBSITE,
        "url": url,
        "extract_size": extract_size,
        "extract_sha256": extract_sha256,
        "image_download_size": download_size,
        "image_download_sha256": download_sha256,
        "release_date": release_date,
        # Raspberry Pi OS's own format: Imager writes cloud-init user-data and
        # network-config to the boot partition, as it does for Pi OS itself
        "init_format": "cloudinit-rpi",
        "architecture": "armv8",
        "devices": ["pi5-64bit", "pi4-64bit", "pi3-64bit"],
        # user_required: the first-boot install waits for the user Imager
        # creates; without one, the image needs a keyboard and screen
        "capabilities": ["rpi_connect", "user_required"],
    }
    manifest = {"imager": {"devices": DEVICES}, "os_list": [entry]}

    out = args.out or image.with_name(stem + ".rpi-imager-manifest")
    out.write_text(json.dumps(manifest, indent=2) + "\n")
    print(f"{out}  ({url})")
    if args.sublist:
        # Imager's own list supplies the device picker
        args.sublist.write_text(json.dumps({"os_list": [entry]}, indent=2) + "\n")
        print(args.sublist)


if __name__ == "__main__":
    main()
