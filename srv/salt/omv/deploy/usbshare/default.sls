{% set config = salt['omv_conf.get']('conf.service.usbshare') %}

configure_usbshare:
  file.managed:
    - name: "/etc/openmediavault/usbshare.conf"
    - source:
      - salt://{{ tpldir }}/files/usbshare.conf.j2
    - template: jinja
    - context:
        config: {{ config | json }}
    - user: root
    - group: root
    - mode: '0644'

create_usbshare_dir:
  file.directory:
    - name: "/srv/usbshare"
    - user: root
    - group: root
    - dir_mode: 755

create_usbshare_network_view_dir:
  file.directory:
    - name: "/srv/usbshare-smb"
    - user: root
    - group: root
    - dir_mode: 755

# Only a change of the mount options remounts the devices (nothing is
# unmounted). The roots are made immutable by "scan".
configure_usbshare_mountopts:
  file.managed:
    - name: "/var/lib/openmediavault-usbshare/mountopts"
    - contents: "readonly={{ config.readonly | to_bool }}"
    - makedirs: True
    - user: root
    - group: root
    - mode: '0644'

{% if config.enable | to_bool %}
remount_usbshare:
  cmd.run:
    - name: "/usr/sbin/omv-usbshare remount"
    - onchanges:
      - file: configure_usbshare_mountopts

scan_usbshare:
  cmd.run:
    - name: "/usr/sbin/omv-usbshare scan"
    - require:
      - file: configure_usbshare
      - file: configure_usbshare_mountopts
      - cmd: remount_usbshare
{% else %}
release_usbshare:
  cmd.run:
    - name: "/usr/sbin/omv-usbshare release"
    - require:
      - file: configure_usbshare
{% endif %}
