<?php
/**
 * openmediavault-usbshare: USB storage devices in one permanent shared folder.
 *
 * @license https://www.gnu.org/licenses/gpl.html GPL Version 3 or later
 */
require_once("openmediavault/functions.inc");

class OMVRpcServiceUsbShare extends \OMV\Rpc\ServiceAbstract
{
    private const SCRIPT = "/usr/sbin/omv-usbshare";

    public function getName()
    {
        return "UsbShare";
    }

    public function initialize()
    {
        $this->registerMethod("getSettings");
        $this->registerMethod("setSettings");
        $this->registerMethod("getList");
        $this->registerMethod("eject");
        $this->registerMethod("free");
        $this->registerMethod("update");
        $this->registerMethod("forget");
        $this->registerMethod("reattach");
    }

    /**
     * Run the device script. On failure its messages (why: busy, name
     * taken, ...) are the error text, without the command line.
     * @param args The script arguments (escaped here).
     * @return array The output lines.
     * @throw \OMV\Exception
     */
    private function script(array $args)
    {
        $cmd = new \OMV\System\Process(self::SCRIPT, array_map(
            "escapeshellarg", $args));
        $cmd->setRedirect2to1();
        $cmd->setQuiet(true);
        $cmd->execute($output, $exitStatus);
        if (0 !== $exitStatus) {
            throw new \OMV\Exception(implode("\n", $output));
        }
        return $output;
    }

    /**
     * Run an action on a device. The device is named (model and folder) in
     * the result, for the notification, and in front of an error text.
     * @param field The field that identifies the device, 'kname' or 'key'.
     * @param value The value of this field.
     * @param commands A list of script arguments, run one after the other.
     * @return array The field \em title, e.g. 'Apacer AS2260 240GB (usb2)'.
     * @throw \OMV\Exception
     */
    private function deviceAction($field, $value, array $commands)
    {
        // Before the action: afterwards the device may be gone.
        $title = $value;
        $cmd = new \OMV\System\Process(self::SCRIPT, "list");
        $cmd->setRedirect2toFile("/dev/null");
        $cmd->setQuiet(true);
        $cmd->execute($output);
        $devices = json_decode_safe(implode("\n", $output), true);
        foreach (is_array($devices) ? $devices : [] as $device) {
            if ($value === $device[$field]) {
                $title = $device['title'];
                break;
            }
        }
        try {
            foreach ($commands as $args) {
                $this->script($args);
            }
        } catch (\OMV\Exception $e) {
            throw new \OMV\Exception("%s: %s", $title, $e->getMessage());
        }
        return [ "title" => $title ];
    }

    /**
     * Get the settings.
     * @param params The method parameters.
     * @param context The context of the caller.
     * @return The configuration object.
     */
    public function getSettings($params, $context)
    {
        $this->validateMethodContext($context, [
            "role" => OMV_ROLE_ADMINISTRATOR
        ]);
        $db = \OMV\Config\Database::getInstance();
        return $db->getAssoc("conf.service.usbshare");
    }

    /**
     * Set the settings.
     * @param params An array containing the fields \em enable,
     *   \em readonly and \em naming ('number' or 'label').
     * @param context The context of the caller.
     * @return The stored configuration object.
     */
    public function setSettings($params, $context)
    {
        $this->validateMethodContext($context, [
            "role" => OMV_ROLE_ADMINISTRATOR
        ]);
        $this->validateMethodParams($params, "rpc.usbshare.setsettings");
        $db = \OMV\Config\Database::getInstance();
        $object = $db->get("conf.service.usbshare");
        $object->setAssoc($params);
        $db->set($object);
        return $object->getAssoc();
    }

