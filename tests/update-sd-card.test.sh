#!/bin/bash
# Tests for update-sd-card.sh against a fake installed card built from a disk
# image. Needs a Mac with e2fsprogs, no SD card and no password.
#   bash tests/update-sd-card.test.sh
#
# Not covered: a real card in the reader, which needs root.

set -u

REPO="$(cd "$(dirname "$0")/.." && pwd)"
UPDATE="$REPO/update-sd-card.sh"
E2=""
for dir in /opt/homebrew/opt/e2fsprogs/sbin /usr/local/opt/e2fsprogs/sbin; do
    [ -x "$dir/debugfs" ] && E2="$dir" && break
done
if [ "$(uname)" != Darwin ] || [ -z "$E2" ]; then
    echo "SKIP: needs macOS with e2fsprogs (brew install e2fsprogs)"
    exit 0
fi

WORK="$(cd "$(mktemp -d)" && pwd -P)"
cleanup() {
    hdiutil info | awk -v work="$WORK/" '
        /^image-path/ { ours = index($0, work) > 0 }
        ours && /^\/dev\/disk[0-9]+[[:space:]]/ { print $1 }
    ' | while read -r dev; do
        hdiutil detach "$dev" -force >/dev/null 2>&1
    done
    rm -rf "$WORK"
}
trap cleanup EXIT
PASS=0
FAIL=0
P1_START=16384
P1_SIZE=131072
P2_START=147456
CARD_MB=200

ok() { PASS=$((PASS + 1)); echo "ok    $1"; }
bad() { FAIL=$((FAIL + 1)); echo "FAIL  $1"; }
check() { if eval "$2"; then ok "$1"; else bad "$1"; fi; }
le32() {
    # shellcheck disable=SC2059
    printf "$(printf '\\x%02x\\x%02x\\x%02x\\x%02x' $(($1 & 255)) $((($1 >> 8) & 255)) $((($1 >> 16) & 255)) $((($1 >> 24) & 255)))"
}
rootcat() { "$E2/debugfs" -R "cat $1" "/dev/r${DISK}s2" 2>/dev/null; }
rootstat() { "$E2/debugfs" -R "stat $1" "/dev/r${DISK}s2" 2>/dev/null; }
bootfile() {
    # Mount, read one file, unmount. $1 file name, prints its contents or MISSING.
    local m
    diskutil mount "${DISK}s1" >/dev/null 2>&1
    m="$(diskutil info -plist "${DISK}s1" | plutil -extract MountPoint raw -o - -)"
    if [ -f "$m/$1" ]; then cat "$m/$1"; else echo MISSING; fi
    diskutil unmount "${DISK}s1" >/dev/null 2>&1
}

# build_card <installed: 1|0>  Makes a two partition image and attaches it. Sets DISK.
build_card() {
    local card="$WORK/card$1.img" p2_size root="$WORK/root$1" dev
    p2_size=$((CARD_MB * 2048 - P2_START))
    dd if=/dev/null of="$card" bs=1m seek="$CARD_MB" 2>/dev/null
    {
        printf '\x00\x00\x00\x00\x0c\x00\x00\x00'; le32 "$P1_START"; le32 "$P1_SIZE"
        printf '\x00\x00\x00\x00\x83\x00\x00\x00'; le32 "$P2_START"; le32 "$p2_size"
    } | dd of="$card" bs=1 seek=446 conv=notrunc 2>/dev/null
    printf '\x55\xaa' | dd of="$card" bs=1 seek=510 conv=notrunc 2>/dev/null

    mkdir -p "$root/etc/udev/rules.d" "$root/home/pi"
    printf 'root:x:0:0:root:/root:/bin/bash\npi:x:1000:1000:,,,:/home/pi:/bin/bash\n' > "$root/etc/passwd"
    if [ "$1" = 1 ]; then
        echo "#! /bin/sh" > "$root/home/pi/onAddingPrinter.sh"
        echo "old rule" > "$root/etc/udev/rules.d/test.rules"
        echo "old image" > "$root/home/pi/testImage.jpg"
        chmod 755 "$root/home/pi/onAddingPrinter.sh"
    fi
    dd if=/dev/null of="$WORK/root.img" bs=512 seek="$p2_size" 2>/dev/null
    "$E2/mke2fs" -q -t ext4 -b 4096 -L rootfs -d "$root" "$WORK/root.img"
    dd if="$WORK/root.img" of="$card" bs=1m seek=$((P2_START / 2048)) conv=notrunc 2>/dev/null
    rm "$WORK/root.img"

    dev="$(hdiutil attach -imagekey diskimage-class=CRawDiskImage -nomount "$card" | awk 'NR == 1 { print $1 }')"
    DISK="${dev#/dev/}"
    diskutil eraseVolume "MS-DOS FAT32" BOOTFS "${DISK}s1" >/dev/null
    mkdir -p "$WORK/mnt$1"
    diskutil unmount "${DISK}s1" >/dev/null 2>&1
    diskutil mount nobrowse -mountPoint "$WORK/mnt$1" "${DISK}s1" >/dev/null
    echo "console=tty1 root=PARTUUID=0-02 rootwait" > "$WORK/mnt$1/cmdline.txt"
    printf '#cloud-config\nhostname: PR-TEST-RIG-9\nusers:\n- name: pi\n' > "$WORK/mnt$1/user-data"
    diskutil unmount "${DISK}s1" >/dev/null
}

