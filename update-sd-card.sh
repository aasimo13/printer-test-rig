#!/bin/bash
# Put this checkout's station scripts on an installed station's SD card, from
# a Mac, without booting the station. Also turns "print over and over" on or
# off for that card.
#
#   ./update-sd-card.sh                 card in the built in reader
#   ./update-sd-card.sh --loop          also turn on print over and over
#   ./update-sd-card.sh --loop 25       ... and stop after 25 sheets
#   ./update-sd-card.sh --no-loop       turn print over and over off
#   ./update-sd-card.sh --disk disk5    card in a USB reader (see: diskutil list)
#   ./update-sd-card.sh --no-eject      leave the card mounted when done
#
# Shut the station down with "sudo poweroff" before pulling its card. Needs
# e2fsprogs (brew install e2fsprogs) and your Mac password, because macOS can't
# mount the card's Linux partition and the files go in with debugfs.
#
# Copies what update.sh copies (scripts, PPDs, test image, udev rule), not the
# systemd services. For those, or a new Gutenprint, run update.sh or setup.sh
# on the station. The station's own copy of this folder (~/printer-test-rig)
# is not touched; "git pull" there catches it up.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ORIG_ARGS="$*"
FLAG_NAME="rig-print-loop"
MAX_CARD_BYTES=$((300 * 1000 * 1000 * 1000))
DISK=""
LOOP=""        # "" leave alone, on, off
LOOP_LIMIT=""
EJECT=1
SUDO=""
WORK=""
KEEPALIVE=""

HOME_FILES="onAddingPrinter.sh onRemovingPrinter.sh printLoop.sh removeAnyPrinterQueue.sh resetRig.sh wifiPowerSaveOff.sh Canon_SELPHY_CP1300.ppd Canon_SELPHY_CP1500.ppd Dai_Nippon_Printing_DP-QW410.ppd testImage.jpg"

die() {
    echo "ERROR: $*" >&2
    exit 1
}

usage() {
    sed -n '2,/^$/p' "$0" | sed 's/^# \{0,1\}//'
}

cleanup() {
    if [ -n "$KEEPALIVE" ]; then
        kill "$KEEPALIVE" 2>/dev/null || true
        wait "$KEEPALIVE" 2>/dev/null || true
    fi
    [ -z "$WORK" ] || rm -rf "$WORK"
}
trap cleanup EXIT

while [ $# -gt 0 ]; do
    case "$1" in
        --disk) [ $# -ge 2 ] || die "--disk needs a name like disk4"; DISK="$2"; shift ;;
        --loop)
            LOOP=on
            if [ $# -ge 2 ] && [[ "$2" =~ ^[0-9]+$ ]]; then
                LOOP_LIMIT="$2"
                shift
            fi
            ;;
        --no-loop) LOOP=off ;;
        --no-eject) EJECT=0 ;;
        -h|--help) usage; exit 0 ;;
        *) die "Unknown option: $1" ;;
    esac
    shift
done
[ "$LOOP_LIMIT" != "0" ] || die "--loop 0 would print nothing. Use --no-loop to turn the loop off."

E2=""
for dir in "$(brew --prefix e2fsprogs 2>/dev/null || true)/sbin" /opt/homebrew/opt/e2fsprogs/sbin /usr/local/opt/e2fsprogs/sbin; do
    if [ -x "$dir/debugfs" ]; then
        E2="$dir"
        break
    fi
done
[ -n "$E2" ] || die "Needs e2fsprogs. Install it with: brew install e2fsprogs"

for f in $HOME_FILES test.rules; do
    [ -f "$SCRIPT_DIR/$f" ] || die "$f is missing from $SCRIPT_DIR."
done

disk_val() {
    diskutil info -plist "$1" 2>/dev/null | plutil -extract "$2" raw -o - - 2>/dev/null || true
}

