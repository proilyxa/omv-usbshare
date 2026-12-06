# This file is part of openmediavault-usbshare.
# License: GPL-3+ (see /usr/share/doc/openmediavault-usbshare/copyright).
#
# The SMB share of the shared folder "usbshare" gets kernel oplocks: USB
# devices are mounted and unmounted outside Samba, and containers and NFS
# clients change their files. With kernel oplocks a client cache is broken
# by such changes too, and Samba grants no SMB3 directory leases, with which
# Windows kept listing a device that was ejected. Samba merges a repeated
# section into the share written before by 20shares.sls.

{% set sharedfolder_uuid = '96ae8043-ef35-46a0-8eba-d43e64a0984f' %}
{% set config = salt['omv_conf.get']('conf.service.smb') %}

{% if config.enable | to_bool %}
{% for share in config.shares.share | selectattr('enable') | selectattr('sharedfolderref', 'equalto', sharedfolder_uuid) %}

configure_samba_usbshare_{{ share.uuid }}:
  file.append:
    - name: "/etc/samba/smb.conf"
    - text: |
        [{{ salt['omv_conf.get_sharedfolder_name'](share.sharedfolderref) }}]
        # openmediavault-usbshare: devices change outside Samba
        kernel oplocks = yes
    - watch_in:
      - service: start_samba_service

{% endfor %}
{% endif %}
