#!/bin/sh
# test/session-scope.t - every user's session, guarded as that user
# (docs/session-scope.md).
#
# One resolver decides which logind session is ours; the hook runner leaves
# the hardware to the seat's active session; desktop-gate admits only the
# desktops vigilance serves; the listener answers only its own session's
# signals, holds a sleep delay inhibitor and lets go of it on every path;
# enforce and report notice a session nobody guards.
#
# WHAT IS STUBBED AND WHY. loginctl, busctl and gdbus are logind itself,
# which this tier does not have (no system bus in the jail), and every
# verdict here is about what vigilance DOES with logind's answers, so the
# answers are fixtures. The real logind is the VM's to test: there the same
# code reads a real ListInhibitors and a real PrepareForSleep.
set -eu
. "$(dirname "$0")/harness_lib"
harness_init session-scope

VIG=$HERE/bin/vigilant
GATE=$HERE/libexec/triggers/desktop-gate
LISTEN=$HERE/libexec/triggers/logind-lock
ME=$(id -u)
mkdir -p "$T/bin" "$T/ls"
PATH=$T/bin:$PATH
export PATH
unset VIGILANCE_SESSION XDG_SESSION_ID 2>/dev/null || true

# --- the logind fixtures ----------------------------------------------------
# list-sessions prints $T/ls/list; show-session prints the named properties
# of $T/ls/<id>, as name=value or, with --value, the bare value.
cat > "$T/bin/loginctl" <<EOF
#!/bin/sh
d=$T/ls
case \$1 in
  list-sessions) [ ! -e "\$d/fail" ] || exit 1; cat "\$d/list" ;;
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
  *) exit 1 ;;
esac
EOF
chmod +x "$T/bin/loginctl"

_sess() {   # <id> <uid> <class> <seat> <active> [state] [type]
  printf '%s %s u%s %s 100 %s - no -\n' "$1" "$2" "$2" "${4:--}" "$3" \
    >> "$T/ls/list"
  printf 'Class=%s\nSeat=%s\nActive=%s\nState=%s\nType=%s\n' "$3" \
    "$([ "$4" = - ] || printf '%s' "$4")" "$5" "${6:-active}" \
    "${7:-wayland}" > "$T/ls/$1"
}
_reset() { rm -f "$T/ls/"*; : > "$T/ls/list"; }

_ask() {   # -> "rc out"
  _ao=$("$VIG" session 2>/dev/null) && _ar=0 || _ar=$?
  printf '%s %s' "$_ar" "$(printf '%s' "$_ao" | tr '\n' ' ')"
}

# --- 1. the resolver: ours means this uid's Class=user session --------------
_reset; _sess 5 "$ME" user seat0 yes
case $(_ask) in "0 id=5 seat=seat0 active=yes"*) ;;
  *) fail "one Class=user session of ours did not resolve: $(_ask)" ;; esac

# An ENCLAVE: another uid's graphical session, our uid has only a manager
# session. Resolving to the other uid's would lock it across the wall.
_reset; _sess 5 1234 user seat0 yes; _sess 2 "$ME" manager-early - no
case $(_ask) in "1 "*) ;;
  *) fail "an enclave-shaped uid resolved to a session: $(_ask)" ;; esac

# The GREETER's session is Class=greeter: nothing of ours to lock.
_reset; _sess 1 "$ME" greeter seat0 yes
case $(_ask) in "1 "*) ;;
  *) fail "a greeter-class session resolved as ours: $(_ask)" ;; esac

# Two of ours: XDG_SESSION_ID decides, the other is NAMED.
_reset; _sess 5 "$ME" user seat0 yes; _sess 7 "$ME" user seat0 no
_o=$(XDG_SESSION_ID=7 "$VIG" session) \
  || fail "two sessions with XDG_SESSION_ID set did not resolve"
case $_o in *"id=7 "*"others=5"*) ;;
  *) fail "XDG_SESSION_ID=7 did not pick 7 and name 5: $_o" ;; esac
