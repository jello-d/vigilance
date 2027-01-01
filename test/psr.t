#!/bin/sh
# test/psr.t - report names a wedged eDP display link from the kernel log
#
# A wedged panel self refresh leaves sysfs echoing backlight writes the panel
# ignores, so every backlight reading agrees with a panel doing the opposite.
# The driver's timeout in the kernel log is the only sign, and report must
# surface it: counted, with the last time, only where an eDP exists, and an
# unreadable log must not read as a clean one.
set -eu
. "$(dirname "$0")/harness_lib"
. "$(dirname "$0")/scenario_lib"
scenario_init psr

# T (vigilance-psr.XXXXXX) is masked: a path is not a PSR line.
_psr() { "$VIGILANT" report 2>&1 | sed "s|$T|<T>|g" | grep -i 'PSR' || true; }

# --- no eDP connector: nothing to say, on every desktop --------------------
printf '%s\n' '2026-12-17T15:01:06-05:00 h kernel: xe: [drm] *ERROR* Timed out'\
' waiting PSR idle state' > "$VIGILANCE_KERNEL_LOG"
[ -z "$(_psr)" ] || fail "a box with no eDP connector printed a PSR line:
$(_psr)"

mkdir -p "$VIGILANCE_SYS_DRM/card0-eDP-1"
echo connected > "$VIGILANCE_SYS_DRM/card0-eDP-1/status"

# --- timeouts: a WARN with the count and the last time ---------------------
printf '%s\n' \
  '2026-12-17T15:01:06-05:00 h kernel: xe: Timed out waiting PSR idle state' \
  '2026-12-17T15:05:00-05:00 h kernel: usb 1-1: new device' \
  '2026-12-19T21:33:23-05:00 h kernel: xe: Timed out waiting for PSR Idle for'\
' re-enable' > "$VIGILANCE_KERNEL_LOG"
case "$(_psr)" in
  *"[WARN] 2 display-link (PSR) timeout(s)"*"last at 2026-12-19T21:33:23"*) ;;
  *) fail "two PSR timeouts were not warned with their count and last time:
$(_psr)" ;;
esac

# --- none: an OK that says what it looked at --------------------------------
printf '%s\n' '2026-12-17T15:05:00-05:00 h kernel: usb 1-1: new device' \
  > "$VIGILANCE_KERNEL_LOG"
case "$(_psr)" in
  *"[OK]   no display-link (PSR) timeouts"*) ;;
  *) fail "a clean kernel log was not reported clean: $(_psr)" ;;
esac

# --- unreadable: said, never read as clean ---------------------------------
VIGILANCE_KERNEL_LOG=$T/no-such-log
export VIGILANCE_KERNEL_LOG
case "$(_psr)" in
  *"kernel log unreadable"*) ;;
  *) fail "an unreadable kernel log was not named as one: $(_psr)" ;;
esac
case "$(_psr)" in *"[OK]"*) fail "an unreadable kernel log read as clean" ;;
esac

pass "no eDP says nothing, timeouts are counted with the last time, a clean\
 log says so, an unreadable one is named rather than read as clean"
