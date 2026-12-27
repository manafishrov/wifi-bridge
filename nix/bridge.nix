# Joins the Wi-Fi network and the Ethernet tether into one network. The ROV
# keeps handing out the addresses, so a device on the Wi-Fi is connected just
# like one plugged into the tether.
{
  config,
  lib,
  pkgs,
  ...
}: let
  # On the FAT partition of the SD card, so any computer can edit them.
  passwordSource = "/boot/firmware/wifi-password.txt";
  settingsSource = "/boot/firmware/wifi-settings.txt";
  passwordFile = "/run/wifi-settings/password";
  radioFile = "/run/wifi-settings/radio.conf";
in {
  networking = {
    hostName = "manafish-wifi";
    usePredictableInterfaceNames = false;
    firewall.enable = false;
    useDHCP = false;
    bridges.br0.interfaces = ["eth0"]; # hostapd adds the Wi-Fi
    # Only for SSH; bridging works without an address.
    interfaces.br0.useDHCP = true;
  };

  # Tell the Pi's own Wi-Fi apart from USB adapters, which are named wlan*.
  systemd.network.links."10-onboard" = {
    matchConfig.Driver = "brcmfmac";
    linkConfig.Name = "onboard";
  };

  # Without the regulatory database the kernel does not allow 5 GHz networks.
  hardware.wirelessRegulatoryDatabase = true;

  services = {
    hostapd = {
      enable = true;
      radios.onboard = {
        # Used unless the settings file says otherwise.
        countryCode = "NO";
        band = "5g";
        channel = 36;
        # hostapd uses the last value of a repeated setting.
        dynamicConfigScripts.settings = pkgs.writeShellScript "settings" ''
          cat ${radioFile} >> "$1"
        '';
        # 20 MHz reaches further than wider channels, and is many times faster
        # than the video stream needs.
        wifi4.capabilities = ["SHORT-GI-20"];
        networks.onboard = {
          ssid = "Manafish";
          authentication = {
            mode = "wpa2-sha1";
            wpaPasswordFile = passwordFile;
          };
          settings = {
            bridge = "br0";
            # Management frame protection is unreliable on the onboard Wi-Fi.
            ieee80211w = 0;
          };
          # Use a USB adapter instead of the onboard Wi-Fi if one is connected
          # that can create a network on this channel.
          dynamicConfigScripts.interface = pkgs.writeShellScript "interface" ''
            channel="$(sed -n 's/^channel=//p' "$1" | tail -n 1)"
            for adapter in /sys/class/net/wlan*; do
              [ -e "$adapter" ] || continue
              name="''${adapter##*/}"
              info="$(${lib.getExe pkgs.iw} phy "$(< "$adapter/phy80211/name")" info)"
              if grep -Eq '^\s+\* AP$' <<< "$info" && grep -F "[$channel]" <<< "$info" | grep -vq disabled; then
                sed -i "s/^interface=.*/interface=$name/" "$1"
                break
              fi
              echo "$name cannot create a network on channel $channel, so it is not used" >&2
            done
          '';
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

    # Choose again when a USB adapter is plugged in or removed.
    udev.extraRules = ''
      ACTION=="add|remove", SUBSYSTEM=="net", ENV{DEVTYPE}=="wlan", RUN+="${config.systemd.package}/bin/systemctl --no-block restart hostapd.service"
    '';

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

    # Keep logs in RAM, as the SD card is read-only.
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
    wifi-settings = {
      description = "Read the Wi-Fi password and settings from the SD card";
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        RuntimeDirectory = "wifi-settings";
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

        : > ${radioFile}
        [ -e ${settingsSource} ] || exit 0
        while read -r line || [ -n "$line" ]; do
          setting="''${line//[[:space:]]/}"
          setting="''${setting^^}"
          value="''${setting#*=}"
          case "$setting" in
            "" | "#"*) ;;
            COUNTRY=[A-Z][A-Z]) echo "country_code=$value" ;;
            # These need no radar detection, so the network starts at once.
            CHANNEL=36 | CHANNEL=40 | CHANNEL=44 | CHANNEL=48) echo "channel=$value" ;;
            CHANNEL=1 | CHANNEL=6 | CHANNEL=11) printf '%s\n' "channel=$value" hw_mode=g ieee80211ac=0 ;;
            *)
              echo "${settingsSource} has a line that is not valid: $line" >&2
              exit 1
              ;;
          esac
        done < ${settingsSource} > ${radioFile}
      '';
    };
    # Keep the bridge's address when a Wi-Fi device joins or leaves. Otherwise it
    # could change, and replies from the ROV would go to the old one.
    br0-netdev.script = lib.mkAfter ''
      ip link set dev br0 address "$(cat /sys/class/net/br0/address)"
    '';
    hostapd = {
      requires = ["wifi-settings.service"];
      after = ["wifi-settings.service" "br0-netdev.service"];
      # The module ties the service to the onboard Wi-Fi, but it may use another.
      bindsTo = lib.mkForce [];
      # Keep trying until there is a Wi-Fi device.
      startLimitIntervalSec = 0;
      serviceConfig.RestartSec = 2;
    };
  };

  documentation.enable = false;
  system.stateVersion = "25.11";
}
