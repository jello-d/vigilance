#!/bin/sh
# test/logind-hint.t - the hook that keeps logind's LockedHint honest.
#
# IT HAD NO TEST AT ALL, which is how the bug below survived: of the seventeen
# shipped hooks it was the only one not referenced by any test file, and the
# defect was live on both boxes the whole time.
#
# WHAT IT IS FOR. `LockedHint` is the standard answer to "is this session
# locked?", and on this fleet nothing set it, so the standard interface lied.
# vigilant knows the truth because it crosses the edge, so it feeds the stock
# mechanism instead of inventing a private one.
#
# THE BUG, measured live rather than reasoned about:
#
#   21:43:12 cross unlock: lock -> open
#   21:43:12 logind-hint: SetLockedHint false failed for session 2
#
# `loginctl list-sessions --no-legend` PRINTS `-` FOR AN EMPTY SEAT, not an
# empty field, so the old `$4 != ""` excluded nothing and the fallback took the
# first row for the user: logind's seatless `manager` session. The `lock` edge
# comes from the compositor and HAS XDG_SESSION_ID, so it set the hint right;
# the `unlock` edge comes from the locker unit's teardown and does NOT, so it
# fell back to the wrong session and failed. LockedHint went true and was never
# cleared, and logind read `yes` while the depth record, swaylock and
# screen-lock.service all said unlocked.
#
# The choice of session is now the runner's (`vigilant session`, this uid's
# own Class=user session), so this drives the REAL resolver through the hook.
# And `true` is set only when locker-up proves the lock.
#
# THE FIXTURE MUST PRINT `-`, or it cannot express the bug: the same reason a
# boolean lock-unit fixture could not express `activating` and shipped a defect
# to a live box twice. Stubbing loginctl and busctl is legitimate here for the
# opposite reason to usual: they are the trust root, so the test must not create
# real sessions or mutate a real one's hint, and what is under test is the
# hook's CHOICE of session rather than logind's behaviour.
set -eu
. "$(dirname "$0")/harness_lib"
harness_init logind-hint

HOOK=$HERE/libexec/hooks/logind-hint
ME=$(id -u)
mkdir -p "$T/bin" "$T/ls"
PATH="$T/bin:$PATH"; export PATH
unset VIGILANCE_SESSION XDG_SESSION_ID 2>/dev/null || true

# Sessions: 1 another user's, 2 OUR seatless manager session (the one the old
# code picked), 9 our seated Class=user session.
_fixture() {   # <with-9: yes|no>
  {
    printf '1 1001 other - 2093 manager - no -\n'
    printf '2 %s me - 2088 manager - no -\n' "$ME"
    [ "$1" = no ] || printf '9 %s me seat0 5471 user tty7 no -\n' "$ME"
  } > "$T/ls/list"
  printf 'Class=manager\nState=active\nSeat=\nActive=no\nType=unspecified\n' \
    > "$T/ls/2"
  printf 'Class=user\nState=active\nSeat=seat0\nActive=yes\nType=wayland\n' \
    > "$T/ls/9"
}
cat > "$T/bin/loginctl" <<EOF
#!/bin/sh
d=$T/ls
case \$1 in
  list-sessions) cat "\$d/list" ;;
  show-session)
    f=\$d/\$2; shift 2; [ -f "\$f" ] || exit 1
    val= props=
    while [ \$# -gt 0 ]; do
      case \$1 in -p) props="\$props \$2"; shift 2 ;; --value) val=1; shift ;;
        *) shift ;; esac
    done
    for p in \$props; do
      l=\$(grep "^\$p=" "\$f" || true)
      if [ -n "\$val" ]; then printf '%s\n' "\${l#*=}"
      else [ -z "\$l" ] || printf '%s\n' "\$l"; fi
    done ;;
esac
EOF
cat > "$T/bin/busctl" <<EOF
#!/bin/sh
for _a in "\$@"; do printf '%s ' "\$_a"; done >> $T/busctl.log
printf '\n' >> $T/busctl.log
case " \$* " in
  *GetSession*)
    for _a in "\$@"; do _last=\$_a; done
    printf 's "/org/freedesktop/login1/session/_3%s"\n' "\$_last" ;;
  *SetLockedHint*)
    # The real thing REFUSES on a session with no seat, which is what produced
    # "SetLockedHint false failed for session 2" on the live box.
    case " \$* " in *_32*) exit 1 ;; esac ;;
esac
EOF
chmod +x "$T/bin/loginctl" "$T/bin/busctl"

_run() {   # <edge> [XDG_SESSION_ID]
  : > "$T/busctl.log"
  _rc=0
  if [ -n "${2:-}" ]; then
    _out=$(XDG_SESSION_ID=$2 sh "$HOOK" "$1" 2>&1) || _rc=$?
  else
    _out=$(sh "$HOOK" "$1" 2>&1) || _rc=$?
  fi
}
_hinted() { grep -c 'SetLockedHint' "$T/busctl.log" 2>/dev/null || true; }
_path_used() {
  sed -n 's/.*session\/_3\([0-9]*\).*/\1/p' "$T/busctl.log" | tail -1
}

_fixture yes
VIGILANCE_LOCKER_UP=1; export VIGILANCE_LOCKER_UP

# --- the unlock edge, with no XDG_SESSION_ID (the locker unit's teardown) ----
VIGILANCE_LOCKER_UP=0 _run unlock
[ "$_rc" = 0 ] || fail "with no XDG_SESSION_ID the hook exited $_rc: $_out"
[ "$(_path_used)" = 9 ] || fail "the hint was reported against session
'$(_path_used)', not our seated Class=user session 9. Setting it on the
wrong session leaves the real one stale while reporting success"
grep -q 'SetLockedHint b false' "$T/busctl.log" \
  || fail "the unlock edge did not report false: $(cat "$T/busctl.log")"

# --- the lock edge: true ONLY when the locker is proven up -------------------
_run lock
grep -q 'SetLockedHint b true' "$T/busctl.log" \
  || fail "the lock edge did not report true: $(cat "$T/busctl.log")"
VIGILANCE_LOCKER_UP=0 _run lock
[ "$(_hinted)" = 0 ] || fail "LockedHint was set true with NO locker up: the
hint must be a fact (locker-up), not the act tier's intention"
[ "$_rc" = 1 ] || fail "an unproven lock exited $_rc, not 1 (said, not hidden)"

# --- XDG_SESSION_ID naming a session that is not ours to report --------------
_run lock 2
[ "$(_path_used)" = 9 ] || fail "XDG_SESSION_ID named the seatless manager
session 2 and the hook believed it, reporting against '$(_path_used)'"
_run lock 9
[ "$(_path_used)" = 9 ] || fail "a seated XDG_SESSION_ID was not honoured"

# --- no session of ours: n/a, never a failure ---------------------------------
_fixture no
_run unlock
[ "$_rc" = 78 ] || fail "with no session of ours the hook exited $_rc, not 78.
'I could not look' is not a failure: 1 here cries wolf on every headless box"
[ "$(_hinted)" = 0 ] || fail "it set a hint with no session to set it on"

# --- edges that do not change locked-ness -------------------------------------
_fixture yes
for _e in sleep suspend wake resume; do
  _run "$_e"
  [ "$_rc" = 0 ] || fail "edge '$_e' exited $_rc; it should be a clean no-op"
  [ "$(_hinted)" = 0 ] || fail "edge '$_e' reported a locked-hint, and it does
not change locked-ness"
done
pass "the runner's session, true only when proven, n/a without a session"
