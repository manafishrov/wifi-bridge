# Connects a simulated Wi-Fi client through the bridge to a stand-in ROV.
{
  name = "wifi-bridge";
  globalTimeout = 300;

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

      # The test network is on eth1. wlan0 is the access point, and wlan1
      # becomes the client.
      networking.bridges.br0.interfaces = lib.mkForce ["eth1"];
      networking.interfaces.eth1.ipv4.addresses = lib.mkForce [];
      networking.interfaces.eth1.ipv6.addresses = lib.mkForce [];
      boot.kernelModules = ["mac80211_hwsim"];
      environment.systemPackages = [
        pkgs.iw
        pkgs.wpa_supplicant
        (lib.lowPrio pkgs.busybox)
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

    start_all()
    rov.wait_for_unit("dnsmasq.service")
    bridge.wait_for_unit("hostapd.service")
    bridge.wait_until_succeeds("hostapd_cli status | grep state=ENABLED", timeout=30)

    mac = bridge.succeed("cat /sys/class/net/eth0/address").strip()
    ssid = "Manafish-" + mac.replace(":", "")[-4:].upper()

    with subtest("the bridge gets an address from the ROV"):
        bridge.wait_until_succeeds("ip -4 address show br0 | grep 10.10.10.", timeout=60)

    with subtest("a Wi-Fi client gets an address from the ROV and reaches it"):
        bridge.succeed(
            "ip netns add client",
            "iw phy $(cat /sys/class/net/wlan1/phy80211/name) set netns name client",
            client + "ip link set lo up",
            f"wpa_passphrase {ssid} 'test password' > /tmp/client.conf",
            client + "wpa_supplicant -B -i wlan1 -c /tmp/client.conf",
        )
        bridge.wait_until_succeeds(client + f"iw dev wlan1 link | grep 'SSID: {ssid}'", timeout=30)
        bridge.succeed(client + "busybox udhcpc -i wlan1 -n -q -t 10 -s $(command -v client-lease)")
        bridge.succeed(client + "ip -4 address show wlan1 | grep 10.10.10.")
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

    with subtest("the network comes back after the adapter is replugged"):
        bridge.succeed("pkill wpa_supplicant", "ip netns delete client", "modprobe -r mac80211_hwsim")
        bridge.wait_until_fails("systemctl is-active hostapd.service", timeout=30)
        bridge.succeed("modprobe mac80211_hwsim")
        bridge.wait_until_succeeds("hostapd_cli status | grep state=ENABLED", timeout=30)

    with subtest("the network stays off without a valid password"):
        for password in ["", "short"]:
            bridge.succeed(f"printf '{password}' > /boot/firmware/wifi-password.txt")
            bridge.fail("systemctl restart wifi-password.service")
            bridge.wait_until_fails("systemctl is-active hostapd.service", timeout=30)
        bridge.succeed("journalctl -u wifi-password.service | grep -c 'must hold 8 to 63' | grep -x 2")

    with subtest("the network starts once the password is valid"):
        bridge.succeed("printf 'test password' > /boot/firmware/wifi-password.txt")
        bridge.succeed("systemctl start hostapd.service")
        bridge.wait_until_succeeds("hostapd_cli status | grep state=ENABLED", timeout=30)
  '';
}
