#!/bin/sh
#
# This file is part of openmediavault-usbshare.
# License: GPL-3+ (see /usr/share/doc/openmediavault-usbshare/copyright).
#
# 8.0.1: setting "Restart containers without rslave".

set -e

. /usr/share/openmediavault/scripts/helper-functions

if ! omv_config_exists "/config/services/usbshare/restartcontainers"; then
	omv_config_add_key "/config/services/usbshare" "restartcontainers" "0"
fi

exit 0
