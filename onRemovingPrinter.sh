#! /bin/sh
# Runs from udev (test.rules) when a supported printer is unplugged. Stops the
# print loop for it, if one is running (see printLoop.sh), then removes its
# CUPS queue. Stopping first keeps a new job from racing the removal.

# remove_queue <queue name>
remove_queue() {
	systemctl stop "print-loop-$1" 2>/dev/null
	lpadmin -x "$1"
}

if [ "${PRODUCT}" = "4a9/32db/1" ]; then
	tempDevName="Canon_SELPHY_CP1300${DEVNAME}"
	tempDevName=$(echo "$tempDevName"|sed 's/\//_/g')
	remove_queue "$tempDevName"
fi

if [ "${PRODUCT}" = "4a9/3302/1" ]; then
	tempDevName="Canon_SELPHY_CP1500${DEVNAME}"
	tempDevName=$(echo "$tempDevName"|sed 's/\//_/g')
	remove_queue "$tempDevName"
fi

if [ "${PRODUCT}" = "1452/9201/100" ]; then
	tempDevName="DNP_QW410${DEVNAME}"
	tempDevName=$(echo "$tempDevName"|sed 's/\//_/g')
	remove_queue "$tempDevName"
fi
