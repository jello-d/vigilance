#!/bin/sh
# test/capabilities.t - `vigilant capabilities`, an integrator's gate.
#
# tackup places what needs a feature only when this verb advertises it, so a
# line must be TRUE of the build (proved here against the behaviour), the
# shape must be `<name> <contract>` (a reader greps for one line), and the
# verb must exit 0. A stray argument is a usage error, never ignored.
set -eu
. "$(dirname "$0")/harness_lib"
. "$(dirname "$0")/scenario_lib"
scenario_init capabilities
umask 022

# --- 1. the shape: one `<name> <integer>` line per feature, exit 0 --------
_rc=0; _got=$("$VIGILANT" capabilities 2>&1) || _rc=$?
[ "$_rc" = 0 ] || fail "capabilities exited $_rc, not 0"
_bad=$(printf '%s\n' "$_got" \
  | awk '!/^[a-z][a-z0-9-]* [1-9][0-9]*$/ { n++ } END { print n + 0 }')
[ "$_bad" = 0 ] || fail "capabilities printed $_bad malformed line(s)"
_dup=$(printf '%s\n' "$_got" | awk '{ print $1 }' | sort | uniq -d)
[ -z "$_dup" ] || fail "capabilities names $_dup twice"
_rc=0; "$VIGILANT" capabilities extra >/dev/null 2>&1 || _rc=$?
[ "$_rc" = 2 ] || fail "capabilities with an argument exited $_rc, not 2"

# --- 2. each advertised line is true of the build -------------------------
_n=0
for _c in $(printf '%s\n' "$_got" | awk '{ print $1 }'); do
  case $_c in
    session-hooks)
      # The layer is read: a default in it is listed as [session]. Root
      # is a system user, so there the status names why it is not read.
      if [ "$(id -u)" = 0 ]; then
        "$VIGILANT" status 2>/dev/null \
          | grep -q 'session defaults not read' \
          || fail "session-hooks: root's status gave no reason"
      else
        mkdir -p "$VIGILANCE_SESSION_HOOKS/lock.d"
        printf '#!/bin/sh\nexit 0\n' > "$VIGILANCE_SESSION_HOOKS/lock.d/10-c"
        chmod 755 "$VIGILANCE_SESSION_HOOKS/lock.d/10-c"
        "$VIGILANT" hooks lock 2>/dev/null | grep -q '10-c \[session\]' \
          || fail "session-hooks advertised, but the layer is not read"
      fi ;;
    idle-unit)
      # The unit a global enable would start for every user: gated three
      # ways, installed into the session target, the shared copy, no home.
      _iu=$HERE/systemd/vigilance-idle.service
      for _l in 'ConditionUser=!@system' 'PartOf=graphical-session.target' \
          'WantedBy=graphical-session.target' \
          'ExecCondition=@PLUGINS@/triggers/desktop-gate' \
          'ExecCondition=@PLUGINS@/triggers/session-gate' \
          'ExecStart=@PLUGINS@/../bin/swayidle-mgr start -f'; do
        grep -qxF -- "$_l" "$_iu" || fail "idle-unit advertised, but the
unit lacks: $_l"
      done
      grep -q '%h' "$_iu" && fail "idle-unit: the unit still names a home" || :
      grep -q '^SYSTEM_TOOLS=.*swayidle-mgr' "$HERE/setup.sh" \
        || fail "idle-unit: a copy install does not place swayidle-mgr"
      for _x in libexec/triggers/desktop-gate libexec/triggers/session-gate \
          bin/swayidle-mgr; do
        [ -x "$HERE/$_x" ] || fail "idle-unit: $_x is not executable"
      done ;;
    *) fail "capabilities advertises '$_c', which this test cannot prove" ;;
  esac
  _n=$((_n + 1))
done
[ "$_n" -gt 0 ] || fail "capabilities advertised nothing"
pass "$_n feature(s), each proved against the build"
