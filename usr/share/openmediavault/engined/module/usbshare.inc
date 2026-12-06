<?php
/**
 * openmediavault-usbshare: USB storage devices in one permanent shared folder.
 *
 * @license https://www.gnu.org/licenses/gpl.html GPL Version 3 or later
 */
class UsbShare extends \OMV\Engine\Module\ServiceAbstract implements \OMV\Engine\Notify\IListener
{
    // The shared folder "usbshare" (/srv/usbshare-net) created by postinst.
    private const SHAREDFOLDER_UUID = "96ae8043-ef35-46a0-8eba-d43e64a0984f";

    public function getName()
    {
        return "usbshare";
    }

    public function getDescription()
    {
        return gettext("USB devices in the shared folder usbshare.");
    }

    /**
     * Refuse deleting the shared folder of this plugin: deleting it with its
     * content runs "rm -r" on /srv/usbshare-net, which reaches through the
     * bind mounts into every visible USB device. Removing the plugin removes
     * the shared folder safely.
     */
    final public function onSharedFolderPreDelete($type, $path, $object, ...$args)
    {
        if (is_array($object) && array_key_exists("uuid", $object) &&
                self::SHAREDFOLDER_UUID === $object['uuid']) {
            throw new \OMV\Exception(gettext(
                "The shared folder 'usbshare' belongs to the USB share plugin; ".
                "deleting it (with its content) would delete the data on the ".
                "USB devices. Remove the plugin to remove it."));
        }
    }

    public function bindListeners(\OMV\Engine\Notify\Dispatcher $dispatcher)
    {
        $dispatcher->addListener(
            OMV_NOTIFY_MODIFY,
            "org.openmediavault.conf.service.usbshare",
            [ $this, "setDirty" ]
        );
        $dispatcher->addListener(
            OMV_NOTIFY_PREDELETE,
            "org.openmediavault.conf.system.sharedfolder",
            [ $this, "onSharedFolderPreDelete" ]
        );
    }
}
