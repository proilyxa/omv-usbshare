#!/bin/sh
# publish.sh <site-dir> <deb>...: add packages to the apt repository in
# <site-dir> (the gh-pages branch, served by GitHub Pages) and sign it with
# the key in the gpg keyring. Layout: dists/stable/main/binary-<arch>,
# pool/main; the packages are "Architecture: all", listed for every
# architecture openmediavault runs on.
set -eu
site=$1
shift
archs="amd64 arm64 armhf"
mkdir -p "$site/pool/main"
cp "$@" "$site/pool/main/"
cd "$site"
rm -f dists/stable/Release dists/stable/InRelease dists/stable/Release.gpg
for arch in $archs; do
	dir=dists/stable/main/binary-$arch
	mkdir -p "$dir"
	apt-ftparchive packages pool >"$dir/Packages"
	gzip -9nkf "$dir/Packages"
done
apt-ftparchive \
	-o APT::FTPArchive::Release::Origin=omv-usbshare \
	-o APT::FTPArchive::Release::Label=omv-usbshare \
	-o APT::FTPArchive::Release::Suite=stable \
	-o APT::FTPArchive::Release::Codename=stable \
	-o APT::FTPArchive::Release::Architectures="$archs" \
	-o APT::FTPArchive::Release::Components=main \
	-o APT::FTPArchive::Release::Description="openmediavault-usbshare" \
	release dists/stable >Release.tmp
mv Release.tmp dists/stable/Release
gpg --batch --yes --clearsign -o dists/stable/InRelease dists/stable/Release
gpg --batch --yes --armor --detach-sign -o dists/stable/Release.gpg dists/stable/Release
gpg --batch --yes --export -o omv-usbshare.gpg
gpg --batch --yes --armor --export -o omv-usbshare.asc
touch .nojekyll
