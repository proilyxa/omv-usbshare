#!/bin/bash
#
# cycle.sh - release check of openmediavault-usbshare on a TEST machine.
#
#   sudo tests/cycle.sh --test-machine [--device-uuid UUID] <package.deb>
#
# Purges the plugin if it is installed, takes a snapshot of everything the
# plugin may touch, installs the package, creates an SMB and an NFS share on
# the shared folder "usbshare", exercises one USB device (network visibility,
# Eject, Reattach, Release, "Keep folder when unplugged" with a Docker
# container if Docker is there, a pending setting), purges the plugin again
# and compares the snapshots: the system must be as before.
#
# It changes the openmediavault configuration and unmounts USB devices: run
# it only on a test machine with an openmediavault 8 and at least one USB
# storage device plugged in (an emulated stick is fine). Pick the device with
# --device-uuid (file system UUID), otherwise the first one mounted is used.
# After the run the plugin is NOT installed.
#
# Exit status: 0 all checks passed, 1 a check failed, 2 wrong usage.

set -u -o pipefail
export LC_ALL=C.UTF-8

SHAREDFOLDER_UUID=96ae8043-ef35-46a0-8eba-d43e64a0984f
NEW_UUID=fa4b1c66-ef79-11e5-87a0-0002b3a176b4
PKG=openmediavault-usbshare
CONTAINER=omv-usbshare-cycle-test
WORK=$(mktemp -d /tmp/omv-usbshare-cycle.XXXXXX)
FAILED=0

usage() {
	sed -n '5,8p' "$0" >&2
	exit 2
}

pass() { echo "PASS  $*"; }
fail() { echo "FAIL  $*"; FAILED=1; }
check() { # check "<description>" <command...>
	local what=$1
	shift
	if "$@" >/dev/null 2>&1; then pass "$what"; else fail "$what"; fi
}
rpc() { omv-rpc -u admin "$@"; }
apply() {
	rpc Config applyChanges '{"modules":[],"force":false}' >/dev/null 2>&1
	sleep 5
}
list() { omv-usbshare list; }
field() { list | jq -r --arg u "$UUID" --arg f "$1" '.[] | select(.key | split(":")[1] == $u) | .[$f]'; }
wait_for() { # wait_for <seconds> <command...>
	local _
	for _ in $(seq "$1"); do
		"${@:2}" >/dev/null 2>&1 && return 0
		sleep 1
	done
	return 1
}

