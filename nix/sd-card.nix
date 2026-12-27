# The power is simply cut when the box is turned off, so the system runs from
# RAM and never writes to the SD card.
{lib, ...}: {
  sdImage.expandOnBoot = false;

  # Checking a file system or loading its journal would write to it, even when
  # it is mounted read-only.
  fileSystems = {
    "/" = lib.mkForce {
      device = "none";
      fsType = "tmpfs";
      options = ["size=256M" "mode=755"];
    };
    "/sd" = {
      device = "/dev/disk/by-label/NIXOS_SD";
      fsType = "ext4";
      options = ["ro" "noload"];
      noCheck = true;
      neededForBoot = true;
    };
    "/nix" = {
      device = "/sd/nix";
      fsType = "none";
      options = ["bind"];
      depends = ["/sd"];
      neededForBoot = true;
    };
    "/boot/firmware" = {
      # The SD image module forces its own options, so add to those.
      options = lib.mkForce ["ro"];
      noCheck = true;
    };
  };

  # Updates are done by writing a new image.
  nix.enable = false;

  # A new key is made on every start, so skip the slow RSA one.
  services.openssh.hostKeys = [
    {
      type = "ed25519";
      path = "/etc/ssh/ssh_host_ed25519_key";
    }
  ];
}