# ...without it, the one seated session...
_reset; _sess 5 "$ME" user seat0 yes; _sess 9 "$ME" user - no active tty
case $(_ask) in "0 id=5 "*"others=9"*) ;;
  *) fail "the one seated session was not chosen over a tty: $(_ask)" ;; esac
# ...and two seated with nothing to choose by is CANNOT TELL, never a guess.
_reset; _sess 5 "$ME" user seat0 yes; _sess 7 "$ME" user seat0 no
case $(_ask) in "2 "*) ;;
  *) fail "two seated sessions resolved by guessing: $(_ask)" ;; esac
# logind not answering is cannot tell, not none.
_reset; : > "$T/ls/fail"
case $(_ask) in "2 "*) ;;
  *) fail "a failed list-sessions read as no session: $(_ask)" ;; esac
# SEVERAL SEATLESS, NONE GRAPHICAL (ssh logins, a user unit's view: no
# XDG_SESSION_ID) is NONE: one graphical session per user is guarded, and
# "cannot tell" here had the listener restarting every 2s (manifold).
_reset; _sess 5 "$ME" user - yes active tty; _sess 7 "$ME" user - yes active tty
_o=$(_ask)
case $_o in "1 "*) ;;
  *) fail "two ssh-shaped sessions did not resolve to none: $_o" ;; esac
_e=$("$VIG" session 2>&1 >/dev/null) || :
case $_e in *"no graphical session"*"5 7"*) ;;
  *) fail "none-graphical did not say so, naming both: $_e" ;; esac
# ...the one GRAPHICAL among seatless ones is ours (a remote desktop)...
_reset; _sess 5 "$ME" user - yes active tty; _sess 7 "$ME" user - yes
case $(_ask) in "0 id=7 "*"others=5"*) ;;
  *) fail "the one graphical session was not chosen over a tty: $(_ask)" ;;
esac
# ...and two graphical with nothing to choose by is still CANNOT TELL.
_reset; _sess 5 "$ME" user - yes; _sess 7 "$ME" user - no
case $(_ask) in "2 "*) ;;
  *) fail "two seatless graphical sessions resolved by guessing: $(_ask)" ;;
esac
_n_res=10

# --- 2. the hardware belongs to the seat's active session -------------------
UH=$T/uh MH=$T/mh
for _e in lock sleep; do
  mkdir -p "$UH/$_e.d" "$MH/$_e.d"
  printf '#!/bin/sh\necho "user $1" >> %s/acts\n' "$T" > "$UH/$_e.d/10-rec"
  printf '#!/bin/sh\necho "machine $1" >> %s/acts\n' "$T" > "$MH/$_e.d/10-rec"
  chmod +x "$UH/$_e.d/10-rec" "$MH/$_e.d/10-rec"
done
# SESSION HOOKS IN MACHINE SCOPE (the locker and its verifier) act for the
# session, not the seat, so an inactive session still runs them: one named
# like tackup's link (10-swaylock), one a link to a target named
# systemd-locker. A machine-scope REPORT hook is not hardware either.
printf '#!/bin/sh\necho "msession-name $1" >> %s/acts\n' "$T" \
  > "$MH/lock.d/10-swaylock"
mkdir -p "$T/plug" "$MH/lock.report.d"
printf '#!/bin/sh\necho "msession-link $1" >> %s/acts\n' "$T" \
  > "$T/plug/systemd-locker"
ln -s "$T/plug/systemd-locker" "$MH/lock.d/30-provider"
printf '#!/bin/sh\necho "mreport $1" >> %s/acts\n' "$T" \
  > "$MH/lock.report.d/10-rep"
chmod +x "$MH/lock.d/10-swaylock" "$T/plug/systemd-locker" \
  "$MH/lock.report.d/10-rep"
_cross() {   # crosses open -> sleep with fresh state; -> the acts log
  rm -rf "$T/rd"; mkdir -p "$T/rd"; : > "$T/acts"; : > "$T/al"
  VIGILANCE_RUN_DIR=$T/rd VIGILANCE_LOG=$T/al VIGILANCE_HOOK_ROOT=$UH \
    VIGILANCE_MACHINE_HOOKS=$MH VIGILANCE_SOURCE=manual \
    "$VIG" go sleep >/dev/null 2>&1 || true
}
_reset; _sess 5 "$ME" user seat0 no
_cross
grep -q '^user sleep' "$T/acts" \
  || fail "an inactive session did not run its own user-scope hooks"
