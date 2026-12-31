# openmediavault-usbshare

A plugin for openmediavault 8 that works like the USB shares of a Synology NAS: plug in a USB stick, disk or
memory card and it appears as a folder in the shared folder `usbshare`, ready for SMB, NFS and containers.

- The same device always gets the same folder: `usb1`, `usb2`, ... or its label.
- Eject in the web interface unmounts it safely; a hard disk spins down. Mount brings it back without unplugging.
- Each device can be hidden from the network or passed to a Docker or Podman container.
- Removing the plugin leaves the system as it was.

![Devices](docs/images/devices.jpg)

Requires openmediavault 8.8 or later. License GPL-3+.

## Install

On openmediavault, over SSH as root, add the repository once:

```
wget -qO /etc/apt/keyrings/omv-usbshare.gpg https://proilyxa.github.io/omv-usbshare/omv-usbshare.gpg
cat >/etc/apt/sources.list.d/omv-usbshare.sources <<EOF
Types: deb
URIs: https://proilyxa.github.io/omv-usbshare
Suites: stable
Components: main
Signed-By: /etc/apt/keyrings/omv-usbshare.gpg
EOF
apt-get update
```

Then install `openmediavault-usbshare` in System -> Plugins. Updates appear there too.

Or download the `.deb` from [Releases](https://github.com/proilyxa/omv-usbshare/releases) and run
`apt install ./openmediavault-usbshare_<version>_all.deb`.

## Use

Storage -> USB Share -> Devices lists what is plugged in. Each device is mounted at `/srv/usbshare/<name>`.

**Network.** Create an SMB and/or NFS share on the shared folder `usbshare` once (Services -> SMB/CIFS or NFS ->
Shares). Devices then come and go inside it. To hide a device, uncheck "Visible on the network" in Edit.

**Containers.** In Edit, turn on "Keep folder when unplugged" and bind the folder with `rslave`:

![Edit](docs/images/edit.jpg)

```yaml
volumes:
  - /srv/usbshare/usb1:/data:rslave
```

While the device is away the folder stays empty and read-only, so nothing is written to the system disk.
Containers without `rslave` are restarted when the device comes and goes.

A container that binds all of `/srv/usbshare` or `/srv/usbshare-net` without `rslave` (the File Browser plugin on
the shared folder `usbshare`) sees a device plugged in later as an empty folder. Bind it with `rslave`, restart it
yourself, or turn on "Restart containers without rslave" in Settings: it then restarts them when a device is
mounted, which cuts off a write in progress in them.

**Eject** before pulling a device out (a hard disk spins down); if a file is still open, Eject refuses.
**Unmount** keeps the device connected and left alone instead, to add it in File Systems, wipe or format it in
Disks, or check it (`e2fsck`, `ntfsfix`). **Mount** brings back an ejected or unmounted device that is still
plugged in. A USB Backup job needs neither: creating the job releases the device by itself.

**Automatic mounting** is on for every new device. To mount a device only when you press Mount, uncheck
"Mount automatically" in Edit.

FAT, exFAT, NTFS and ext4 are mounted by default; other file systems with "Other file systems" in Settings.

**USB Backup.** A device used by a USB Backup job is left to that job. Creating the job releases the device,
deleting it brings the device back.

## Limitations

- An exact copy of a device (cloned with `dd`) gets the original's folder if the original is not plugged in.
- Changing permissions recursively on the shared folder `usbshare` also changes files on ext4 devices.
- macOS: use SMB; unmounting the NFS share on macOS can hang.
- APFS, LUKS and LVM are not supported.

More: [how it works, limits and tests](docs/details.md).

## Build

`dpkg-buildpackage -us -uc -b -d` on Debian 13 or openmediavault 8 with `debhelper`. Release check on a test
machine: `tests/cycle.sh` (see [details](docs/details.md#test-machine)). GitHub Actions builds every
push; a tag `v<version>` publishes a release and updates the apt repository.