    /**
     * Get the shared USB devices.
     * @param params The method parameters (\em start, \em limit,
     *   \em sortfield, \em sortdir).
     * @param context The context of the caller.
     * @return An array with the fields \em total and \em data. Each device
     *   has the fields \em kname, \em disk, \em name, \em path,
     *   \em devicefile, \em fstype, \em label, \em vendor, \em model,
     *   \em size, \em used, \em avail and \em readonly.
     */
    public function getList($params, $context)
    {
        $this->validateMethodContext($context, [
            "role" => OMV_ROLE_ADMINISTRATOR
        ]);
        $this->validateMethodParams($params, "rpc.common.getlist");
        $cmd = new \OMV\System\Process(self::SCRIPT, "list");
        $cmd->setRedirect2toFile("/dev/null");
        $cmd->execute($output);
        $devices = json_decode_safe(implode("\n", $output), true);
        if (!is_array($devices)) {
            $devices = [];
        }
        // Like Synology: only what is plugged in, unless unplugged devices
        // are shown. A device plugged in but not mounted (ejected, unmounted
        // or its mount failed) stays, "Mount" brings it back.
        $db = \OMV\Config\Database::getInstance();
        $settings = $db->get("conf.service.usbshare");
        if (false === $settings->get("showunplugged")) {
            $devices = array_values(array_filter($devices, function ($d) {
                return !empty($d['connected']) || !empty($d['reattachable']);
            }));
        }
        return $this->applyFilter(
            $devices,
            $params['start'],
            $params['limit'],
            $params['sortfield'],
            $params['sortdir']
        );
    }

    /**
     * Eject a USB device: unmount all its file systems and detach the disk.
     * Fails without unmounting anything when a file system is in use.
     * @param params An array containing the field \em kname, the kernel
     *   name of a shared file system, e.g. 'sdb1'.
     * @param context The context of the caller.
     * @return array The device, see deviceAction().
     * @throw \OMV\ExecException
     */
    public function eject($params, $context)
    {
        $this->validateMethodContext($context, [
            "role" => OMV_ROLE_ADMINISTRATOR
        ]);
        $this->validateMethodParams($params, "rpc.usbshare.eject");
        return $this->deviceAction("kname", $params['kname'], [
            [ "eject", $params['kname'] ]
        ]);
    }

    /**
     * Release a device: unmount all its file systems and leave it plugged in
     * and alone until it is plugged in again or reattached, e.g. to add it
     * in File Systems.
     * @param params The method parameters (\em kname).
     * @param context The context of the caller.
     */
    public function free($params, $context)
    {
        $this->validateMethodContext($context, [
            "role" => OMV_ROLE_ADMINISTRATOR
        ]);
        $this->validateMethodParams($params, "rpc.usbshare.free");
        return $this->deviceAction("kname", $params['kname'], [
            [ "free", $params['kname'] ]
        ]);
    }

    /**
     * Change the pinned folder of a device: its name and whether the folder
     * is kept while the device is away (to bind it into containers) and
     * whether it is visible in the SMB share.
     * @param params An array containing the fields \em key (file system
     *   type, UUID and size), \em name, \em keep, \em smb and
     *   \em automount (mount it when it is plugged in).
     * @param context The context of the caller.
     * @return array The device, see deviceAction().
     * @throw \OMV\ExecException
     */
    public function update($params, $context)
    {
        $this->validateMethodContext($context, [
            "role" => OMV_ROLE_ADMINISTRATOR
        ]);
        $this->validateMethodParams($params, "rpc.usbshare.update");
        $commands = [
            [ "rename", $params['key'], $params['name'] ],
            [ "keep", $params['key'], $params['keep'] ? "on" : "off" ],
            [ "smb", $params['key'], $params['smb'] ? "on" : "off" ]
        ];
        // Missing in a page loaded before the update to 8.2.
        if (isset($params['automount'])) {
            $commands[] = [ "automount", $params['key'],
                $params['automount'] ? "on" : "off" ];
        }
        return $this->deviceAction("key", $params['key'], $commands);
    }

    /**
     * Forget a device that is not plugged in: its folder name becomes free.
     * @param params An array containing the field \em key.
     * @param context The context of the caller.
     * @return array The device, see deviceAction().
     * @throw \OMV\ExecException
     */
    public function forget($params, $context)
    {
        $this->validateMethodContext($context, [
            "role" => OMV_ROLE_ADMINISTRATOR
        ]);
        $this->validateMethodParams($params, "rpc.usbshare.forget");
        return $this->deviceAction("key", $params['key'], [
            [ "forget", $params['key'] ]
        ]);
    }

    /**
     * Mount a device that is still plugged in: ejected, unmounted, or its
     * mount failed (then the error says why).
     * @param params An array containing the field \em key.
     * @param context The context of the caller.
     * @return array The device, see deviceAction().
     * @throw \OMV\Exception
     */
    public function reattach($params, $context)
    {
        $this->validateMethodContext($context, [
            "role" => OMV_ROLE_ADMINISTRATOR
        ]);
        $this->validateMethodParams($params, "rpc.usbshare.reattach");
        return $this->deviceAction("key", $params['key'], [
            [ "reattach", $params['key'] ]
        ]);
    }
}
