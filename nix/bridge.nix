# Joins the Wi-Fi network and the Ethernet tether into one network. The ROV
# keeps handing out the addresses, so a device on the Wi-Fi is connected just
# like one plugged into the tether.
{pkgs, ...}: let
  # On the FAT partition of the SD card, so any computer can edit it.
  passwordSource = "/boot/firmware/wifi-password.txt";
  passwordFile = "/run/wifi-password/password";
in {
  networking = {
    hostName = "manafish-wifi";
    usePredictableInterfaceNames = false;
    firewall.enable = false;
    useDHCP = false;
    bridges.br0.interfaces = ["eth0"]; # hostapd adds wlan0
    # Only for SSH; bridging works without an address.
    interfaces.br0.useDHCP = true;
  };

  # Without the regulatory database the kernel does not allow 5 GHz networks.
  hardware.wirelessRegulatoryDatabase = true;

  services = {
    hostapd = {
      enable = true;
      radios.wlan0 = {
        countryCode = "NO";
        band = "5g";
        # Channels 36-48 need no radar detection, so the network starts at once.
        channel = 36;
        # 20 MHz reaches further than wider channels, and is many times faster
        # than the video stream needs.
        wifi4.capabilities = ["SHORT-GI-20"];
        networks.wlan0 = {
          ssid = "Manafish";
          authentication = {
            mode = "wpa2-sha1";
            wpaPasswordFile = passwordFile;
          };
          settings.bridge = "br0";
          # End the name with the last four digits of the Pi's Ethernet address.
          # Every ROV has the same address, so a phone that took two bridges for
          # one network could switch to the wrong ROV.
          dynamicConfigScripts.ssid = pkgs.writeShellScript "ssid" ''
            IFS=: read -r _ _ _ _ a b < /sys/class/net/eth0/address
            sed -i "s/^ssid=.*/&-''${a^^}''${b^^}/" "$1"
          '';
        };
      };
    };

    # Reachable as manafish-wifi.local.
    avahi = {
      enable = true;
      allowInterfaces = ["br0"];
      publish = {
        enable = true;
        addresses = true;
      };
    };

    # The Wi-Fi password protects this network, so SSH does not ask for one.
    openssh = {
      enable = true;
      settings.PermitEmptyPasswords = true;
    };

    # The power is simply cut when the box is turned off, so keep logs in RAM.
    journald.storage = "volatile";
  };

  users.users.pi = {
    isNormalUser = true;
    extraGroups = ["wheel"];
    hashedPassword = "";
  };
  security = {
    pam.services.sshd.allowNullPassword = true;
    sudo.wheelNeedsPassword = false;
  };

  systemd.services = {
    # Separate from hostapd because the partition unmounts when idle, which
    # would stop a service that requires the mount.
    wifi-password = {
      description = "Read the Wi-Fi password from the SD card";
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        RuntimeDirectory = "wifi-password";
        RuntimeDirectoryMode = "0700";
        UMask = "0077";
      };
      script = ''
        # read fails without a final newline, but still sets the password.
        IFS= read -r password < ${passwordSource} || true
        password="''${password%$'\r'}"
        # Stay offline until there is a password, rather than use a known one.
        LC_ALL=C
        if [[ ! "$password" =~ ^[[:print:]]{8,63}$ ]]; then
          echo "${passwordSource} must hold 8 to 63 letters, digits or symbols" >&2
          exit 1
        fi
        printf '%s\n' "$password" > ${passwordFile}
      '';
    };
    hostapd = {
      requires = ["wifi-password.service"];
      after = ["wifi-password.service" "br0-netdev.service"];
      # Start again when a USB adapter is plugged back in.
      wantedBy = ["sys-subsystem-net-devices-wlan0.device"];
    };
  };

  documentation.enable = false;
  system.stateVersion = "25.11";
}