snapshot() {
	local out=$1 d
	mkdir -p "$out"
	cp /etc/openmediavault/config.xml "$out/config.xml"
	cp /etc/samba/smb.conf "$out/smb.conf"
	cp /etc/fstab "$out/fstab"
	cp /etc/exports "$out/exports"
	ls /etc/exports.d/ >"$out/exportsd" 2>/dev/null
	jq -c . /var/lib/openmediavault/dirtymodules.json >"$out/dirty" 2>/dev/null
	ls /etc/openmediavault/config.xml.* >"$out/revisions" 2>/dev/null
	findmnt -ln -o TARGET,SOURCE,FSTYPE | grep -v -E 'docker|netns|overlay|^/run/user|^/proc|^/sys|^/dev' | sort >"$out/mounts"
	find /srv /etc /var/lib /usr/lib/udev/rules.d /usr/lib/systemd/system /usr/sbin /usr/share/openmediavault /var/www/openmediavault/assets \
		-xdev \( -path /var/lib/docker -o -path /var/lib/containerd -o -path /var/lib/containers -o -path /var/lib/apt \
		-o -path /var/lib/dpkg -o -path /var/lib/systemd -o -path /var/lib/openmediavault/rrd -o -path /var/lib/php \
		-o -path /var/lib/rrdcached -o -path /var/lib/collectd -o -path /var/lib/logrotate -o -path /var/lib/samba \
		-o -path /var/lib/dhcp -o -path /var/lib/chrony -o -path /var/lib/monit -o -path /var/lib/cloud -o -path /etc/ssl \
		-o -path /var/lib/swcatalog -o -path /var/lib/app-info \) -prune \
		-o -printf '%M %u %g %p\n' 2>/dev/null | sort >"$out/files"
	lsattr -d /srv/* 2>/dev/null >"$out/attrs"
	ls -d /run/openmediavault-usbshare 2>/dev/null >"$out/run"
	systemctl list-units --all --no-legend 'openmediavault-usbshare*' 'omv-usbshare*' >"$out/units"
	systemctl list-unit-files --no-legend 'openmediavault-usbshare*' >>"$out/units"
	dpkg -l | awk '$1 ~ /^(ii|rc)$/ && $2 == "'"$PKG"'" {print $1, $2}' >"$out/pkgs"
	grep -o '"[^"]*usbshare[^"]*"' /var/www/openmediavault/assets/route-config.json \
		/var/www/openmediavault/assets/navigation-config.json 2>/dev/null | sort -u >"$out/workbench"
	for d in /sys/block/sd*; do
		[ -e "$d/events_poll_msecs" ] && echo "$(cat "$d/events_poll_msecs")"
	done | sort | uniq -c >"$out/poll"
}

purge() {
	DEBIAN_FRONTEND=noninteractive apt-get purge -y -q "$PKG" >"$WORK/purge.log" 2>&1
}

# --- arguments -----------------------------------------------------------------

TEST_MACHINE=0
UUID=""
DEB=""
while [ $# -gt 0 ]; do
	case $1 in
		--test-machine) TEST_MACHINE=1 ;;
		--device-uuid) UUID=${2:-}; shift ;;
		-h | --help) usage ;;
		*) DEB=$1 ;;
	esac
	shift
done
[ "$TEST_MACHINE" = 1 ] || { echo "Refusing to run without --test-machine (it purges the plugin and changes the configuration)." >&2; usage; }
[ -n "$DEB" ] && [ -f "$DEB" ] || usage
[ "$(id -u)" = 0 ] || { echo "Run as root." >&2; exit 2; }
command -v omv-rpc >/dev/null || { echo "openmediavault is not installed." >&2; exit 2; }
DEB=$(readlink -f "$DEB")

# --- 1. baseline ---------------------------------------------------------------

echo "== baseline (plugin purged)"
if dpkg -s "$PKG" >/dev/null 2>&1; then
	purge || { cat "$WORK/purge.log"; echo "the plugin could not be purged" >&2; exit 1; }
fi
apply
snapshot "$WORK/before"

# --- 2. install ------------------------------------------------------------------

echo "== install $DEB"
if DEBIAN_FRONTEND=noninteractive apt-get install -y -q "$DEB" >"$WORK/install.log" 2>&1; then
	pass "package installed"
else
	fail "package installed (see $WORK/install.log)"
	exit 1
fi
sharedfolder_ok() {
	rpc ShareMgmt get "{\"uuid\":\"$SHAREDFOLDER_UUID\"}" | jq -e '.reldirpath == "srv/usbshare-net/"'
}
check "shared folder usbshare points to /srv/usbshare-net" sharedfolder_ok
check "one mount point of / in File Systems" \
	sh -c "omv-confdbadm read conf.system.filesystem.mountpoint | jq -e '[.[] | select(.dir == \"/\")] | length == 1'"
check "devices mounted" wait_for 30 sh -c 'omv-usbshare list | jq -e "any(.[]; .connected)"'
if [ -z "$UUID" ]; then
	UUID=$(list | jq -r '[.[] | select(.connected and .key != "")][0].key | split(":")[1]')
fi
[ -n "$UUID" ] && [ "$UUID" != null ] || { fail "a USB device to test with (plug one in, or --device-uuid)"; exit 1; }
NAME=$(field name)
KNAME=$(field kname)
KEY=$(field key)
if [ -z "$KNAME" ]; then
	fail "device $UUID is not mounted (plug it in; the plugin stays installed, purge it by hand)"
	exit 1
fi
echo "   device: $NAME ($KNAME, $KEY)"
check "$NAME mounted in /srv/usbshare and /srv/usbshare-net" \
	sh -c "mountpoint -q /srv/usbshare/$NAME && mountpoint -q /srv/usbshare-net/$NAME"

# --- 3. network shares ---------------------------------------------------------

echo "== SMB and NFS shares (services that are enabled; the test does not enable them)"
SMB_ON=$(omv-confdbadm read conf.service.smb | jq -r '.enable')
NFS_ON=$(omv-confdbadm read conf.service.nfs | jq -r '.enable')
if [ "$SMB_ON" = true ]; then
	rpc SMB setShare "$(omv-confdbadm read --defaults conf.service.smb.share |
		jq -c --arg n "$NEW_UUID" --arg sf "$SHAREDFOLDER_UUID" '.uuid=$n | .sharedfolderref=$sf | .enable=true')" >/dev/null
fi
if [ "$NFS_ON" = true ]; then
	rpc NFS setShare "{\"uuid\":\"$NEW_UUID\",\"sharedfolderref\":\"$SHAREDFOLDER_UUID\",\"mntentref\":\"$NEW_UUID\",\"client\":\"127.0.0.1\",\"options\":\"ro\",\"extraoptions\":\"subtree_check\",\"comment\":\"\"}" >/dev/null
fi
apply
sleep 5
if [ "$SMB_ON" = true ]; then
	check "smb.conf has the plugin's section (kernel oplocks)" grep -q '^# openmediavault-usbshare:' /etc/samba/smb.conf
else
	echo "   (SMB is disabled: skipped)"
fi
if [ "$NFS_ON" = true ]; then
	if [ "$(field fstype)" = exfat ]; then
		check "no NFS export of $NAME (exFAT cannot be exported)" \
			sh -c "! grep -qs '/$NAME 127.0.0.1(' /etc/exports.d/openmediavault-usbshare.exports"
	else
		check "NFS export of $NAME" grep -q "/$NAME 127.0.0.1(fsid=" /etc/exports.d/openmediavault-usbshare.exports
	fi
	check "/export bind is private" sh -c "findmnt -rn -o TARGET,PROPAGATION | grep -qE '^/export/usbshare private$'"
else
	echo "   (NFS is disabled: skipped)"
fi
check "no stacked mounts in the network view" \
	sh -c "[ \$(findmnt -rn -o TARGET | grep -c '^/srv/usbshare-net/$NAME\$') = 1 ]"

# --- 4. one device -------------------------------------------------------------

echo "== network visibility"
omv-usbshare smb "$KEY" off >/dev/null 2>&1
check "hidden: not in the network view" sh -c "! mountpoint -q /srv/usbshare-net/$NAME"
check "hidden: still in /srv/usbshare" mountpoint -q "/srv/usbshare/$NAME"
check "hidden: stays hidden after scan" sh -c "omv-usbshare scan; ! mountpoint -q /srv/usbshare-net/$NAME"
omv-usbshare smb "$KEY" on >/dev/null 2>&1
check "shown again" mountpoint -q "/srv/usbshare-net/$NAME"

# The top mount of /data in the container is the device (not the empty
# folder below it).
container_has_device() {
	docker exec "$CONTAINER" awk -v d="/dev/$KNAME" '$2 == "/data" { s = $1 } END { exit s != d }' /proc/mounts
}

echo "== keep folder and a container"
omv-usbshare keep "$KEY" on >/dev/null 2>&1
CONTAINER_RUNNING=0
started() { docker inspect -f '{{.State.StartedAt}}' "$CONTAINER"; }
# Container work of the plugin runs in the background: wait until it is done.
plugin_idle() {
	sleep 3
	[ -z "$(systemctl list-units --no-legend --state=active,activating 'omv-usbshare-refresh-*' 'omv-usbshare-restart-*')" ]
}
if command -v docker >/dev/null && docker image inspect busybox >/dev/null 2>&1; then
	docker rm -f "$CONTAINER" >/dev/null 2>&1
	if docker run -d --network=none --name "$CONTAINER" -v "/srv/usbshare/$NAME:/data:rslave" busybox sleep 1d >/dev/null 2>&1; then
		CONTAINER_RUNNING=1
		check "container (started with the device plugged in) sees it" container_has_device
		STARTED=$(started)
	fi
else
	echo "   (no Docker with a busybox image: container checks skipped)"
fi

echo "== Eject and Mount"
check "eject" omv-usbshare eject "$KNAME"
check "ejected: not mounted" sh -c "! findmnt -rn -S /dev/$KNAME"
check "ejected: kept folder stays, locked" sh -c "[ -d /srv/usbshare/$NAME ] && lsattr -d /srv/usbshare/$NAME | grep -q '^....i'"
check "ejected: offered for Mount" sh -c "omv-usbshare list | jq -e '.[] | select(.key == \"$KEY\") | .reattachable'"
if [ "$CONTAINER_RUNNING" = 1 ]; then
	# Its bind was the device itself: it held it, so it was restarted.
	check "container that held the device was restarted" wait_for 30 sh -c "[ \"\$(docker inspect -f '{{.State.StartedAt}}' $CONTAINER)\" != '$STARTED' ]"
	if container_has_device; then fail "container lost the device"; else pass "container lost the device"; fi
	STARTED=$(started)
fi
check "mount" omv-usbshare reattach "$KEY"
KNAME=$(field kname)
check "mounted again" mountpoint -q "/srv/usbshare/$NAME"
if [ "$CONTAINER_RUNNING" = 1 ]; then
	# Now its bind is the empty folder: the device comes and goes by
	# propagation (rslave), no restart.
	check "container got the device back (rslave)" wait_for 10 container_has_device
	check "eject again" omv-usbshare eject "$KNAME"
	check "container lost the device again" wait_for 10 sh -c "! docker exec $CONTAINER awk -v d=/dev/$KNAME '\$2 == \"/data\" { s = \$1 } END { exit s != d }' /proc/mounts"
	check "mount again" omv-usbshare reattach "$KEY"
	KNAME=$(field kname)
	check "container got the device back again" wait_for 10 container_has_device
	wait_for 60 plugin_idle
	check "rslave container was not restarted by eject and mount" sh -c "[ \"\$(docker inspect -f '{{.State.StartedAt}}' $CONTAINER)\" = '$STARTED' ]"
fi

echo "== Eject while a scan runs"
for delay in 0.2 0.4 0.5 0.6 0.8; do
	KNAME=$(field kname)
	omv-usbshare scan >/dev/null 2>&1 &
	sleep "$delay"
	check "eject $delay s after the start of a scan" omv-usbshare eject "$KNAME"
	wait
	check "not mounted anywhere" sh -c "! findmnt -rn -o TARGET | grep -q '/$NAME\$'"
	check "mounted again" omv-usbshare reattach "$KEY"
done

echo "== Eject with a file still open after hiding"
KNAME=$(field kname)
READONLY_BEFORE=$(field readonly)
exec 7<"/srv/usbshare-net/$NAME"
omv-usbshare smb "$KEY" off >/dev/null 2>&1
omv-usbshare eject "$KNAME" >/dev/null 2>&1 7<&- &
EJECT=$!
sleep 4
check "eject waits, the disk is still there" sh -c "[ -b /dev/$KNAME ] && kill -0 $EJECT"
exec 7<&-
check "ejected once the file is closed" wait "$EJECT"
check "mount" omv-usbshare reattach "$KEY"
omv-usbshare smb "$KEY" on >/dev/null 2>&1
check "as writable as before" [ "$(field readonly)" = "$READONLY_BEFORE" ]

echo "== Release"
check "release" omv-usbshare free "$KNAME"
check "released: not mounted, still plugged in" sh -c "! findmnt -rn -S /dev/$KNAME && [ -b /dev/$KNAME ]"
check "released: offered in File Systems" sh -c "omv-rpc -u admin FileSystemMgmt getMountCandidates '{}' | grep -q '$UUID'"
check "released: scan leaves it alone" sh -c "omv-usbshare scan; sleep 2; ! findmnt -rn -S /dev/$KNAME"
check "released: Reattach mounts it again" omv-usbshare reattach "$KEY"
check "mounted again" mountpoint -q "/srv/usbshare/$NAME"

echo "== plugged in, but not mounted (as after a failed mount)"
KNAME=$(field kname)
systemctl stop "openmediavault-usbshare@$KNAME.service"
check "not mounted" sh -c "! findmnt -rn -S /dev/$KNAME"
check "listed without 'Show unplugged devices'" \
	sh -c "omv-rpc -u admin UsbShare getList '{\"start\":0,\"limit\":null,\"sortfield\":null,\"sortdir\":null}' | jq -e '.data[] | select(.key == \"$KEY\") | .reattachable'"
check "Mount mounts it" omv-usbshare reattach "$KEY"
check "mounted again" mountpoint -q "/srv/usbshare/$NAME"

echo "== automatic mounting off"
# Take the USB device away and bring it back, as if it was plugged in again.
# "$@": run while it is away.
replug() {
	local p
	p=$(readlink -f "/sys/block/$(lsblk -no PKNAME "/dev/$KNAME" | head -n1)/device")
	while [ "$p" != / ] && [ ! -e "$p/idVendor" ]; do p=${p%/*}; done
	[ -w "$p/authorized" ] || return 1
	echo 0 >"$p/authorized"
	sleep 2
	[ $# = 0 ] || "$@" >/dev/null 2>&1
	echo 1 >"$p/authorized"
	wait_for 20 test -e "/dev/disk/by-uuid/$UUID" || return 1
	sleep 3
	udevadm settle
	KNAME=$(basename "$(readlink -f "/dev/disk/by-uuid/$UUID")")
}
KNAME=$(field kname)
check "new devices are mounted automatically" [ "$(field automount)" = true ]
check "turned off" omv-usbshare automount "$KEY" off
check "still mounted, also after a scan" sh -c "omv-usbshare scan; mountpoint -q '/srv/usbshare/$NAME'"
replug || fail "plugged in again"
check "plugged in again: not mounted" sh -c "! findmnt -rn -S /dev/$KNAME"
check "offered for Mount" [ "$(field reattachable)" = true ]
check "a scan leaves it alone" sh -c "omv-usbshare scan; ! findmnt -rn -S /dev/$KNAME"
check "Mount mounts it" omv-usbshare reattach "$KEY"
check "a scan leaves it mounted" sh -c "omv-usbshare scan; mountpoint -q '/srv/usbshare/$NAME'"
check "renamed: mounted in the new folder" sh -c "omv-usbshare rename '$KEY' cycle-renamed && mountpoint -q /srv/usbshare/cycle-renamed"
check "renamed back" sh -c "omv-usbshare rename '$KEY' '$NAME' && mountpoint -q '/srv/usbshare/$NAME'"
exec 7<"/srv/usbshare/$NAME"
check "eject refuses while it is in use" sh -c "! omv-usbshare eject $KNAME 7<&-"
exec 7<&-
check "still mounted" mountpoint -q "/srv/usbshare/$NAME"
check "eject" omv-usbshare eject "$KNAME"
check "Mount brings it back" omv-usbshare reattach "$KEY"
KNAME=$(field kname)
check "unmount" omv-usbshare free "$KNAME"
check "a scan leaves it unmounted" sh -c "omv-usbshare scan; ! findmnt -rn -S /dev/$KNAME"
check "Mount mounts it again" omv-usbshare reattach "$KEY"
replug || fail "plugged in again"
check "plugged in again: not mounted" sh -c "! findmnt -rn -S /dev/$KNAME"
check "turned on: mounted at once" sh -c "omv-usbshare automount '$KEY' on && mountpoint -q '/srv/usbshare/$NAME'"
replug || fail "plugged in again"
check "plugged in again: mounted" mountpoint -q "/srv/usbshare/$NAME"
check "eject" omv-usbshare eject "$KNAME"
check "mount" omv-usbshare reattach "$KEY"
KNAME=$(field kname)
replug omv-usbshare automount "$KEY" off || fail "plugged in again"
check "turned off while it was away: not mounted" sh -c "! findmnt -rn -S /dev/$KNAME"
check "turned on: mounted at once" sh -c "omv-usbshare automount '$KEY' on && mountpoint -q '/srv/usbshare/$NAME'"

echo "== pending setting"
rpc UsbShare setSettings "$(omv-confdbadm read conf.service.usbshare | jq -c '.readonly = true')" >/dev/null
check "a pending change of the plugin" jq -e 'index("usbshare")' /var/lib/openmediavault/dirtymodules.json

# --- 5. purge ------------------------------------------------------------------

echo "== purge"
if purge; then pass "package purged"; else fail "package purged (see $WORK/purge.log)"; fi
if [ "$CONTAINER_RUNNING" = 1 ]; then
	check "removal warned about the container" grep -q "$CONTAINER" "$WORK/purge.log"
	docker rm -f "$CONTAINER" >/dev/null 2>&1
fi
check "the device is not mounted by the plugin any more" sh -c "! findmnt -rn -o TARGET | grep -q '^/srv/usbshare'"
# No "apply" here: a change left pending by the removal is a leftover.
snapshot "$WORK/after"

echo "== compare with the baseline"
for f in "$WORK"/before/*; do
	f=${f##*/}
	if cmp -s "$WORK/before/$f" "$WORK/after/$f"; then
		pass "same $f"
	else
		fail "same $f"
		diff "$WORK/before/$f" "$WORK/after/$f" | head -20 | sed 's/^/      /'
	fi
done

echo
if [ "$FAILED" = 0 ]; then
	echo "ALL CHECKS PASSED (logs and snapshots: $WORK). The plugin is not installed now."
else
	echo "SOME CHECKS FAILED (logs and snapshots: $WORK). The plugin is not installed now."
fi
exit "$FAILED"
