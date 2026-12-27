# Connects a simulated Wi-Fi client through the bridge to a stand-in ROV.
{
  name = "wifi-bridge";
  globalTimeout = 600; # Slow without hardware virtualization.

  nodes = {
    # Serves DHCP like nix/networking.nix in the firmware repository.
    rov = {
      networking = {
        useDHCP = false;
        firewall.enable = false;
        interfaces.eth1.ipv4.addresses = [
          {
            address = "10.10.10.10";
            prefixLength = 24;
          }
        ];
      };
      services.dnsmasq = {
        enable = true;
        resolveLocalQueries = false;
        settings = {
          interface = "eth1";
          bind-dynamic = true;
          port = 0;
          dhcp-authoritative = true;
          dhcp-range = "10.10.10.150,10.10.10.200,255.255.255.0,12h";
          dhcp-option = ["option:router" "option:dns-server"];
        };
      };
    };

    bridge = {
      lib,
      pkgs,
      ...
    }: {
      imports = [./bridge.nix];

      # The test network is on eth1.
      networking.bridges.br0.interfaces = lib.mkForce ["eth1"];
      networking.interfaces.eth1.ipv4.addresses = lib.mkForce [];
      networking.interfaces.eth1.ipv6.addresses = lib.mkForce [];

      # Three simulated radios: the onboard Wi-Fi, a USB adapter that keeps its
      # wlan* name, and the client.
      boot.kernelModules = ["mac80211_hwsim"];
      boot.extraModprobeConfig = "options mac80211_hwsim radios=3";
      systemd.network.links = {
        "10-onboard".matchConfig = lib.mkForce {PermanentMACAddress = "02:00:00:00:00:00";};
        "10-client" = {
          matchConfig.PermanentMACAddress = "02:00:00:00:02:00";
          linkConfig.Name = "client";
        };
      };

      environment.systemPackages = [
        pkgs.iw
        pkgs.wpa_supplicant
        (lib.lowPrio pkgs.busybox)
        # Plugs in a simulated adapter that can only join networks.
        (pkgs.writers.writePython3Bin "plug-in-client-only-adapter" {
            libraries = [pkgs.python3Packages.pyroute2];
          } ''
            from pyroute2.netlink import NLM_F_ACK, NLM_F_REQUEST, genlmsg
            from pyroute2.netlink.exceptions import NetlinkError
            from pyroute2.netlink.generic import GenericNetlinkSocket

            HWSIM_CMD_NEW_RADIO = 4
            HWSIM_ATTR_IFTYPE_SUPPORT = 23
            NL80211_IFTYPE_STATION = 2


            class Radio(genlmsg):
                nla_map = ((HWSIM_ATTR_IFTYPE_SUPPORT, "iftypes", "uint32"),)


            socket = GenericNetlinkSocket()
            socket.bind("MAC80211_HWSIM", Radio)
            radio = Radio()
            radio["cmd"] = HWSIM_CMD_NEW_RADIO
            radio["version"] = 1
            radio["attrs"] = [("iftypes", 1 << NL80211_IFTYPE_STATION)]
            flags = NLM_F_REQUEST | NLM_F_ACK
            try:
                socket.nlm_request(radio, msg_type=socket.prid, msg_flags=flags)
            except NetlinkError:
                # The kernel answers with the number of the new radio, which looks
                # like an error.
                pass
          '')
        (pkgs.writeShellScriptBin "client-lease" ''
          if [ "$1" = bound ]; then
            ip address add "$ip/$mask" dev "$interface"
            echo "router=''${router:-none}" > /tmp/lease
          fi
        '')
      ];
      # Written like Windows would save it.
      systemd.tmpfiles.rules = ["f /boot/firmware/wifi-password.txt - - - - test password\\r\\n"];
    };
  };

  testScript = ''
    client = "ip netns exec client "


    def wait_for_network(interface):
        bridge.wait_until_succeeds(
            f"hostapd_cli -i {interface} status | grep state=ENABLED", timeout=30
        )


    def wait_for_client():
        bridge.wait_until_succeeds(client + "ping -c 1 -W 1 10.10.10.10", timeout=60)


    start_all()
    rov.wait_for_unit("dnsmasq.service")
    bridge.wait_for_unit("hostapd.service")
    # Events from booting would delay noticing that a radio was unplugged.
    bridge.succeed("udevadm settle")

    # Another network namespace hides a radio from the bridge, like unplugging it.
    bridge.succeed("ip netns add client", "ip netns add unplugged")
    bridge.succeed("iw phy $(cat /sys/class/net/client/phy80211/name) set netns name client")
    adapter = bridge.succeed("basename /sys/class/net/wlan*").strip()
    phy = bridge.succeed(f"cat /sys/class/net/{adapter}/phy80211/name").strip()
    bridge.succeed(f"iw phy {phy} set netns name unplugged")

    mac = bridge.succeed("cat /sys/class/net/eth0/address").strip()
    ssid = "Manafish-" + mac.replace(":", "")[-4:].upper()

    with subtest("the onboard Wi-Fi is used without an adapter"):
        wait_for_network("onboard")

    with subtest("the bridge gets an address from the ROV"):
        bridge.wait_until_succeeds("ip -4 address show br0 | grep 10.10.10.", timeout=60)

    with subtest("a Wi-Fi client gets an address from the ROV and reaches it"):
        bridge.succeed(
            client + "ip link set lo up",
            f"wpa_passphrase {ssid} 'test password' > /tmp/client.conf",
            client + "wpa_supplicant -B -i client -c /tmp/client.conf",
        )
        bridge.wait_until_succeeds(client + f"iw dev client link | grep 'SSID: {ssid}'", timeout=30)
        bridge.succeed(client + "busybox udhcpc -i client -n -q -t 10 -s $(command -v client-lease)")
        bridge.succeed(client + "ip -4 address show client | grep 10.10.10.")
        bridge.succeed(client + "ping -c 3 10.10.10.10")
        bridge.succeed("grep router=none /tmp/lease")

    with subtest("SSH and sudo ask for no password"):
        address = bridge.succeed(
            "ip -4 -o address show br0 | grep -o '10.10.10.[0-9]*' | head -n 1"
        ).strip()
        bridge.succeed(
            client
            + "ssh -n -o BatchMode=yes -o StrictHostKeyChecking=no "
            + f"-o UserKnownHostsFile=/dev/null pi@{address} sudo -n true"
        )

    with subtest("an adapter takes over when it is plugged in"):
        bridge.succeed(f"ip netns exec unplugged iw phy {phy} set netns 1")
        wait_for_network(adapter)
        wait_for_client()

    with subtest("the onboard Wi-Fi takes over when the adapter is removed"):
        bridge.succeed(f"iw phy {phy} set netns name unplugged")
        wait_for_network("onboard")
        wait_for_client()

    with subtest("an adapter that cannot create a network is not used"):
        bridge.succeed("plug-in-client-only-adapter")
        bridge.wait_until_succeeds("journalctl -u hostapd | grep 'so it is not used'", timeout=60)
        wait_for_network("onboard")
        wait_for_client()

    with subtest("the network stays off without a valid password"):
        for password in ["", "short"]:
            bridge.succeed(f"printf '{password}' > /boot/firmware/wifi-password.txt")
            bridge.fail("systemctl restart wifi-settings.service")
            bridge.wait_until_fails("systemctl is-active hostapd.service", timeout=30)
        bridge.succeed("journalctl -u wifi-settings.service | grep -c 'must hold 8 to 63' | grep -x 2")

    with subtest("the network starts once the password is valid"):
        bridge.succeed("printf 'test password' > /boot/firmware/wifi-password.txt")
        bridge.succeed("systemctl start hostapd.service")
        wait_for_network("onboard")

    with subtest("the network stays off with settings that are not valid"):
        for settings in ["country=Norway", "channel=100", "chanel=6"]:
            bridge.succeed(f"echo '{settings}' > /boot/firmware/wifi-settings.txt")
            bridge.fail("systemctl restart wifi-settings.service")
            bridge.succeed(f"journalctl -u wifi-settings.service | grep 'not valid: {settings}'")

    with subtest("the settings on the SD card are used as shipped"):
        bridge.succeed(
            "cp ${./wifi-settings.txt} /boot/firmware/wifi-settings.txt",
            "systemctl start hostapd.service",
        )
        wait_for_network("onboard")
        bridge.succeed("iw dev onboard info | grep 'channel 36 '", "iw reg get | grep 'country NO'")

    with subtest("the network stays off if the country does not allow the channel"):
        bridge.succeed(
            "printf 'country=BO\nchannel=36' > /boot/firmware/wifi-settings.txt",
            "systemctl restart wifi-settings.service",
            "systemctl start --no-block hostapd.service",
        )
        bridge.wait_until_succeeds("iw reg get | grep 'country BO'", timeout=30)
        bridge.wait_until_succeeds("systemctl show hostapd -P NRestarts | grep -v '^0$'", timeout=30)
        bridge.fail("hostapd_cli -i onboard status | grep state=ENABLED")

    with subtest("the country and channel can be changed"):
        # Written like Windows would save it.
        bridge.succeed(
            r"printf '# Home\r\ncountry = gb\r\n\r\nchannel=6' > /boot/firmware/wifi-settings.txt",
            "systemctl restart wifi-settings.service",
            "systemctl start hostapd.service",
        )
        wait_for_network("onboard")
        bridge.succeed("iw dev onboard info | grep 'channel 6 '", "iw reg get | grep 'country GB'")
        wait_for_client()
  '';
}