! grep -q '^machine' "$T/acts" || fail "an INACTIVE seated session drove the
hardware (machine scope ran): $(tr '\n' ' ' < "$T/acts")"
grep -q "machine-scope sleep hooks n/a: session 5 is not the seat's active" \
  "$T/al" || fail "the active-session rule skipped hardware without saying so"
grep -q '^msession-name lock' "$T/acts" || fail "an inactive session did not
run its machine-scope LOCKER (by link name): it must still lock itself"
grep -q '^msession-link lock' "$T/acts" || fail "an inactive session did not
run its machine-scope locker linked to systemd-locker"
grep -q '^mreport lock' "$T/acts" || fail "an inactive session skipped a
machine-scope REPORT hook; only act and verify tiers drive hardware"
_reset; _sess 5 "$ME" user seat0 yes
_cross
grep -q '^machine sleep' "$T/acts" \
  || fail "the ACTIVE session's machine-scope hooks did not run"
# Seatless (an ssh or su session): no seat to fight over, so it runs.
_reset; _sess 5 "$ME" user - no active tty
_cross
grep -q '^machine sleep' "$T/acts" \
  || fail "a seatless session lost its hardware hooks; there is no seat"
# Cannot tell runs the hardware, as before this rule existed.
_reset; : > "$T/ls/fail"
_cross
grep -q '^machine sleep' "$T/acts" \
  || fail "'cannot tell' withheld the hardware; only a known-inactive may"

# --- 2b. locker-up: n/a with no session of ours, never on cannot tell -------
LU=$HERE/libexec/hooks/locker-up
_lu() { VIGILANCE_KIND=verify VIGILANCE_LOCKER_UP=0 sh "$LU" lock \
  >/dev/null 2>&1 && echo 0 || echo $?; }
_reset; _sess 1 "$ME" greeter seat0 yes
[ "$(_lu)" = 78 ] || fail "locker-up at a greeter (a Class=greeter session)
was not n/a; in machine scope it would fail every greeter edge"
# NO SESSION AT ALL is not a greeter: it must still FAIL, or a resolver that
# found none would pass an unlocked suspend (the VM's root has none).
_reset; _sess 2 "$ME" manager - no
[ "$(_lu)" = 1 ] || fail "locker-up with NO session (not a greeter) excused a
missing locker; only a demonstrated greeter may"
_reset; _sess 5 "$ME" user seat0 yes
[ "$(_lu)" = 1 ] || fail "locker-up with a session of ours and no locker did
not FAIL"
_reset; : > "$T/ls/fail"
[ "$(_lu)" = 1 ] || fail "locker-up on 'cannot tell' was not a failure;
unproven is not locked"

# --- 3. desktop-gate ----------------------------------------------------------
_gate() { XDG_CURRENT_DESKTOP=$1 VIGILANCE_DESKTOPS=$HERE/lib/session/desktops \
  sh "$GATE" 2>/dev/null && echo 0 || echo $?; }
[ "$(_gate Wayfire)" = 0 ] || fail "desktop-gate refused Wayfire"
[ "$(_gate ubuntu:sway)" = 0 ] || fail "desktop-gate missed sway in a list"
[ "$(_gate wayfire)" = 1 ] || fail "desktop-gate matched case-insensitively"
[ "$(_gate ubuntu:GNOME)" = 1 ] || fail "desktop-gate admitted GNOME"
[ "$(_gate '')" = 1 ] || fail "desktop-gate admitted an unset desktop"
_g=$(XDG_CURRENT_DESKTOP=Wayfire VIGILANCE_DESKTOPS=$T/no-such \
  sh "$GATE" 2>/dev/null && echo 0 || echo $?)
