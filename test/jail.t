#!/bin/sh
# test/jail.t - the stub tier cannot reach the host session.
#
# test/jail is the boundary that keeps a wrong test (or a mutant, which is
# wrong on purpose) off the developer's live box. Each wall it claims is
# checked from INSIDE, so weakening the jail fails here rather than on the
# next night a test locks, unlocks or blanks the real screen.
set -eu
. "$(dirname "$0")/harness_lib"
harness_init jail

case "${TEST_JAILED:-}" in
  1) ;;
  # The runner reads "(needs X)" as a capability name: keep X one word.
  vm) echo "skip jail (needs desk)"; exit 0 ;;   # the guest is the sandbox
  *) echo "jail.t: running unjailed (${TEST_JAILED:-unset})" >&2
     echo "skip jail (needs jail)"; exit 0 ;;
esac

# pid namespace: the host's processes (a live swaylock among them) are gone.
_n=0
for _p in /proc/[0-9]*; do _n=$((_n + 1)); done
[ "$_n" -lt 50 ] || fail "$_n processes visible: the jail shares the host's
pid namespace, so a test can find, watch and signal the live locker"
[ "$(cat /proc/1/comm)" = bwrap ] || fail "pid 1 is $(cat /proc/1/comm), not
the jail's own"

# no session sockets, no bus, and the caller's environment is CLEARED: an
# agent's or a session's variables never reach a test.
for _v in WAYLAND_DISPLAY DISPLAY DBUS_SESSION_BUS_ADDRESS SWAYSOCK \
          WAYFIRE_SOCKET XDG_STATE_HOME XDG_CONFIG_HOME TMPDIR; do
  eval "_x=\${$_v+set}"
  [ -z "$_x" ] || fail "\$$_v reached the jail"
done
_leak=$(env | sed -n 's/^\(MUX_[A-Z_]*\|CLAUDE[A-Z_]*\)=.*/\1/p')
[ -z "$_leak" ] || fail "the caller's environment reached the jail:" $_leak
for _s in /run/user/*/wayland-* /run/user/*/bus /tmp/.X11-unix/*; do
  [ ! -e "$_s" ] || fail "a host session socket is visible: $_s"
done

# the host's home and its live log are masked.
[ ! -e "$HOME/.local/state/vigilance.log" ] || fail "the live log is visible
at $HOME/.local/state/vigilance.log"
[ ! -e "$HOME/bin" ] && [ ! -e "$HOME/.config" ] || fail "the host's home is
visible inside the jail"

# the installed package, its machine hooks and the session defaults are
# masked (test/jail.conf).
for _m in /opt/vigilance /etc/vigilance /etc/xdg/vigilance; do
  [ -z "$(ls -A "$_m" 2>/dev/null)" ] || fail "$_m is visible in the jail"
done

# the rest of the filesystem is read-only, and devices are not there.
! ( : > /usr/.vigilance-jail-probe ) 2>/dev/null || fail "/usr is writable"
for _d in /dev/input /dev/uinput /dev/i2c-0 /dev/dri; do
  [ ! -e "$_d" ] || fail "a host device node is visible: $_d"
done
for _b in /sys/class/backlight/*/brightness; do
  [ -e "$_b" ] || continue
  ! ( echo 1 > "$_b" ) 2>/dev/null || fail "a backlight is writable: $_b"
done

# and the scratch dirs a test does write are private and writable.
: > "$T/probe" || fail "the test's own scratch dir is not writable"

pass "$_n processes, no sockets or env, home and install masked, / ro, no devs"
