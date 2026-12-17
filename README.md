# Printer Test Rig

Raspberry Pi station that auto prints a test page when a Canon SELPHY CP1300, CP1500, or DNP QW410 is plugged in over USB.

Fresh Pi: `sudo bash setup.sh`, then reboot.
After a `git pull`: `sudo bash update.sh`.

## Print over and over (burn in)

Normal stations print one test page per plug-in. A card can be switched to keep printing, sheet after sheet, until the printer is unplugged. Meant for burn in and media tests. Dye-sub media is not cheap, so put a sheet limit on it unless you really want it to run through the roll.

The switch is a file named `rig-print-loop` on the card's boot partition. If it holds a number, the loop stops after that many sheets. Empty means until unplugged. On the Pi the file is `/boot/firmware/rig-print-loop`, on a Mac with the card in the reader it is `/Volumes/bootfs/rig-print-loop`.

From a Mac with this repo and the card in the reader, which also puts the current scripts on the card:

```bash
./update-sd-card.sh --loop        # until the printer is unplugged
./update-sd-card.sh --loop 25     # stop after 25 sheets
./update-sd-card.sh --no-loop     # back to one print per plug-in
```

On a running station:

```bash
sudo touch /boot/firmware/rig-print-loop     # on
sudo rm /boot/firmware/rig-print-loop        # off, the loop stops after the current sheet
```

The loop sends one job at a time and waits for it to finish, so CUPS never piles up jobs and an unplug stops it within a sheet. A job stuck for 10 minutes (paper out, printer error) is cancelled and the loop carries on. Watch it with `journalctl -f -u 'print-loop-*'`. A reset (below) stops the loop and, with the printer still plugged in, starts it again.

## Update a card without booting it

`update-sd-card.sh` writes this checkout's scripts, PPDs, test image and udev rule straight onto an installed station's SD card from a Mac. Shut the station down with `sudo poweroff`, put its card in the Mac, then:

```bash
./update-sd-card.sh
```

Needs `brew install e2fsprogs` and your Mac password, because macOS can't mount the card's Linux partition. It does not touch the systemd services or Gutenprint, use `update.sh` or `setup.sh` on the station for those. For a USB card reader pass `--disk diskN`. Tests: `bash tests/update-sd-card.test.sh`.

## Station stopped printing? Reset it

Step by step for SSH, updating, and resetting: [STATION-GUIDE.md](STATION-GUIDE.md).

This clears stuck jobs, deletes every printer queue, restarts CUPS, and re detects whatever printer is plugged in. Each connected printer gets a fresh queue and one test print. No reboot needed.

From a Mac with this repo:

```bash
./reset-station.sh pr-test-rig-2.local
```

From any computer (station must have had `update.sh` run once):

```bash
ssh pi@pr-test-rig-2.local sudo /home/pi/resetRig.sh
```

Add `--no-print` to either one to reset without firing a test print.

If it still won't print after a reset, unplug the printer, wait 5 seconds, plug it back in. If that fails, check `/var/log/cups/error_log` on the Pi.