# A missing override falls back to the shipped list, never to "no desktop".
[ "$_g" = 0 ] || fail "a missing /etc list did not fall back to the shipped
one"
# Every shipped desktop is one the VM tier drives for real.
DL=$HERE/lib/session/desktops
for _d in $(sed -e 's/#.*//' -e '/^[[:space:]]*$/d' "$DL"); do
  grep -qi -- "$_d" "$HERE/test/vm/run" || fail "the desktop list has '$_d',
which test/vm/run never starts: coverage claimed, not given"
done

# --- 3b. session-gate: a user manager is not a session ----------------------
# The idle unit's gate. An enclave (severance) or a lingering manager has a
# graphical-session.target and a desktop name, so desktop-gate admits it; only
# a Class=user session of this uid's own may start an idle timer.
SGATE=$HERE/libexec/triggers/session-gate
_sg() { VIGILANT=$VIG sh "$SGATE" 2>/dev/null && echo 0 || echo $?; }
_reset; _sess 5 "$ME" user seat0 yes
[ "$(_sg)" = 0 ] || fail "session-gate refused our own Class=user session"
_reset; _sess 5 1234 user seat0 yes; _sess 2 "$ME" manager-early - no
[ "$(_sg)" = 1 ] || fail "session-gate admitted an enclave-shaped uid (a
manager session only), so its idle timer would lock a screen not its own"
_reset
[ "$(_sg)" = 1 ] || fail "session-gate admitted a uid with no session"
# su -l, ssh or machinectl shell: a Class=user session, but a TTY one.
_reset; _sess 9 "$ME" user - no active tty
[ "$(_sg)" = 1 ] || fail "session-gate admitted a tty session; an idle timer
there has no screen of its own"
_reset; _sess 5 "$ME" user seat0 yes active x11
[ "$(_sg)" = 0 ] || fail "session-gate refused an x11 session"
_reset; _sess 1 "$ME" greeter seat0 yes
[ "$(_sg)" = 1 ] || fail "session-gate admitted the greeter"
_reset; : > "$T/ls/fail"
[ "$(_sg)" = 255 ] || fail "session-gate on 'cannot tell' was not 255 (a
failed unit); it must never read as skipped or admitted"
_sgn=$(VIGILANT=$T/no-vigilant sh "$SGATE" 2>/dev/null && echo 0 || echo $?)
[ "$_sgn" = 255 ] || fail "session-gate with no runner exited $_sgn, not 255"
_reset

# --- 4. the listener ---------------------------------------------------------
SP=/org/freedesktop/login1/session/_35
cat > "$T/bin/busctl" <<EOF
#!/bin/sh
case "\$*" in
  *GetSession*) printf 'o "%s"\n' "$SP" ;;
  *ListInhibitors*) cat "$T/inhibitors" 2>/dev/null || exit 1 ;;
  *) exit 1 ;;
esac
EOF
# Runs its command on the stdin it was given (the listener's hold pipe), as
# the real one does: the command ending IS the release.
cat > "$T/bin/systemd-inhibit" <<EOF
#!/bin/sh
echo "take \$*" >> "$T/inh.log"
while [ "\$1" != cat ]; do shift; done
"\$@" || true
echo release >> "$T/inh.log"
EOF
cat > "$T/bin/gdbus" <<EOF
#!/bin/sh
while IFS= read -r l; do printf '%s\n' "\$l"; sleep 0.3; done < "$T/gd"
[ ! -e "$T/gd.hold" ] || sleep 30
EOF
# A LOCK LEAVES A CHILD BEHIND, as a directly started locker does: it holds
# every descriptor it inherited. If the listener handed it the hold pipe,
# the release before sleep would wait for it, and the run would time out.
cat > "$T/vstub" <<EOF
#!/bin/sh
echo "\${VIGILANCE_SOURCE:--} \$*" >> "$T/vig.log"
case \$1 in session) cat "$T/sess.out"; exit "\$(cat "$T/sess.rc")" ;; esac
case "\${VIGILANCE_SOURCE:-}:\$*" in
  logind:go*) sleep 40 >/dev/null 2>&1 & echo \$! >> "$T/left.pids" ;;
