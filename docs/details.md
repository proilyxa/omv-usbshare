# openmediavault-usbshare: details

How the plugin works inside, what it changes, its limits and what was tested. Installation and everyday use: [README](../README.md).

An openmediavault 8 plugin: every USB stick or USB disk that is plugged in shows up at once as a folder of one
permanent shared folder, `usbshare`, like `usbshare1` on a Synology NAS. The folder name is pinned to the device
(`usb1`, `usb2`, ... or its label): the same stick always gets the same folder. A device can be bound into a
Docker or Podman container, hidden from the network, ejected (a hard disk spins down) and attached again without
touching it.

Plugging and unplugging never reconfigures Samba or NFS: the shared folder and its shares stay, only their content
changes. Reconfiguring the services on every plug is why the openmediavault developer declined automounting in the
core ([issue #1913](https://github.com/openmediavault/openmediavault/issues/1913)).

License GPL-3+. Requires openmediavault 8.8 or later.

## How it works

```
plugged in  - udev (90-openmediavault-usbshare.rules, driver usb-storage or uas)
              + openmediavault-usbshare@sdb1.service
                 + omv-usbshare mount sdb1 -> /srv/usbshare/usb1              (server, containers)
                                           -> bind to /srv/usbshare-net/usb1   (shared folder usbshare: SMB, NFS)
              (not with "Mount automatically" off: only with Mount)
pulled out  - the unit stops -> unmount; ExecStopPost removes what an interrupted mount left
Eject       - unmount every partition of the disk (all or nothing), spin a hard disk down, detach the disk
Unmount     - unmount all partitions of the disk (all or nothing), keep it connected and leave it alone
Mount       - a disk ejected or unmounted but still plugged in: reconnect the USB device (or rescan its SCSI host)
card        - the kernel polls the card reader (2 s) - udev change - openmediavault-usbshare-media@sdb.service
              + unmount the card taken out or replaced, read the partition table again, mount the new card
```

- Directories:
  - `/srv/usbshare/<name>`: every mounted volume; the path for the server and containers.
  - `/srv/usbshare-net/<name>`: only the volumes visible on the network; this is the shared folder `usbshare`.
- Every partition gets its own folder. Eject on any partition detaches the whole disk.
- Mounting:
  - always `nosuid,nodev,noexec,noatime`;
  - FAT, exFAT and NTFS (kernel driver `ntfs3`, or the new `ntfs` in kernels without it, such as Debian's 7.2 and later) are owned by root and the group `users` (gid 100, the group of openmediavault users), modes `775`/`664`;
  - ext4 is mounted as it is, with `errors=remount-ro`; its files keep their own permissions: if the root of the device belongs to root with mode 755, nobody can write to it over the network;
  - NTFS after an unsafe removal and file systems with errors are mounted read-only (as Synology does: repair them on Windows).
- Left alone:
  - the EFI system partition;
  - file systems openmediavault already uses: File Systems and USB Backup jobs (a job's device is left to the job, which mounts it itself; creating or deleting a job or a file system runs `scan`, which releases or takes back the device);
  - file systems mounted somewhere else.
- Names are kept in `/var/lib/openmediavault-usbshare/devices.json`.
  - The key is the file system type, UUID and size.
  - A new file system gets the first free `usbN` or its label.
  - Labels are converted to UTF-8, a name has at most 64 characters.
  - A broken registry is kept as `devices.json.broken-*` and logged.

## Security

- **The roots are immutable.** `/srv/usbshare` and `/srv/usbshare-net` belong to root, mode 755, immutable flag. Nobody can create a file, folder or symlink in them, not even root in a container: Docker has no `CAP_LINUX_IMMUTABLE` by default. The plugin clears the flag for a moment under a lock and refuses anything there that is not a real directory owned by root. Planting a symlink to make root mount a device into, say, `/etc/cron.d` does not work (tested). A container bound to the folder of an absent device does not start instead of writing to the system disk.
- **Deleting the shared folder `usbshare` is refused.** Deleting it "with content" would run `rm -r` through the bind mounts and erase the data on the devices. Removing the plugin removes the folder.
- **Rare file systems only on request.** ext2, ext3, btrfs, xfs, f2fs, HFS+, UDF and ISO 9660 are mounted only with "Other file systems": their kernel drivers are not made for crafted images.
- **RPC.** Every method is for administrators only; parameters are checked against a schema and escaped before they reach a shell.
- **Eject** refuses a disk that something other than the plugin uses: a foreign mount, LVM, md, dm-crypt, swap.
- **Eject and Unmount** go on only when the kernel has let go of the disk: a volume hidden from the network with a file open is in no mount table any more, but still written to until the file is closed. They wait up to 30 seconds, then refuse.
- **One operation at a time:** Eject, Unmount, renaming, showing and hiding, and the scan for devices wait for each other (a lock), so a scan does not mount a device that is just being ejected.

## Network visibility

Every volume has a "Visible on the network" checkbox (Edit, column "Network"), on by default. A hidden volume is not in the
shared folder at all; on the server (`/srv/usbshare`, containers) it stays.

- **SMB.** Folders with the same name on other devices are not affected. The content of a hidden volume is gone at once, also for clients already connected.
  - The SMB share of `usbshare` gets `kernel oplocks = yes` (`/srv/salt/omv/deploy/samba/25usbshare.sls` adds it to its section of `smb.conf`). Volumes come and go outside Samba, and by default Samba 4.24 grants SMB3 directory leases: with them Windows kept listing an ejected device until it reconnected. With kernel oplocks there are no directory leases, and a client's file cache is also broken by changes from containers and NFS.
  - A client still refreshes the listing by its own cache: Windows within 10 seconds, macOS after about 30 seconds.
- **NFS.**
  - openmediavault exports a shared folder through a bind mount at `/export/<name>`. Nested file systems without an `fsid` of their own show up on the client as `Stale file handle`. So the plugin maintains `/etc/exports.d/openmediavault-usbshare.exports`: a line for every visible volume in every NFS share of `usbshare`, with the clients and options of that share and a stable `fsid`. `/etc/exports` stays openmediavault's. The path unit `openmediavault-usbshare-nfs.path` rewrites the file whenever openmediavault rewrites `/etc/exports`.
  - Hiding, ejecting and plugging in are visible to the client at once.
  - The plugin makes openmediavault's bind at `/export/<name>` private: otherwise the copies of the volumes below `/export` would come back into `/srv/usbshare-net` on top of its binds through the shared mount group.
  - The kernel cannot export exFAT over NFS: such volumes do not appear in NFS.
  - FAT, exFAT and NTFS belong to root:users, so with `root_squash` a client needs a user of group 100 to write (or `all_squash,anongid=100` in the share options).

## A device in a container (Docker, Podman)

One specific device: in Devices, turn on "Keep folder when unplugged" (Edit) and bind its folder with `rslave`:

```yaml
volumes:
  - /srv/usbshare/usb1:/data:rslave
```

- **While the device is away**, the folder stays empty and protected (mode `000`, immutable).
- **Pulled out:** a container started while the device was away (`rslave`) loses it by itself. One started while it was plugged in still holds it (its bind is the device itself), and so does one without `rslave`: those Docker and rootful Podman containers are restarted in the background.
- **Plugged in:** containers with `rslave` see it by themselves, the others are restarted.

All devices at once: `- /srv/usbshare:/usb:rslave`, inside `/usb/usb1`, ... No restarts needed.

A container that binds all of `/srv/usbshare` or `/srv/usbshare-net` without `rslave` (Docker's default; the
File Browser plugin binds its shared folder this way) sees a device mounted after it started as an empty folder.
With "Restart containers without rslave" (Settings, off by default) such containers are restarted when a device
is mounted, and when a kept folder's device goes away; a restart cuts off a write in progress in them, also to
another device. Off, they are left alone: restart them yourself or bind with `rslave`. A device removed from the
network view disappears from them anyway (its folder is deleted, the kernel detaches the mount everywhere), so
File Browser never keeps an ejected device. Several devices at once (boot, a dock) restart a container once. A container run by a systemd unit (Podman quadlet, File Browser)
is restarted through the unit: `podman restart` would stop it for good. Binds of `/srv` or `/` are left alone
(monitoring containers bind them).

Eject waits up to 30 seconds until no mount namespace has a file system of the disk (containers being restarted
release it); if something still holds it, nothing is detached, everything is mounted again and the holder is named.

Without "Keep folder when unplugged" the folder of an absent device disappears, and a container bound to it does not start
(the engine cannot create it in the immutable root). This protects the system disk.

## Eject, Unmount and Mount

- **All or nothing.** If a partition is in use (on the server or over the network), Eject refuses and the partitions already unmounted are mounted again.
- **A hard disk spins down.**
  1. The plugin flushes the cache, sends ATA STANDBY IMMEDIATE (`smartctl -s standby,now`) and checks the power mode (`smartctl -n standby`).
  2. It tells the kernel not to send SYNCHRONIZE CACHE on detach (`temporary write through`): that command wakes the disk.
  3. A bridge without ATA pass-through gets `manage_system_start_stop` instead.

  SSDs and sticks are left alone. Tested with an HGST disk in a Ugreen enclosure: the bridge ignores SCSI START STOP and executes ATA STANDBY.
- **Unmount** ("keep it connected", command `free`) unmounts every file system of the disk (all or nothing, like Eject) and leaves the disk plugged in and alone: openmediavault offers it in File Systems then, and it can be wiped or formatted in Disks or checked (`e2fsck`, `ntfsfix` for an NTFS that only mounts read-only). The mark lasts until the disk is plugged in again (the kernel's `diskseq` changes) or reattached. When openmediavault starts using the disk (File Systems, a USB Backup job), the mark is dropped; when openmediavault lets it go, the plugin mounts it again.
- **Mount** (command `reattach`) is available while an ejected or unmounted device is still plugged in (an unmounted one is just mounted again), for a plugged-in device with automatic mounting off, and for one whose mount failed: it tries again and shows the error.
  - A USB device that carries only this disk is reconnected: this resets the bridge and wakes a spun-down disk, about 5 seconds.
  - In a dock with several disks only the SCSI host is rescanned, so the other disks are not touched; waits up to 90 seconds.
  - A failed attempt can be repeated.
- **"Mount automatically"** (Edit, command `automount`) is on for every new device. Off: the volume is not mounted when it is plugged in or the server starts; it is listed and Mount mounts it.
  - Mounted that way, it stays until it is unmounted, ejected or pulled out: a scan, a rename or an update of the plugin does not take it away.
  - Turned off while the volume is mounted: it stays mounted this time. Turned on while it is plugged in: it is mounted at once, unless it was unmounted with Unmount.
  - The setting belongs to the volume: another partition of the same disk has its own.

## Web interface

Storage -> USB Share:

![Devices](images/devices.jpg)
![Edit](images/edit.jpg)
![Eject](images/eject.jpg)
![Unmount](images/unmount.jpg)
![Settings](images/settings.jpg)

- **Devices**: devices plugged in and (with "Show unplugged devices") the remembered ones.
  - Columns: folder, path (tooltip and copy button), mounted, keep folder, network, file system, model, size, free. The column menu adds automatic, device, label, used, read-only, last seen.
  - Buttons: Eject, Unmount, Mount, Edit (folder name, "Mount automatically", "Keep folder when unplugged", "Visible on the network"), Forget (unplugged devices).
- **Settings**, applied with Apply:
  - "Enabled": on; turning it off unmounts everything;
  - "Folder names": numbers or labels;
  - "Other file systems": off;
  - "Show system partitions": off;
  - "Show unplugged devices": off, as on Synology; devices plugged in but not mounted (ejected, unmounted, automatic mounting off, the mount failed) are always shown;
  - "Restart containers without rslave": off; see the container section;
  - "Read-only": switched with `remount`, nothing is unmounted.

## Installation

Depends on `jq`, `udev`, `e2fsprogs`, `smartmontools`. `postinst` creates a hidden mount point of `/` (UUID
`647ead17-6293-4d68-bae5-0cc41b1c947c`, the same kind of entry `openmediavault-sharerootfs` makes, with its own
UUID; if there is a mount point of `/` already, that one is used) and the shared folder `usbshare` (`/srv/usbshare-net`, UUID `96ae8043-ef35-46a0-8eba-d43e64a0984f`), and
mounts the devices already plugged in. For the network, once: Services -> SMB/CIFS -> enable, Shares -> a share
on `usbshare`; NFS -> enable, Shares -> a share on `usbshare`; Apply.

## Removal

Removing the plugin returns the system to its state before the installation. The Uninstall button of
openmediavault runs `apt-get --purge remove`.

- **`remove`:**
  - warns about Docker and Podman containers with volumes below `/srv/usbshare*` (started again, the engine would create the folder on the system disk);
  - waits for background work of the plugin;
  - unmounts everything, clears the immutable flags and removes empty folders;
  - removes the NFS exports of the volumes and the path unit;
  - gives card readers the kernel's default polling interval back;
  - rewrites `smb.conf` without its section, if it is there;
  - refreshes the udev database;
  - attaches disks again that were ejected but are still plugged in;
  - takes the plugin off the pending changes, and the revisions `config.xml.NNNN` too when nothing else is pending (otherwise "Revert" would bring the plugin's configuration back).

  Settings and names stay.
- **`purge`** also:
  - deletes the settings, the names, the shared folder `usbshare` with its SMB and NFS shares, its mount point of `/`, `/srv/usbshare` and `/srv/usbshare-net`;
  - like openmediavault when an NFS share is deleted in the web interface, unmounts its bind at `/export/<name>` and removes the directory and the entry (otherwise systemd would create an empty `/export/usbshare` after a reboot);
  - rewrites the Samba and NFS configuration at once, and fstab if there was an NFS share.

  If something else uses the shared folder (FTP, rsync), it stays and a warning is printed.

Tested with snapshots before the installation and after the removal: openmediavault configuration, `smb.conf`,
`/etc/fstab`, `/etc/exports`, `/etc/exports.d`, pending changes, mounts, files in `/srv /etc /var/lib /usr ...`,
attributes, units, packages, web interface navigation, polling interval of USB disks. Before the removal there were
SMB and NFS shares, a connected Windows client, a card reader with cards changed, a volume with "Keep folder when unplugged" and a
Podman container, a hidden volume, an ejected hard disk and a pending setting. After `purge` the system is identical
to the one before.

## Building

On Debian 13 or openmediavault 8 with `debhelper` and `dpkg-dev`: `dpkg-buildpackage -us -uc -b -d` (`-d`: the
package is `Architecture: all`, `build-essential` is not needed).

GitHub Actions (`.github/workflows/build.yml`) runs shellcheck, builds the package in `debian:trixie` and checks it
with lintian on every push to `main`. A tag `v<version from debian/changelog>` (e.g. `v8.0.0-1`) also publishes a
release with the `.deb` and `SHA256SUMS` and adds the package to the apt repository: branch `gh-pages` (GitHub
Pages), `apt/publish.sh`, signed with the key in the secret `APT_SIGNING_KEY`. `lintian` is clean (overrides in
`debian/openmediavault-usbshare.lintian-overrides`: Salt states in `/srv/salt`, the `Plugin-Section` field and
`systemctl` in maintainer scripts, as in the official plugins).

## Limitations

- **Read-only.** HFS+, UDF and ISO 9660 are mounted read-only. APFS, LUKS and LVM are not supported.
- **The system disk in File Systems.** openmediavault lists the mount point of `/` there. If `openmediavault-sharerootfs` is installed after this plugin, the disk is listed twice until this plugin is updated or reinstalled.
- **File Systems** does not offer a device the plugin has mounted: Unmount it first (keep it connected), then add it there.
- **A device without a UUID** gets a temporary name `usb-sdX` and cannot be brought back with Mount after Eject.
- **A clone of a device** (same file system type, UUID and size) takes its pinned name if the original is not plugged in. That is how the key works: a file system is recognized by itself, not by the port or the serial number of the device, so the same stick in another card reader or enclosure gets the same folder. If its folder is kept for a container, the container gets the clone's data. The key can be forged. A clone plugged in together with the original gets a temporary name `usbN (2)`.
- **The registry** remembers every new file system until it is forgotten.
- **Card readers** are polled every 2 seconds (as udisks does on a desktop). A card taken out and put back faster stays mounted if it is the same file system.
- **Hybrid ISO images** (iso9660 on the disk and on a partition) give two folders.
- **Recursive permission or ACL changes** on the shared folder `usbshare` in openmediavault (Permissions, "Recursive") also reach into the devices: openmediavault runs `chown -R` and `setfacl -R`, and they cross mount points. This cannot be intercepted without changing openmediavault itself; the operation has no event. Only ext4 and other Linux file systems change; FAT, exFAT and NTFS have no permissions. The comment of the shared folder says so.
- **A device pulled out without Eject while it is written to** may lose data.
- **Container restarts:** Docker and rootful Podman; rootless Podman and named volumes are not tracked.
- **macOS NFS client** (NFSv4): reading and writing work, macOS mounts the nested exports of the volumes by itself. But `umount` of these nested mount points by a regular user hung in the macOS kernel on the test machine and took `mount` and `df -h` with it; `umount -f`, `sudo umount -f` and `diskutil unmount force` hung too, and the server got no requests. On macOS, use SMB.
- **The web interface** is in English and Russian (`usr/share/openmediavault/locale/ru_RU`); words openmediavault itself translates (Save, Settings, ...) come from its own translation.

## Tested (2026-12-06)

openmediavault 8.8.3, Debian 13, kernel 6.12.118, Samba 4.24, Docker 26.1.5, Podman 5.4.2. The test machine is a
Proxmox VM. Disk images are attached to `qemu-xhci` on the fly (`tests/usbplug`). Real devices through a
passed-through USB 3 port: an Apacer SSD (`uas`, ext4) and a 1 TB HGST disk in a Ugreen enclosure (`uas`, GPT: EFI +
NTFS).

- **Plugging in and names:**
  - FAT32, exFAT, NTFS, ext4, a stick with two partitions;
  - ext3 only with "Other file systems", unmounted when it is turned off;
  - pulling out; recovery after an interrupted mount;
  - reboot;
  - names stable when plugged in in reverse order; labels; Forget;
  - Cyrillic: 64 characters accepted, 65 rejected.
- **Card reader** (QEMU `usb-storage` with removable media):
  - empty reader, then a card put in; card taken out; cards with a partition table and without;
  - a card quickly replaced by another, both ways (the page cache does not mislead: the UUID is read from the medium past the cache);
  - a spurious event (device reset) does not unmount the card;
  - a card replaced while a container bound to its folder restarts;
  - the reader pulled out with a card in it.
- **Security:**
  - a container with `/srv/usbshare` writable cannot create a symlink, folder or file;
  - an old symlink is refused, nothing is mounted through it;
  - a container bound to the folder of an absent device does not start;
  - deleting the shared folder is refused;
  - a broken registry is kept;
  - ext4 with `errors=remount-ro`.
- **Eject:**
  - refused with the EFI partition mounted by hand;
  - rollback when one of two partitions is in use;
  - the hard disk in STANDBY, the kernel does not wake it on detach;
  - Mount after Eject: the hard disk in 5 seconds, a stick in 3;
  - renaming to a name in use is refused before anything changes.
- **SMB** (smbclient, macOS, Windows 11 Pro 28000):
  - Windows: listing, writing, reading and deleting a file with a Cyrillic name on NTFS, exFAT, FAT; every volume shows its own free space;
  - Windows: Eject refuses while a file is open and succeeds after it is closed; an ejected volume disappears from the listing and comes back after Mount;
  - a hidden volume stays hidden after it is plugged in again and after a package upgrade;
  - writing;
  - the root of the share is not writable;
  - hiding is exact: a folder with the same name on another device stays visible;
  - hiding is immediate;
  - "Read-only": `NT_STATUS_MEDIA_WRITE_PROTECTED`, same mounts.
- **NFS** (Linux client, v4.2 and v3; macOS, v4):
  - reading every file system except exFAT; writing from macOS to FAT;
  - hiding and showing, Eject and Mount while the export is mounted: changes are visible at once.
- **File Browser plugin** (openmediavault-filebrowser 8.0.10, Podman quadlet) on the shared folder `usbshare`: with "Restart containers without rslave" a device plugged in or mounted again appears after the plugin restarts its unit; without, it stays an empty folder until File Browser is restarted; an ejected device disappears either way.
- **Unmount (keep connected):** the device is offered in File Systems; `scan` leaves it alone; Mount mounts it; plugged in again it is mounted; added in File Systems, openmediavault mounts it and the mark is dropped; removed from File Systems, the plugin mounts it again.
- **USB Backup plugin** (openmediavault-usbbackup 8.0.3): creating a job releases the device at once; plugged in again, the job mounts it, copies and unmounts it while the plugin skips it; deleting the job brings the device back.
- **Docker and Podman:**
  - "Keep folder when unplugged": containers restarted when the device is pulled out; on plugging in `rslave` picked it up by itself, without `rslave` the container was restarted;
  - Docker: reboot with `unless-stopped`;
  - warning on removal (Docker and Podman);
  - containers binding `/srv/usbshare` and `/srv/usbshare-net` without `rslave`: with the setting, restarted once when a device is mounted, then they see it; without, not restarted;
  - Eject waits for them (14 s), and rolls back when a process keeps its own copy of the mount (`unshare -m`).
- **Web interface in a browser:**
  - table, tooltips, copying the path;
  - Edit, Eject, Mount with waiting;
  - Settings, Apply;
  - no errors in the console;
  - the "Other file systems" and "SMB" checkboxes.
- **Package:**
  - clean installation, also right after `purge`;
  - `remove` and installing again; upgrading in place;
  - `purge`: snapshots identical;
  - lintian clean.

8.1.3 (2026-12-27): only its change, the mount point of `/`, in a container with openmediavault 8.9.6 and
openmediavault-sharerootfs 8.0.1 (no systemd, no USB devices, the device of `/` simulated): installation with and without
sharerootfs, an update from 8.1.2 with the duplicate and another shared folder on it, reinstallation, `purge` in both
orders; the openmediavault configuration is as before afterwards.

8.1.4 (2026-12-27): openmediavault 8.9.6 with openmediavault-sharerootfs, a KVM machine, kernels 6.12.122 (driver
`ntfs3`) and 7.3.8 (driver `ntfs`), emulated sticks and an Apacer ASMINI SSD (`uas`, NTFS) passed through on 7.3.8:

- `tests/cycle.sh` with SMB, NFS and Docker: NTFS and ext4 on both kernels, the Apacer SSD on 7.3.8;
- NTFS over SMB (smbclient) and NFS (v4.2 and v3) on both kernels: writing, reading back, Cyrillic names, renaming, deleting, modes of new files;
- a volume marked dirty is mounted read-only by both drivers;
- the driver missing: the device is listed, Mount shows the reason and works once the driver is there;
- the Apacer SSD: 1 GiB and 1000 files, Eject right after writing, pulled out without Eject (the data written before is intact, mounted read-only), then Unmount, `ntfsfix -d`, Mount: writable again.

8.1.5 (2026-12-27): the same machine, kernel 7.3.8:

- `tests/cycle.sh` (NTFS, ext4), now also Eject at five moments of a running scan and Eject with a file open after hiding;
- Unmount and Mount of two devices in a loop while scans and NFS updates run all the time: no failure (8.1.4: a device stuck within a minute);
- an update from 8.1.4 with stuck devices, also mounted twice below `/export`: they are back;
- a file open after hiding: Eject waits, the NTFS volume is clean (8.1.4: marked dirty); open for longer than 30 seconds: Eject refuses, the device stays mounted.

8.2.0 (2026-12-31): the same machine, kernel 7.3.8, "Mount automatically" off:

- `tests/cycle.sh` (NTFS, ext4), now also with the option off: plugged in again, scans, Mount, renaming, Eject, Unmount;
- turned off in the web interface, plugged in again, mounted with Mount; not mounted after a reboot, an update of the package leaves it mounted;
- a disk with two partitions, one with the option off; two cards in an emulated card reader, one with the option off.

Not tested: rootless Podman, a real card reader (only QEMU emulation).

## Test machine

`tests/cycle.sh --test-machine [--device-uuid UUID] <package.deb>` (as root, on a test machine only) is the
release check: it purges the plugin, takes a snapshot, installs the package, checks the SMB and NFS shares, network
visibility, Eject and Mount, Unmount, "Mount automatically" off, "Keep folder when unplugged" with a Docker container and a pending setting,
purges the plugin and compares the snapshots. It prints PASS/FAIL per check and exits 0 when all passed.

`tests/usbplug <vmid> <name> in|out` on the Proxmox host plugs `/var/lib/vz/usbtest/<name>.img` into a VM as a USB
storage device through the QEMU monitor. The VM needs a controller: `qm set <vmid> --args "-device qemu-xhci,id=xhci0"`.
