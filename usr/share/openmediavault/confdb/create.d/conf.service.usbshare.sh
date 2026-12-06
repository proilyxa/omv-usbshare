#!/bin/sh

set -e

. /usr/share/openmediavault/scripts/helper-functions

if ! omv_config_exists "/config/services/usbshare"; then
	omv_config_add_node_data "/config/services" "usbshare" "<enable>1</enable><readonly>0</readonly><naming>number</naming><systemparts>0</systemparts><showunplugged>0</showunplugged><otherfs>0</otherfs><restartcontainers>0</restartcontainers>"
fi

exit 0
