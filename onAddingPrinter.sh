#! /bin/sh
# Runs from udev (test.rules) when a supported printer is plugged in. Makes a
# CUPS queue for it and prints the test image once.
#
# If the card's boot partition holds a file named rig-print-loop, it keeps
# printing instead, sheet after sheet, until the printer is unplugged. See
# printLoop.sh. Turn that on from a Mac with: ./update-sd-card.sh --loop

IMAGE="/home/pi/testImage.jpg"
LOOP_FLAG="/boot/firmware/rig-print-loop"
[ -e "$LOOP_FLAG" ] || LOOP_FLAG="/boot/rig-print-loop"

# make_queue <queue name> <gutenprint driver> <ppd>
make_queue() {
	lpadmin -p "$1" -E -v "gutenprint53+usb://$2/${ID_SERIAL_SHORT}" -P "/home/pi/$3"
	lpoptions -p "$1" -o StpiShrinkOutput=Expand
	lpoptions -p "$1" -o StpBorderless=True
}

# start_printing <queue name>
start_printing() {
	if [ -e "$LOOP_FLAG" ]; then
		# udev kills anything a RUN+= rule leaves running, so the loop goes in
		# its own transient systemd unit that outlives this script.
		# onRemovingPrinter.sh stops the same unit on unplug. A unit left over
		# from an earlier plug-in would block the new one, so clear it first.
		unit="print-loop-$1"
		systemctl stop "$unit" 2>/dev/null
		systemctl reset-failed "$unit" 2>/dev/null
		systemd-run --no-block --collect --unit="$unit" /home/pi/printLoop.sh "$1" "$LOOP_FLAG"
	else
		lp -d "$1" "$IMAGE"
	fi
}

if [ "${ID_MODEL}" = "SELPHY_CP1300" ]; then
	tempDevName="Canon_SELPHY_CP1300${DEVNAME}"
	tempDevName=$(echo "$tempDevName"|sed 's/\//_/g')
	make_queue "$tempDevName" canon-cp1300 Canon_SELPHY_CP1300.ppd
	start_printing "$tempDevName"
fi

if [ "${ID_MODEL}" = "SELPHY_CP1500" ]; then
	tempDevName="Canon_SELPHY_CP1500${DEVNAME}"
	tempDevName=$(echo "$tempDevName"|sed 's/\//_/g')
	make_queue "$tempDevName" canon-cp1500 Canon_SELPHY_CP1500.ppd
	start_printing "$tempDevName"
fi

if [ "${PRODUCT}" = "1452/9201/100" ]; then
	tempDevName="DNP_QW410${DEVNAME}"
	tempDevName=$(echo "$tempDevName"|sed 's/\//_/g')
	make_queue "$tempDevName" dnp-qw410 Dai_Nippon_Printing_DP-QW410.ppd
	start_printing "$tempDevName"
fi