esac
exit 0
EOF
chmod +x "$T/bin/busctl" "$T/bin/systemd-inhibit" "$T/bin/gdbus" "$T/vstub"

L1="/org/freedesktop/login1"
M=org.freedesktop.login1.Manager
PC="org.freedesktop.DBus.Properties.PropertiesChanged"
PC="$PC ('org.freedesktop.login1.Session', {'Active': <true>}, @as [])"
cat > "$T/gd" <<EOF
Monitoring signals from all objects owned by org.freedesktop.login1
The name org.freedesktop.login1 is owned by :1.3
$L1/session/_36: org.freedesktop.login1.Session.Lock ()
$L1: $M.SessionRemoved ('6', objectpath '$L1/session/_36')
$SP: org.freedesktop.login1.Session.Lock ()
$L1: $M.PrepareForSleep (true,)
$L1: $M.PrepareForSleep (false,)
$SP: $PC
$L1: $M.SessionRemoved ('5', objectpath '$SP')
EOF
echo 'id=5 seat=seat0 active=yes state=active type=wayland' > "$T/sess.out"
echo 0 > "$T/sess.rc"
: > "$T/vig.log"; : > "$T/inh.log"
_lrc=0
XDG_RUNTIME_DIR=$T/xrd VIGILANT=$T/vstub timeout 30 sh "$LISTEN" \
  2>"$T/listen.err" || _lrc=$?
mkdir -p "$T/xrd"
# The stand-in locker's child is ours to reap, not the runner's to find.
while read -r _p; do kill "$_p" 2>/dev/null || true; done \
  2>/dev/null < "$T/left.pids" || true
_show() { echo "--- vig.log" >&2; cat "$T/vig.log" >&2
  echo "--- inh.log" >&2; cat "$T/inh.log" >&2
  echo "--- stderr" >&2; cat "$T/listen.err" >&2; }