echo "Building a fake installed card..."
build_card 1
export RIG_UPDATE_ALLOW_IMAGE=1

check "guard: disk image refused without the test switch" \
    "RIG_UPDATE_ALLOW_IMAGE=0 bash '$UPDATE' --disk '$DISK' 2>&1 | grep -q 'disk image'"
check "guard: --loop 0 refused" "bash '$UPDATE' --disk '$DISK' --loop 0 2>&1 | grep -q 'print nothing'"
check "guard: partition name refused" "bash '$UPDATE' --disk '${DISK}s2' 2>&1 | grep -q 'whole disk'"

OUT="$(bash "$UPDATE" --disk "$DISK" --no-eject 2>&1)"; RC=$?
check "update: runs clean" "[ $RC = 0 ]"
check "update: names the station" "echo \"\$OUT\" | grep -q 'PR-TEST-RIG-9'"
check "update: says the loop is off" "echo \"\$OUT\" | grep -q 'is OFF'"
diskutil unmount "${DISK}s1" >/dev/null 2>&1
for f in onAddingPrinter.sh onRemovingPrinter.sh printLoop.sh removeAnyPrinterQueue.sh resetRig.sh wifiPowerSaveOff.sh \
         Canon_SELPHY_CP1300.ppd Canon_SELPHY_CP1500.ppd Dai_Nippon_Printing_DP-QW410.ppd testImage.jpg; do
    check "update: /home/pi/$f matches the repo" "rootcat /home/pi/$f | cmp -s - '$REPO/$f'"
    check "update: /home/pi/$f owned by pi" "rootstat /home/pi/$f | grep -q 'User:  1000   Group:  1000'"
done
check "update: scripts are 0755" "rootstat /home/pi/printLoop.sh | grep -q 'Mode:  0755'"
check "update: data files are 0644" "rootstat /home/pi/testImage.jpg | grep -q 'Mode:  0644'"
check "update: udev rule matches the repo" "rootcat /etc/udev/rules.d/test.rules | cmp -s - '$REPO/test.rules'"
check "update: udev rule owned by root" "rootstat /etc/udev/rules.d/test.rules | grep -q 'User:     0   Group:     0'"
check "update: filesystem is clean" "'$E2/e2fsck' -fn '/dev/r${DISK}s2' >/dev/null 2>&1; [ \$? -le 1 ]"
check "update: no loop flag on the boot partition" "[ \"\$(bootfile rig-print-loop)\" = MISSING ]"

OUT="$(bash "$UPDATE" --disk "$DISK" --no-eject --loop 2>&1)"; RC=$?
check "loop on: runs clean" "[ $RC = 0 ]"
check "loop on: says so" "echo \"\$OUT\" | grep -q 'ON, until the printer is unplugged'"
check "loop on: empty flag file on the boot partition" "[ \"\$(bootfile rig-print-loop)\" = '' ]"

OUT="$(bash "$UPDATE" --disk "$DISK" --no-eject --loop 25 2>&1)"; RC=$?
check "loop 25: runs clean" "[ $RC = 0 ]"
check "loop 25: says so" "echo \"\$OUT\" | grep -q 'stops after 25 sheets'"
check "loop 25: flag file holds 25" "[ \"\$(bootfile rig-print-loop)\" = 25 ]"

OUT="$(bash "$UPDATE" --disk "$DISK" --no-eject 2>&1)"; RC=$?
check "status: reports loop on with 25" "echo \"\$OUT\" | grep -q 'is ON on this card, stops after 25 sheets'"

OUT="$(bash "$UPDATE" --disk "$DISK" --no-eject --no-loop 2>&1)"; RC=$?
check "loop off: runs clean" "[ $RC = 0 ]"
check "loop off: says so" "echo \"\$OUT\" | grep -q 'OFF, one test print'"
check "loop off: flag file gone" "[ \"\$(bootfile rig-print-loop)\" = MISSING ]"

OUT="$(bash "$UPDATE" --disk "$DISK" 2>&1)"; RC=$?
check "eject: runs clean" "[ $RC = 0 ]"
check "eject: card is gone" "! diskutil info '$DISK' >/dev/null 2>&1"

echo "Building a fake card without the program..."
build_card 0
OUT="$(bash "$UPDATE" --disk "$DISK" --no-eject --loop 2>&1)"; RC=$?
check "fresh card: refused" "[ $RC != 0 ] && echo \"\$OUT\" | grep -q 'not installed'"
diskutil unmount "${DISK}s1" >/dev/null 2>&1
check "fresh card: nothing written" "[ -z \"\$(rootcat /home/pi/printLoop.sh)\" ]"
hdiutil detach "/dev/$DISK" >/dev/null 2>&1

echo ""
echo "$PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]
