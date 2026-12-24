# BirdNET-PiPy Image

A flashable Raspberry Pi OS image for [BirdNET-PiPy](https://github.com/Suncuss/BirdNET-PiPy),
meant to be installable straight from Raspberry Pi Imager.

**Status: pre-release.** Images are on the
[Releases page](https://github.com/Suncuss/BirdNET-PiPy-image/releases). To
flash one, see [Flashing](#flashing).

## How it works

1. **The image arrives installed.** It's Raspberry Pi OS Lite (64-bit) with
   BirdNET-PiPy already installed by the app's own installer: Docker, the
   checkout of `main`, the service, and the app's container images. Nothing
   has to download on first boot.
2. **First boot only re-points it at your account.** The install is made for
   Raspberry Pi OS's placeholder `pi` account (UID 1000). On first boot,
   Raspberry Pi OS renames that account to the user you set in Imager (or in
   the console wizard) and moves its home folder with it. A one-time service,
   `birdnet-pipy-firstboot`, then re-runs the installer from the moved
   checkout, offline:

   ```bash
   install.sh --unattended --user <your user> --skip-build
   ```

   That rewrites what depends on the account name and the hardware (the
   service file, sudoers, swap and GPU memory for this Pi's RAM) and starts
   the app. The setup wizard is up a couple of minutes after first boot.
3. **The installer is the whole contract.** All install logic stays in the
   app repo and is tested there; this repo only runs it, at build time and at
   first boot.
4. **Updates happen in-app**, like any other install. The image only needs
   rebuilding for a new Raspberry Pi OS base, or to keep new installs from
   starting far behind.
5. **Imager needs a manifest to offer its settings.** A file picked with
   "Use custom" gets no customisation step, so the card would boot with no
   user, no Wi-Fi and no SSH. The build also writes
   `<name>.rpi-imager-manifest`, a repository JSON declaring the image as
   Raspberry Pi OS style (`init_format: cloudinit-rpi`, with
   `user_required`). Opened in Imager, it lists BirdNET-PiPy with the same
   steps as Raspberry Pi OS: hostname, user and password, Wi-Fi, SSH,
   timezone.

The image installs Debian security updates by itself every day
(`unattended-upgrades`). Docker, Raspberry Pi's own packages and the app are
not part of that: the app is updated from its web page. It never reboots by
itself.

The image sets Docker to its older `overlay2` storage
(`build/files/etc/docker/daemon.json`). The newer default also keeps a
compressed copy of every layer, which adds about 510 MB to the download and
the card. Switching a flashed station to the newer one hides its Docker images
until they're downloaded again.

Per-station secrets (login, session, media and share-link keys) are created
in `data/` the first time the app runs. The build never runs the app, and
checks `data/` holds nothing but the version file.

## Building

On an arm64 Linux host with KVM (a Pi 5), with the VM kernel from
`test/vm/build-kernel.sh`:

```bash
sudo build/build-image.sh 2026-10-06-raspios-trixie-arm64-lite.img.xz deploy
```

The script grows the base image, boots it in a VM on a build-only systemd
target, runs `install.sh --unattended --user pi` there, and powers off. Then
it resets what that boot left behind, shrinks the root filesystem (the first
boot on a card grows it back) and compresses the image. Raspberry Pi OS's own
first-boot work (cloud-init, the user rename, SSH host keys, the resize) never
runs during the build; the build-only target leaves it for the real first
boot. `deploy/<name>.img.changes.txt` lists every file the build touched
outside the expected bulk, for review.

To test app code that isn't published, bake a local checkout instead. The VM
builds the Docker images from that branch's last commit, so nothing has to be
pushed:

```bash
sudo APP_SOURCE=../BirdNET-PiPy APP_BRANCH=dev IMAGE_NAME=birdnet-pipy-dev \
    build/build-image.sh 2026-10-06-raspios-trixie-arm64-lite.img.xz deploy
```

A station flashed with it will offer an "update" to the released version,
because GitHub doesn't know its commit. Taking it replaces the test code.

## Flashing

Open the manifest in Raspberry Pi Imager 2.x: double-click
`<name>.rpi-imager-manifest`, or App Options → Content Repository → Edit →
Use custom file (or URL), or `rpi-imager --repo <file or url>`. Then pick
the device, choose **BirdNET-PiPy** and fill in the settings.

The manifest's `url` says where Imager reads the image from. By default it is
the image's path on the build machine. To flash a copy elsewhere, regenerate
it (this hashes the image, about a minute):

```bash
build/make-manifest.py deploy/<name>.img.xz --local-dir /Users/you/Downloads  # a copy on the flashing machine
build/make-manifest.py deploy/<name>.img.xz --base-url https://…/     # once it's hosted
```

`IMAGE_BASE_URL=https://…/` on `build-image.sh` does the same at build time.

## Versioning

Images are attached to GitHub Releases here, tagged with the app version
(2 GiB limit per file). `imager/os_list.json` is the list Raspberry Pi Imager
reads, so its image must be downloadable **before** the file is pushed:

1. Build from `main` with the release's URL:
   ```bash
   sudo IMAGE_NAME=birdnet-pipy-X.Y.Z \
     IMAGE_BASE_URL=https://github.com/Suncuss/BirdNET-PiPy-image/releases/download/vX.Y.Z/ \
     build/build-image.sh work/base/<raspios-lite>.img.xz deploy
   ```
2. Run the VM test, then flash a real Pi.
3. Create the release with the `.img.xz`, `.sha256` and manifest.
4. Write the list, then commit and push it:
   ```bash
   build/make-manifest.py deploy/birdnet-pipy-X.Y.Z.img.xz \
     --base-url https://github.com/Suncuss/BirdNET-PiPy-image/releases/download/vX.Y.Z/ \
     --sublist imager/os_list.json
   ```

Keep old releases: Imager may cache the previous list for a while.

Tag image releases **in this repo only**. The Home Assistant add-on finds new
app versions by parsing tag names in the app repo, and a tag like
`image-2026.10` there would read as app version 2026.10.

## Testing

| Layer | What | Where |
|---|---|---|
| 1 | Inspect the built image: files, enabled units, no baked-in secrets | `build/build-image.sh` checks, `*.changes.txt` |
| 2 | Boot the image in a VM with Imager-style first-boot settings | `test/vm/` |
| 3 | Real hardware: Pi 4B and Zero 2W, on spare SD cards | Bench |

### VM test (layer 2)

Runs on an arm64 host with hardware acceleration: KVM on a Pi 5, HVF on Apple
Silicon.

```bash
test/vm/build-kernel.sh                  # once: generic arm64 kernel + initrd
ssh-keygen -t ed25519 -N '' -f vm_key    # throwaway key for the VM
sudo test/vm/grow.sh my.img 8G           # stands in for the first-boot resize
test/vm/seed.sh my.img vm_key.pub        # Imager-style user, SSH key, hostname
test/vm/boot.sh my.img --background      # console log: my.img.console.log
ssh -i vm_key -p 2222 birder@127.0.0.1
# the app's web UI is forwarded to http://127.0.0.1:8080
```

Needs QEMU, mtools, Docker and an `openssl` that supports `passwd -6`.
On macOS: `brew install qemu mtools openssl@3`, with Docker from colima.

What the VM can't show, so real hardware covers it: Pi firmware and
`config.txt`, the first-boot root partition resize (Raspberry Pi OS does it in
its own initramfs, which the VM doesn't use), swap (zram and loop modules
aren't in the VM's initrd), EEPROM updates and audio devices.

Verified on 2026-09-30 with Raspberry Pi OS Lite 2026-09-15 (Trixie) on a Pi 5:
first boot takes about 40 seconds, and the Imager user always gets UID 1000.
Raspberry Pi OS ships a locked placeholder `pi` account at UID 1000 and renames
it to the Imager user (`userconf-pi`), which matches what the app's pre-built
images expect.

## License

[CC BY-NC-SA 4.0](LICENSE), the same as BirdNET-PiPy. Images built here also
contain Raspberry Pi OS, which is under its own licenses.