[ "$_lrc" = 0 ] || { _show; fail "the listener did not exit 0 when its own
session was removed (rc=$_lrc)"; }
[ "$(grep -c '^logind go lock atleast' "$T/vig.log" || true)" = 1 ] \
  || { _show; fail "Session.Lock: expected ONE lock, for our session only"; }
grep -q '^suspend go lock atleast' "$T/vig.log" \
  || { _show; fail "PrepareForSleep(true) did not lock (src=suspend)"; }
grep -q '^suspend verify' "$T/vig.log" \
  || { _show; fail "the lock before sleep was not verified"; }
grep -q '^resume go lock atmost' "$T/vig.log" \
  || { _show; fail "PrepareForSleep(false) did not restore (src=resume)"; }
grep -q '^session-active go lock atmost' "$T/vig.log" \
  || { _show; fail "becoming Active did not re-assert (src=session-active)"; }
_tk=$(grep -c '^take --what=sleep --mode=delay --who=vigilance' \
  "$T/inh.log" || true)
_rl=$(grep -c '^release' "$T/inh.log" || true)
[ "$_tk" = 2 ] && [ "$_rl" = 2 ] || { _show; fail "inhibitor: expected 2
takes (start, after resume) and 2 releases (before sleep, at exit); got
$_tk and $_rl"; }
# The release before sleep came AFTER the verify, and the re-take before
# the restore: read in order from one merged timeline.
_first_rel=$(grep -n '' "$T/inh.log" | grep -m1 'release' | cut -d: -f1)
[ "$_first_rel" = 2 ] || { _show; fail "the first release was not the one
before sleep"; }

# No session of ours: n/a, 78, and no inhibitor ever taken.
echo 1 > "$T/sess.rc"; : > "$T/sess.out"; : > "$T/inh.log"
_lrc=0
XDG_RUNTIME_DIR=$T/xrd VIGILANT=$T/vstub timeout 10 sh "$LISTEN" \
  2>/dev/null || _lrc=$?
[ "$_lrc" = 78 ] || fail "no session of ours: expected n/a (78), got $_lrc"
[ ! -s "$T/inh.log" ] || fail "no session of ours, yet an inhibitor was taken"

# The monitor ending is a failure (exit 1), so the unit restarts it.
echo 0 > "$T/sess.rc"
echo 'id=5 seat=seat0 active=yes state=active type=wayland' > "$T/sess.out"
printf 'The name org.freedesktop.login1 is owned by :1.3\n' > "$T/gd"
_lrc=0
XDG_RUNTIME_DIR=$T/xrd VIGILANT=$T/vstub timeout 10 sh "$LISTEN" \
  2>/dev/null || _lrc=$?
[ "$_lrc" = 1 ] || fail "a dead logind monitor exited $_lrc, not 1 (restart)"

# --- 5. enforce: a missing guard is a FAIL on the second pass ----------
_reset; _sess 5 "$ME" user seat0 yes
mkdir -p "$T/eu/alert.d"
printf '#!/bin/sh\necho "$VIGILANCE_ALERT_KIND" >> %s/alerts\n' "$T" \
  > "$T/eu/alert.d/10-rec"
chmod +x "$T/eu/alert.d/10-rec"
printf '#!/bin/sh\necho "systemctl $*" >> %s/sysctl\n' "$T" > "$T/bin/systemctl"
chmod +x "$T/bin/systemctl"
rm -rf "$T/rd"; mkdir -p "$T/rd"; : > "$T/al"; : > "$T/alerts"
: > "$T/sysctl"
_enf() { VIGILANCE_RUN_DIR=$T/rd VIGILANCE_LOG=$T/al \
  VIGILANCE_HOOK_ROOT=$T/eu VIGILANCE_MACHINE_HOOKS=$T/em \
  "$VIG" enforce >/dev/null 2>&1 || true; }
echo 'a(ssssuu) 1 "sleep" "swayidle" "x" "delay" 1000 7' > "$T/inhibitors"
_enf
! grep -q 'holds no vigilance sleep inhibitor' "$T/al" \
  || fail "ONE pass without the guard already FAILed; it must wait a pass"
_enf
grep -q 'FAIL: session 5 holds no vigilance sleep inhibitor' "$T/al" \
  || fail "two passes without the guard did not FAIL"
grep -qx sleep-unguarded "$T/alerts" || fail "no sleep-unguarded alert"
grep -q 'restart vigilance-logind.service' "$T/sysctl" \
  || fail "the missing guard was reported but the listener not restarted"
# ...and its failed state reset FIRST: past its start limit, a listener
# refuses a bare restart, and the repair would only log that it failed.
awk '/reset-failed vigilance-logind/ { r = NR }
  /restart vigilance-logind/ { if (r && r < NR) ok = 1 }
  END { exit !ok }' "$T/sysctl" \
  || fail "the listener was restarted without a reset-failed before it:
$(cat "$T/sysctl")"
printf 'a(ssssuu) 1 "sleep" "vigilance" "lock session 5 before sleep"' \
  > "$T/inhibitors"
printf ' "delay" %s 42\n' "$ME" >> "$T/inhibitors"
_enf
[ ! -e "$T/rd/sleep-guard-missing" ] \
  || fail "the guard held again but its miss was not cleared"

# --- 6. report: ours held, another user's session unguarded -------------
_sess 8 1234 user seat0 no
_rep=$(VIGILANCE_RUN_DIR=$T/rd VIGILANCE_LOG=$T/al VIGILANCE_HOOK_ROOT=$T/eu \
  VIGILANCE_MACHINE_HOOKS=$T/em "$VIG" report 2>/dev/null \
  | sed -n '/^-- sleep guard --$/,/^--/p') || true
case $_rep in *"[OK]   session 5: vigilance holds its sleep inhibitor"*) ;;
  *) printf '%s\n' "$_rep" >&2; fail "report did not see our guard held" ;; esac
case $_rep in *"[FAIL] session 8 (uid 1234) holds NO sleep delay"*) ;;
  *) printf '%s\n' "$_rep" >&2
     fail "report missed another user's unguarded session" ;; esac

pass "$_n_res resolver cases; hardware rule, gate, listener, enforce, report"