# Refuses anything that is not plainly an SD card. The wrong disk here means
# writing into somebody's drive.
pick_disk() {
    local d proto found="" count=0 bytes
    if [ -n "$DISK" ]; then
        DISK="${DISK#/dev/}"
        DISK="${DISK#r}"
        [[ "$DISK" =~ ^disk[0-9]+$ ]] || die "--disk wants a whole disk like disk4, not a partition."
    else
        for d in $(diskutil list -plist | plutil -extract WholeDisks json -o - - | tr -d '[]"' | tr ',' ' '); do
            if [ "$(disk_val "$d" BusProtocol)" = "Secure Digital" ]; then
                found="$found $d"
                count=$((count + 1))
            fi
        done
        [ "$count" -ge 1 ] || die "No SD card found in the built in reader. Put the card in. For a USB card reader use --disk (see: diskutil list)."
        [ "$count" -eq 1 ] || die "More than one SD card found:$found. Pick one with --disk."
        DISK="${found# }"
    fi

    proto="$(disk_val "$DISK" BusProtocol)"
    bytes="$(disk_val "$DISK" TotalSize)"
    [ -n "$bytes" ] || die "$DISK does not exist. See: diskutil list"
    case "$proto" in
        "Secure Digital") ;;
        USB) [ "$(disk_val "$DISK" Internal)" = false ] || die "$DISK is an internal disk." ;;
        "Disk Image") [ "${RIG_UPDATE_ALLOW_IMAGE:-0}" = 1 ] || die "$DISK is a disk image, not a card." ;;
        *) die "$DISK is not an SD card (it is on $proto)." ;;
    esac
    [ "$bytes" -le "$MAX_CARD_BYTES" ] || die "$DISK is $((bytes / 1000000000)) GB, too big to be a station card."
    if diskutil list "$DISK" | grep -Eq 'Apple_APFS|Apple_HFS|Apple_CoreStorage|Apple_Boot'; then
        die "$DISK has a Mac volume on it. Not touching it."
    fi
    [ "$(disk_val "${DISK}s2" Content)" = Linux ] || die "$DISK has no Linux partition. Is this a Raspberry Pi card?"
}

# Raw access to the Linux partition. Sets SUDO when this user can't open it.
get_access() {
    local dev="/dev/r${DISK}s2"
    SUDO=""
    [ -w "$dev" ] && return
    SUDO="sudo"
    if ! sudo -n true 2>/dev/null; then
        [ -t 0 ] || die "This needs your Mac password. Run it yourself in Terminal: cd $SCRIPT_DIR && ./$(basename "$0") $ORIG_ARGS"
        echo "Writing the card's Linux partition needs your Mac password."
        sudo -v || die "No admin access."
    fi
    ( while kill -0 $$ 2>/dev/null; do sudo -n -v 2>/dev/null || exit; sleep 60; done ) &
    KEEPALIVE=$!
}

fs_cat() { $SUDO "$E2/debugfs" -R "cat $1" "$FS" 2>/dev/null; }
fs_stat() { $SUDO "$E2/debugfs" -R "stat $1" "$FS" 2>/dev/null; }
fs_mode() { fs_stat "$1" | sed -n 's/.*Mode:  \([0-7]*\).*/\1/p' | head -n 1; }

# Queues "replace this file" for one debugfs run. $3 mode, $4 uid, $5 gid.
put_file() {
    local src="$1" path="$2"
    printf 'rm %s\nwrite %s %s\nsif %s mode 010%s\nsif %s uid %s\nsif %s gid %s\n' \
        "$path" "$src" "$path" "$path" "$3" "$path" "$4" "$path" "$5" >> "$WORK/cmds"
}

# The boot partition is FAT, so the Mac can mount it. Mounts it when it isn't.
boot_mount() {
    BOOT="$(disk_val "${DISK}s1" MountPoint)"
    if [ -z "$BOOT" ]; then
        diskutil mount "${DISK}s1" >/dev/null 2>&1 || die "Could not mount the card's boot partition."
        BOOT="$(disk_val "${DISK}s1" MountPoint)"
    fi
    [ -n "$BOOT" ] || die "Could not find where the card's boot partition is mounted."
    [ -f "$BOOT/cmdline.txt" ] || die "$BOOT is not a Raspberry Pi boot partition."
}

