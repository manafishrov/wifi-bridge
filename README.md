# Manafish Wi-Fi bridge

NixOS image for a Raspberry Pi 4 that puts the Manafish ROV on a Wi-Fi network.
Plug the ROV's tether into the Pi instead of a computer, and control the ROV
from any computer, phone or tablet on that network. Plugging the tether straight
into a computer still works as before.

The Pi only joins the Wi-Fi and the tether into one network. The ROV hands out
the addresses, so the app connects to the same address as over the cable.

## Hardware

- Raspberry Pi 4 with an SD card and a power supply.
- Optional, for longer range: a USB Wi-Fi adapter with external antennas and a
  MediaTek MT7612U chip, such as the Alfa AWUS036ACM.

The Pi uses its own Wi-Fi, and switches to the adapter while one is plugged in. It
ignores adapters that cannot create a network.

Wi-Fi does not work through water. Keep the Pi at the surface end of the tether,
with its Wi-Fi high and in clear view of the device you control from.

## Install

Download the `.img.zst` file from the
[releases page](https://github.com/manafishrov/wifi-bridge/releases) and write it
to the SD card with [Raspberry Pi Imager](https://www.raspberrypi.com/software/):
choose "Use custom" as the operating system, and skip its settings. Then set the
password as described below.

## Set the password

The network stays off until you set a password. Anyone on the network can control
the ROV, so choose one that is hard to guess:

1. Put the SD card in a computer and open the `FIRMWARE` drive.
2. Write a password in `wifi-password.txt`: 8 to 63 letters, digits or symbols
   from the English keyboard.
3. Put the card in the Pi and start it.

Change the password the same way. If the network does not show up, check that the
password follows these rules.

## Connect

Join the network called `Manafish-` and four characters, which are different for
each Pi. Then enter the ROV's address, `10.10.10.10`, in the app. The network has
no internet, so stay connected if the device warns about it.

For a shell on the Pi, run this command. It asks for no password. The options are
needed because the Pi gets a new SSH key every time it starts:

```sh
ssh -o UserKnownHostsFile=/dev/null -o StrictHostKeyChecking=no pi@manafish-wifi.local
```

To turn the Pi off, just unplug it. It never writes to the SD card.

## Change the country or channel

The network uses 5 GHz channel 36 with the rules for Norway. To change this, edit
`wifi-settings.txt` on the `FIRMWARE` drive, next to the password:

- `country`: the two-letter code of the country you are in, such as `SE` for Sweden
  or `GB` for the United Kingdom.
- `channel`: `36`, `40`, `44` or `48` for 5 GHz, or `1`, `6` or `11` for 2.4 GHz.
  2.4 GHz usually reaches further, but is more crowded and can disturb Bluetooth
  controllers.

The network stays off if the settings are not valid, or if the country does not
allow the channel.

Check that you may use the channel outdoors in your country. Norway allows channels
36 to 48 outdoors, but not when the Pi or its antenna is mounted on a fixed
installation or the outside of a vehicle.

## Build the SD image

Building needs Nix on aarch64-linux, or a builder for it:

```sh
nix build .
```

The zstd-compressed image is written to `result/sd-image/`. Find the SD card with
`lsblk` (Linux) or `diskutil list` (macOS), unmount it, and write the image:

```sh
zstd -dc result/sd-image/*.zst | sudo dd of=/dev/XXX bs=4M status=progress conv=fsync
```

## Test

```sh
nix flake check
```

This connects a simulated Wi-Fi client through the bridge to a stand-in ROV in
virtual machines.

## Release

Push a `vX.Y.Z` tag, or `vX.Y.Z-rc.N` for a release candidate. CI builds the image
and puts it in a draft GitHub release. Test that image on a real Pi and ROV, then
publish the release.

## License

[AGPL-3.0-or-later](LICENSE)
