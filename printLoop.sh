#! /bin/sh
# Print the test image to one queue over and over until the printer is
# unplugged. For burn in and media tests, not for normal stations.
#
# Started by onAddingPrinter.sh as a transient systemd unit when the card's
# boot partition holds a file named rig-print-loop. Stopped by
# onRemovingPrinter.sh when the printer is unplugged, and by resetRig.sh.
# Turn it on or off from a Mac with: ./update-sd-card.sh --loop | --no-loop
#
# Usage: printLoop.sh <queue> [flag file]
#
# One sheet at a time: send a job, wait for the queue to drain, send the next.
# CUPS never holds more than one job, so an unplug stops it within a sheet and
# nothing piles up. Stops when the queue is gone (unplug), the flag file is
# gone, or the flag file holds a number and that many sheets have been sent.
# Output goes to the journal: journalctl -u 'print-loop-*'

QUEUE="$1"
FLAG="${2:-/boot/firmware/rig-print-loop}"
IMAGE="/home/pi/testImage.jpg"
# A job that sits this long is stuck (paper out, printer error). It is
# cancelled so the loop carries on once the printer is sorted out.
STALL_SECONDS=600

if [ -z "$QUEUE" ]; then
	echo "printLoop.sh: no queue name given" >&2
	exit 1
fi

LIMIT="$(tr -dc '0-9' < "$FLAG" 2>/dev/null)"
sent=0
echo "print loop on $QUEUE, limit: ${LIMIT:-none}"

while lpstat -p "$QUEUE" >/dev/null 2>&1; do
	if [ ! -e "$FLAG" ]; then
		echo "$FLAG is gone, stopping"
		break
	fi
	if [ -n "$LIMIT" ] && [ "$sent" -ge "$LIMIT" ]; then
		echo "sent $sent sheets, limit reached"
		break
	fi

	# A failed job stops the queue (CUPS default error policy). Wake it up so
	# the next sheet goes out instead of waiting for someone to notice.
	if lpstat -p "$QUEUE" 2>/dev/null | grep -q disabled; then
		echo "$QUEUE was disabled, enabling it"
		cupsenable "$QUEUE" 2>/dev/null
	fi

	job="$(lp -d "$QUEUE" "$IMAGE" 2>&1 | sed -n 's/^request id is \([^ ]*\).*/\1/p')"
	if [ -z "$job" ]; then
		echo "lp to $QUEUE failed, trying again in 5 seconds"
		sleep 5
		continue
	fi
	sent=$((sent + 1))
	echo "sheet $sent: $job"

	# Wait for this sheet to finish before sending the next. Bail out promptly
	# if the queue is removed (printer unplugged).
	waited=0
	while lpstat -o "$QUEUE" 2>/dev/null | grep -q .; do
		lpstat -p "$QUEUE" >/dev/null 2>&1 || break
		if [ "$waited" -ge "$STALL_SECONDS" ]; then
			echo "$job stuck for $STALL_SECONDS seconds, cancelling it"
			cancel -x "$job" 2>/dev/null
			cupsenable "$QUEUE" 2>/dev/null
			break
		fi
		sleep 2
		waited=$((waited + 2))
	done
	sleep 1
done

echo "print loop on $QUEUE finished, $sent sheets sent"
