# Raspberry Pi 4 with a USB Wi-Fi adapter that has external antennas.
{lib, ...}: {
  # The base profile's unused ZFS support can force a full kernel rebuild when
  # its module is missing from caches.
  boot.supportedFilesystems.zfs = false;

  # Turn off the onboard radios, so the USB adapter is always wlan0.
  hardware.raspberry-pi.config.all.dt-overlays = {
    disable-wifi = {
      enable = true;
      params = {};
    };
    disable-bt = {
      enable = true;
      params = {};
    };
  };

  sdImage.populateFirmwareCommands = lib.mkAfter ''
    echo manafish > ./firmware/wifi-password.txt
  '';
}
