#!/bin/sh
#
# release-notes.sh [version] - the notes of a GitHub release (Markdown) from
# debian/changelog; without a version, those of its newest entry.
#
set -eu
cd "$(dirname "$0")/.."

awk -v want="${1:-}" -v repo="https://github.com/proilyxa/omv-usbshare" '
	function flush() { if (item != "") print "- " item; item = "" }
	/^openmediavault-usbshare \(/ {
		v = $2; gsub(/[()]/, "", v)
		if (found) { previous = v; exit }
		if (want == "" || v == want) { found = 1; version = v; print "## Changes\n" }
		next
	}
	!found { next }
	/^ -- / { flush(); next }
	/^  \* / { flush(); item = substr($0, 5); items++; next }
	/^    / { sub(/^ +/, ""); item = item " " $0 }
	END {
		if (!items) { print "no changes of version \"" want "\" in debian/changelog" > "/dev/stderr"; exit 1 }
		print "\n## Install or update\n"
		print "With the [apt repository](" repo "#install): System -> Update Management, or System -> Plugins for a new installation."
		print "\nOr download the `.deb` below and run `apt install ./openmediavault-usbshare_" version "_all.deb`. Requires openmediavault 8.8 or later."
		if (previous != "") print "\n**All changes:** " repo "/compare/v" previous "...v" version
	}
' debian/changelog