set_loop() {
    local flag="$BOOT/$FLAG_NAME"
    case "$LOOP" in
        on)
            if [ -n "$LOOP_LIMIT" ]; then
                printf '%s\n' "$LOOP_LIMIT" > "$flag"
                echo "Print over and over: ON, stops after $LOOP_LIMIT sheets."
            else
                : > "$flag"
                echo "Print over and over: ON, until the printer is unplugged."
            fi
            ;;
        off)
            rm -f "$flag"
            echo "Print over and over: OFF, one test print per plug-in."
            ;;
        "")
            if [ -f "$flag" ]; then
                local n
                n="$(tr -dc '0-9' < "$flag")"
                echo "Print over and over is ON on this card${n:+, stops after $n sheets} (--no-loop turns it off)."
            else
                echo "Print over and over is OFF on this card (--loop turns it on)."
            fi
            ;;
    esac
    find "$BOOT" -name '._*' -delete 2>/dev/null || true
    sync
}

write_root() {
    local f mode uid gid passwd
    passwd="$(fs_cat /etc/passwd)"
    [ -n "$passwd" ] || die "Could not read the card's Linux partition. Is this a Raspberry Pi card?"
    uid="$(echo "$passwd" | awk -F: '$1 == "pi" { print $3; exit }')"
    gid="$(echo "$passwd" | awk -F: '$1 == "pi" { print $4; exit }')"
    [ -n "$uid" ] && [ -n "$gid" ] || die "The card has no user named pi. The program only works with pi."
    [ -n "$(fs_mode /home/pi/onAddingPrinter.sh)" ] \
        || die "The program is not installed on this card. If it is a fresh card, it installs itself on first boot from what prep-sd-card.sh staged; put it in the Pi instead."

    : > "$WORK/cmds"
    for f in $HOME_FILES; do
        case "$f" in
            *.sh) mode=0755 ;;
            *) mode=0644 ;;
        esac
        put_file "$SCRIPT_DIR/$f" "/home/pi/$f" "$mode" "$uid" "$gid"
    done
    put_file "$SCRIPT_DIR/test.rules" /etc/udev/rules.d/test.rules 0644 0 0

    echo "=== Writing the program to the card's Linux partition ==="
    $SUDO "$E2/debugfs" -w -f "$WORK/cmds" "$FS" >/dev/null 2>&1 || true

    for f in $HOME_FILES; do
        fs_cat "/home/pi/$f" | cmp -s - "$SCRIPT_DIR/$f" || die "/home/pi/$f on the card does not match. Run this again."
        fs_stat "/home/pi/$f" | grep -q "User: *$uid   Group: *$gid" || die "/home/pi/$f on the card is not owned by pi. Run this again."
        case "$f" in
            *.sh) [ "$(fs_mode "/home/pi/$f")" = 0755 ] || die "/home/pi/$f on the card is not executable. Run this again." ;;
        esac
    done
    fs_cat /etc/udev/rules.d/test.rules | cmp -s - "$SCRIPT_DIR/test.rules" || die "test.rules on the card does not match. Run this again."
    local rc=0
    $SUDO "$E2/e2fsck" -fn "$FS" >/dev/null 2>&1 || rc=$?
    [ "$rc" -le 1 ] || die "The card's Linux partition failed its check after the write. Don't boot it, run this again."
    echo "$(echo "$HOME_FILES" | wc -w | tr -d ' ') files in /home/pi and the udev rule match this checkout."
}

pick_disk
WORK="$(mktemp -d)"
chmod 700 "$WORK"
FS="/dev/r${DISK}s2"

boot_mount
STATION="$(sed -n 's/^hostname:[[:space:]]*//p' "$BOOT/user-data" 2>/dev/null | head -n 1)"
echo "=== Card: $DISK${STATION:+ ($STATION)} ==="
if [ -n "$(git -C "$SCRIPT_DIR" status --porcelain --untracked-files=no 2>/dev/null)" ]; then
    echo "NOTE: uncommitted changes in $SCRIPT_DIR are going on the card."
fi
set_loop

get_access
# The Linux partition is never mounted on a Mac, but unmount the boot one so
# nothing else writes to the card while debugfs has it open.
diskutil unmount "${DISK}s1" >/dev/null 2>&1 || die "Could not unmount the card's boot partition."
write_root

if [ "$EJECT" = 1 ]; then
    diskutil eject "$DISK" >/dev/null 2>&1 || true
    echo "Card ejected."
else
    diskutil mount "${DISK}s1" >/dev/null 2>&1 || true
fi
echo ""
echo "=== Card updated${STATION:+ for $STATION} ==="
echo "Put it in the Pi and plug in power. No install needed."
