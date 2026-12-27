# Raspberry Pi 4, using its own Wi-Fi or a USB adapter.
{lib, ...}: {
  # The base profile's unused ZFS support can force a full kernel rebuild when
  # its module is missing from caches.
  boot.supportedFilesystems.zfs = false;

  # Bluetooth is not used, and shares its antenna with the Wi-Fi.
  hardware.raspberry-pi.config.all.dt-overlays.disable-bt = {
    enable = true;
    params = {};
  };

  sdImage.populateFirmwareCommands = lib.mkAfter ''
    touch ./firmware/wifi-password.txt
    cp ${./wifi-settings.txt} ./firmware/wifi-settings.txt
  '';
}
