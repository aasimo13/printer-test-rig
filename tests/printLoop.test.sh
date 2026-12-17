#!/bin/bash
# Tests for printLoop.sh with fake lp/lpstat/cancel/cupsenable on PATH. Runs
# anywhere with sh, no CUPS, no printer. Each sheet takes about 3 seconds
# because the loop's own sleeps are real.
#   bash tests/printLoop.test.sh

set -u

REPO="$(cd "$(dirname "$0")/.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
PASS=0
FAIL=0
ok() { PASS=$((PASS + 1)); echo "ok    $1"; }
bad() { FAIL=$((FAIL + 1)); echo "FAIL  $1"; }
check() { if eval "$2"; then ok "$1"; else bad "$1"; fi; }

# Fake CUPS. State lives in $FAKE: "queue" = the queue exists, "disabled" = it
# is disabled, "pending" = a job is still printing (one lpstat -o shows it,
# then it is done), "sent" = number of lp calls, "calls" = log of everything.
mkdir -p "$WORK/bin"
cat > "$WORK/bin/lp" <<'STUB'
#!/bin/sh
echo "lp $*" >> "$FAKE/calls"
[ -e "$FAKE/queue" ] || { echo "lp: The printer or class does not exist." >&2; exit 1; }
n=$(( $(cat "$FAKE/sent" 2>/dev/null || echo 0) + 1 ))
echo "$n" > "$FAKE/sent"
echo 1 > "$FAKE/pending"
[ -x "$FAKE/after-lp" ] && "$FAKE/after-lp" "$n"
echo "request id is $2-$n (1 file(s))"
STUB
cat > "$WORK/bin/lpstat" <<'STUB'
#!/bin/sh
echo "lpstat $*" >> "$FAKE/calls"
case "$1" in
    -p)
        [ -e "$FAKE/queue" ] || { echo "lpstat: Invalid destination name" >&2; exit 1; }
        if [ -e "$FAKE/disabled" ]; then echo "printer $2 disabled since Thu 01 Jan 1970 -"
        else echo "printer $2 is idle.  enabled since Thu 01 Jan 1970"; fi
        ;;
    -o)
        if [ -e "$FAKE/pending" ]; then
            # Stuck jobs stay pending, normal jobs finish after one look.
            [ -e "$FAKE/stuck" ] || rm -f "$FAKE/pending"
            echo "$2-1   pi   1024   Thu 01 Jan 1970"
        fi
        ;;
esac
STUB
printf '#!/bin/sh\necho "cancel $*" >> "$FAKE/calls"\nrm -f "$FAKE/pending" "$FAKE/stuck"\n' > "$WORK/bin/cancel"
printf '#!/bin/sh\necho "cupsenable $*" >> "$FAKE/calls"\nrm -f "$FAKE/disabled"\n' > "$WORK/bin/cupsenable"
chmod +x "$WORK/bin"/*
export PATH="$WORK/bin:$PATH"

# run_loop <name> <flag contents or MISSING> [setup...]: runs printLoop.sh on queue Q, output in $OUT
run_loop() {
    FAKE="$WORK/$1"
    export FAKE
    mkdir -p "$FAKE"
    touch "$FAKE/queue"
    [ "$2" = MISSING ] || printf '%s' "$2" > "$FAKE/flag"
    OUT="$(sh "$REPO/printLoop.sh" Q "$FAKE/flag" 2>&1)"
    RC=$?
}
sent() { cat "$FAKE/sent" 2>/dev/null || echo 0; }

echo "no queue name..."
OUT="$(sh "$REPO/printLoop.sh" 2>&1)"; RC=$?
check "no queue: exits 1 with a message" "[ $RC = 1 ] && echo \"\$OUT\" | grep -q 'no queue name'"

echo "limit of 3 sheets..."
run_loop limit "3"
check "limit: exits 0" "[ $RC = 0 ]"
check "limit: sent exactly 3" "[ \"\$(sent)\" = 3 ]"
check "limit: says why it stopped" "echo \"\$OUT\" | grep -q 'sent 3 sheets, limit reached'"
check "limit: waited for each sheet before the next" "[ \"\$(grep -c '^lpstat -o Q' \"\$FAKE/calls\")\" -ge 6 ]"

echo "flag removed mid run..."
run_loop_flag() {
    FAKE="$WORK/flagoff"; export FAKE; mkdir -p "$FAKE"; touch "$FAKE/queue"; : > "$FAKE/flag"
    printf '#!/bin/sh\n[ "$1" = 2 ] && rm -f "$FAKE/flag"\nexit 0\n' > "$FAKE/after-lp"; chmod +x "$FAKE/after-lp"
    OUT="$(sh "$REPO/printLoop.sh" Q "$FAKE/flag" 2>&1)"; RC=$?
}
run_loop_flag
check "flag off: exits 0" "[ $RC = 0 ]"
check "flag off: stopped after 2" "[ \"\$(sent)\" = 2 ]"
check "flag off: says the flag is gone" "echo \"\$OUT\" | grep -q 'is gone, stopping'"

echo "printer unplugged mid run..."
FAKE="$WORK/unplug"; export FAKE; mkdir -p "$FAKE"; touch "$FAKE/queue"; : > "$FAKE/flag"
printf '#!/bin/sh\n[ "$1" = 2 ] && rm -f "$FAKE/queue"\nexit 0\n' > "$FAKE/after-lp"; chmod +x "$FAKE/after-lp"
OUT="$(sh "$REPO/printLoop.sh" Q "$FAKE/flag" 2>&1)"; RC=$?
check "unplug: exits 0" "[ $RC = 0 ]"
check "unplug: stopped after 2" "[ \"\$(sent)\" = 2 ]"
check "unplug: reports 2 sheets" "echo \"\$OUT\" | grep -q 'finished, 2 sheets sent'"

echo "disabled queue..."
FAKE="$WORK/disabled"; export FAKE; mkdir -p "$FAKE"; touch "$FAKE/queue" "$FAKE/disabled"; printf 1 > "$FAKE/flag"
OUT="$(sh "$REPO/printLoop.sh" Q "$FAKE/flag" 2>&1)"; RC=$?
check "disabled: re-enabled before printing" "grep -q '^cupsenable Q' \"\$FAKE/calls\""
check "disabled: still printed its sheet" "[ \"\$(sent)\" = 1 ]"

echo "stuck job (stall guard, 6 seconds)..."
FAKE="$WORK/stuck"; export FAKE; mkdir -p "$FAKE"; touch "$FAKE/queue"; printf 1 > "$FAKE/flag"
printf '#!/bin/sh\ntouch "$FAKE/stuck"\n' > "$FAKE/after-lp"; chmod +x "$FAKE/after-lp"
OUT="$(sed 's/^STALL_SECONDS=.*/STALL_SECONDS=6/' "$REPO/printLoop.sh" | sh -s Q "$FAKE/flag" 2>&1)"; RC=$?
check "stuck: cancelled the job" "grep -q '^cancel -x Q-1' \"\$FAKE/calls\""
check "stuck: said so" "echo \"\$OUT\" | grep -q 'stuck for 6 seconds'"
check "stuck: finished" "[ $RC = 0 ] && [ \"\$(sent)\" = 1 ]"

echo ""
echo "$PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]
