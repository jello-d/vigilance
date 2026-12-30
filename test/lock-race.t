#!/bin/sh
# test/lock-race.t - losing a race to start the locker is not failing.
#
# MEASURED ON MANIFOLD, four times across three days, and every one raised an
# alert on the most security-critical edge there is about a lock that came up
# perfectly:
#
#   12:58:55  cross lock: open -> lock          (logged TWICE, same second)
#   12:58:56  Started screen-lock.service        <- the winner
#   12:58:56  HOOK FAILED (rc=1): lock 10-swaylock   <- the loser
#
# Two lock requests arriving together is ordinary: a double hotkey press (the
# user did exactly that when a lock seemed not to take), or a keybind and a
# logind Session.Lock landing in the same second. Both then pass the
# "is it already up?" check before either starts the unit: a test-then-act
# whose comment claimed it was "racy-safe" because systemd arbitrates. systemd
# DOES arbitrate, correctly, refusing the second with "unit already exists".
# Treating that refusal as an error was the bug: the postcondition the hook
# exists for is satisfied either way.
#
# WHAT IS STUBBED AND WHY. `systemd-run` is the ACTUATOR that starts the
# locker, and the suite already substitutes the locker itself
# (VIGILANCE_LOCKER); making it fail is the realistic case. The TRUST-ROOT
# question (what state is the unit in) comes from
# VIGILANCE_LOCK_ACTIVE_FILE, a sanctioned probe override, because neither
# substrate can answer it for real: the stub tier must not create transient
# units on the developer's systemd, and the VM has no user bus at all.
#
# THE FIXTURE HOLDS A STATE, NOT A BOOLEAN, and that is not a detail. The first
# version of this file modelled "up or not", so it could not express
# ACTIVATING, and the code it was testing could not either. Both agreed, the
# file passed, and a live box failed the same way four hours later. A fixture
# that cannot represent the failing state cannot test for it.
set -eu
. "$(dirname "$0")/harness_lib"
harness_init lock-race

HOOK=$HERE/libexec/providers/systemd-locker
# SANDBOXED FROM THE FIRST CASE, because the direct path's watcher runs the
# real `vigilant go open`. It once sat just above the direct cases, and a
# mutant that reached that path from the dead-locker case crossed the LIVE
# box to `open` over a locked screen (2026-12-30, twice).
export VIGILANCE_RUN_DIR="$T/vrun" VIGILANCE_LOG="$T/vlog" \
  VIGILANCE_HOOK_ROOT="$T/vhooks" VIGILANCE_MACHINE_HOOKS="$T/vmhooks"
mkdir -p "$VIGILANCE_RUN_DIR" "$VIGILANCE_HOOK_ROOT" "$VIGILANCE_MACHINE_HOOKS"
mkdir -p "$T/bin"
PATH=$T/bin:$PATH; export PATH
# A locker that exists but is never actually run: the hook only checks that the
# name resolves before handing it to systemd-run.
# HERMETIC, TWICE OVER. The provider's fallback asks whether a locker NAMED
# like ours is running, and on a developer box locked overnight a real
# swaylock is: a default-named case then reads "already locked" and passes
# with its guard removed (lost-lock-race-reported-as-failure survived exactly
# so). So every case uses a private name unless it sets its own, and the user
# manager is a stub: the failure diagnosis would otherwise ask the real one.
# The shipped DEFAULT name is asserted from the source instead.
grep -q '^LOCKER=${VIGILANCE_LOCKER:-swaylock}$' "$HOOK" || fail "the
provider's default locker is no longer swaylock"
export VIGILANCE_LOCKER=vigswaylock
printf '#!/bin/sh\nexit 0\n' > "$T/bin/vigswaylock"
chmod +x "$T/bin/vigswaylock"
_sysctl_default() {
  printf '#!/bin/sh\n[ "$2" = show-environment ] && echo WAYLAND_DISPLAY=w\n'\
'exit 0\n' > "$T/bin/systemctl"
  chmod +x "$T/bin/systemctl"
}
_sysctl_default
# ...and the argv helper: unpinned, the early cases ran the developer's real
# vigilance-lock-argv (hwdp, 0.3s each), which put the dead case past its 2s.
printf '#!/bin/sh\nexit 0\n' > "$T/bin/vigilance-lock-argv"
chmod +x "$T/bin/vigilance-lock-argv"

ACTIVE=$T/unit-active
export VIGILANCE_LOCK_ACTIVE_FILE=$ACTIVE
export VIGILANCE_LOCK_UNIT=test-lock.service

# _runner <mode>: install a systemd-run that wins, loses, or plain fails.
_runner() {
  case "$1" in
    # THE RACE: our start is refused because the unit already exists, and it
    # exists because the OTHER request created it a moment ago, so it is
    # ACTIVATING, not yet active. This is the case the shipped code got wrong.
    # ...and the winner's locker finishes coming up a moment later.
    settling) printf '#!/bin/sh\necho activating > %s\n%s\nexit 1\n' \
                "$ACTIVE" "( sleep 1; echo active > $ACTIVE ) &" ;;
    # The easy half: the winner is already fully active when we look.
    lost)     printf '#!/bin/sh\necho active > %s\nexit 1\n' "$ACTIVE" ;;
    # A GENUINE failure: nothing started, nothing is up.
    dead)     printf '#!/bin/sh\nexit 1\n' ;;
    # The ordinary path. It RECORDS ITS ARGV, because the provider's promise
    # that the locker is substitutable is a claim about what it hands systemd.
    won)      printf '#!/bin/sh\nprintf "%%s\\n" "$*" > %s\n' "$T/argv"
              printf 'echo active > %s\nexit 0\n' "$ACTIVE" ;;
  esac > "$T/bin/systemd-run"
  chmod +x "$T/bin/systemd-run"
}
_hook() {   # -> RC
  RC=0
  VIGILANCE_EDGE=lock VIGILANCE_KIND=act sh "$HOOK" lock \
    >>"$T/out" 2>>"$T/err" || RC=$?
}

# --- 1. THE ORDINARY PATH STILL WORKS ---------------------------------------
# Asserted first, because every fix below could be spelled "always exit 0" and
# that would pass the race case while switching the provider off entirely.
rm -f "$ACTIVE"
_runner won
_hook
[ "$RC" = 0 ] || fail "the ordinary start returned $RC"
[ "$(cat "$ACTIVE" 2>/dev/null)" = active ] \
  || fail "the ordinary path never started the unit"

# --- 2. ALREADY UP IS A NO-OP, WITHOUT ATTEMPTING A START -------------------
# The unit is active and systemd-run would FAIL if reached. Exit status alone
# cannot tell "never tried" from "tried, failed, then noticed the unit was up",
# because the race branch returns 0 too, so the MESSAGE is the assertion. It
# also has to be right: claiming a concurrent start on an idle box would send a
# reader looking for a second lock request that never happened.
true > "$T/err"
_runner dead
_hook
[ "$RC" = 0 ] || fail "with the locker already up the hook returned $RC"
grep -q "concurrently" "$T/err" && fail "the hook attempted a start although
the locker was already up, and then reported the failure as a lost race"

# --- 3. LOSING THE RACE IS NOT FAILING --------------------------------------
# THE FINDING. Pre-check says down, our start is refused, and by then the other
# request has the unit up.
rm -f "$ACTIVE"
_runner settling
_hook
[ "$RC" = 0 ] || fail "the hook returned $RC after losing a start race to a
unit that was still ACTIVATING. systemctl reports a unit as inactive until it
finishes coming up, so sampling once answers before the answer exists, the
same test-then-act shape as the pre-check, inside the code written to fix it.
Seen on a live box four hours after the first fix deployed"
[ "$(cat "$ACTIVE")" = active ] || fail "fixture: the settling runner never
reached the active state, so this case proved nothing"

# ...and an ALREADY-active winner is the easy half of the same case. The
# PRE-CHECK must not be what satisfies it: the file starts absent, so the hook
# genuinely reaches the start and is genuinely refused.
rm -f "$ACTIVE"
_runner lost
_hook
[ "$RC" = 0 ] || fail "the hook returned $RC after losing a race to a unit that
was already fully active"

# --- 4. ...BUT A REAL FAILURE STILL FAILS -----------------------------------
# THE HALF THAT KEEPS THE FIX HONEST. If the retry-check were unconditional,
# every failed lock would report success and the box could sleep unlocked while
# lock-on-sleep reported a clean crossing.
rm -f "$ACTIVE"
_runner dead
# PINNED, both host reads this path now makes: the failure diagnosis asks the
# REAL user manager (show-environment), and the direct-locker fallback asks
# whether a locker named swaylock is running, which on a developer box
# locked overnight it IS. A private name and a stub manager keep it ours.
printf '#!/bin/sh\nexit 1\n' > "$T/bin/vigdeadlock"
chmod +x "$T/bin/vigdeadlock"
_t0=$(date +%s)
RC=0
VIGILANCE_LOCKER=vigdeadlock VIGILANCE_EDGE=lock VIGILANCE_KIND=act \
  sh "$HOOK" lock >>"$T/out" 2>>"$T/err" || RC=$?
_el=$(( $(date +%s) - _t0 ))
# AND IT MUST FAIL PROMPTLY. A unit that is inactive is not coming up, so
# waiting out the settle window buys nothing and spends it: this hook runs
# under a 10s per-hook bound on the security path, and burning 5 of them on a
# failure that was already decided is how a real failure turns into a killed
# hook instead of a reported one.
[ "$_el" -le 2 ] || fail "a genuine failure took ${_el}s to report. An inactive
unit is not settling, and the wait loop must break rather than sit out its
whole window"
[ "$RC" = 1 ] || fail "a start that failed with NO locker running returned $RC.
This is the case the provider's exit status exists for: nothing came up, and
lock-on-sleep must not report success"
grep -q "could not start" "$T/err" || fail "a real failure said nothing about
which unit could not be started"

# --- THE LOCKER IS SUBSTITUTABLE, argv AND UNIT TYPE INCLUDED ---------------
# THE ARGV HELPER IS PINNED, because the first version of this case asserted
# against the DEVELOPER's live `vigilance-lock-argv` and their shapes config,
# a host read, in the suite that ratchets against exactly that. It also records
# the argument it was given, which is the contract being added here: the helper
# is asked ABOUT THE LOCKER, because its output is inherently locker-specific.
cat > "$T/bin/vigilance-lock-argv" <<EOF
#!/bin/sh
printf '%s\n' "\$1" > $T/helper-arg
case "\$1" in
  i3lock) echo "--color=000000" ;;
  *)      echo "-C /shapes/swaylock.conf" ;;
esac
EOF
chmod +x "$T/bin/vigilance-lock-argv"

# `VIGILANCE_LOCKER` was a HALF PROMISE: the man page called it the locker
# process name while `-f` (swaylock's --daemonize) and `Type=forking` were
# hardcoded beside it. `VIGILANCE_LOCKER=i3lock` therefore resolved, passed the
# `command -v` check, and was handed a flag i3lock does not have, so the unit
# fails and the screen does not lock, on the one edge where that matters.
#
# Type is the same assumption one layer down: it asserts the locker DETACHES. A
# foreground locker under Type=forking leaves systemd-run waiting for a fork
# that never comes, and the provider then reports failure about a locked screen.
#
# Found while costing X11 support, before any X11 code existed, which is the
# argument for that work: a second platform does not add a mechanism so much as
# it reads back the promises the first one let us leave untested.
_runner won
echo inactive > "$ACTIVE"
rm -f "$T/argv"
_hook
[ "$RC" = 0 ] || fail "the default path failed (rc=$RC)"
_a=$(cat "$T/argv" 2>/dev/null || true)
case "$_a" in
  *"Type=forking"*" vigswaylock -f "*"-C /shapes/swaylock.conf"*) ;;
  *) fail "the DEFAULT invocation changed: a shipped box must still get
swaylock with -f under Type=forking, followed by the helper's argv. Got:
$_a" ;;
esac
[ "$(cat "$T/helper-arg" 2>/dev/null)" = vigswaylock ] || fail "the argv
helper was not told which locker it is being asked about (got
'$(cat "$T/helper-arg" 2>/dev/null)'). Its output is locker-specific, so a
helper that cannot tell has to guess, which is how i3lock was handed a
swaylock config file"

# ...and an X11-shaped locker gets ITS argv and ITS unit type.
printf '#!/bin/sh\nexit 0\n' > "$T/bin/i3lock"; chmod +x "$T/bin/i3lock"
echo inactive > "$ACTIVE"
rm -f "$T/argv"
RC=0
VIGILANCE_LOCKER=i3lock VIGILANCE_LOCKER_ARGV=-n \
  VIGILANCE_LOCKER_TYPE=simple VIGILANCE_EDGE=lock VIGILANCE_KIND=act \
  sh "$HOOK" lock >>"$T/out" 2>>"$T/err" || RC=$?
[ "$RC" = 0 ] || fail "a substituted locker failed to start (rc=$RC):
$(tail -2 "$T/err")"
_a=$(cat "$T/argv" 2>/dev/null || true)
[ "$(cat "$T/helper-arg" 2>/dev/null)" = i3lock ] || fail "the helper was asked
about '$(cat "$T/helper-arg" 2>/dev/null)' while the locker was i3lock"
case "$_a" in
  *"Type=simple"*" i3lock -n "*"--color=000000"*) ;;
  *) fail "the locker knobs did not reach systemd-run. That is the difference
between a documented extension point and a name the code ignores. Got:
$_a" ;;
esac
case "$_a" in
  *swaylock*|*" -f"*) fail "swaylock's name or flag survived a substitution:
$_a" ;;
esac

# --- A SLOW ARGV HELPER CANNOT BLOCK THE LOCK --------------------------------
# 2026-12-29: a lock timed out in this provider before systemd-run, so no
# locker started. The helper is cosmetic; past its bound the lock goes ahead
# plain, and says so. 30s stands in for a hang: far past the 10s hook bound.
cat > "$T/bin/vigilance-lock-argv" <<EOF
#!/bin/sh
exec sleep 30
EOF
chmod +x "$T/bin/vigilance-lock-argv"
echo inactive > "$ACTIVE"
rm -f "$T/argv"
: > "$T/err"
_t0=$(date +%s)
_hook
_dt=$(( $(date +%s) - _t0 ))
[ "$RC" = 0 ] || fail "a slow argv helper made the lock fail (rc=$RC)"
[ "$_dt" -le 7 ] || fail "a slow argv helper held the lock for ${_dt}s; past
the 10s hook bound that is a lock that never starts"
[ -s "$T/argv" ] || fail "with a slow argv helper no locker was started"
case "$(cat "$T/argv")" in *"-C /shapes"*) fail "the slow helper's argv was
used after its bound" ;; esac
grep -q "took over 3s; locking with a plain screen" "$T/err" || fail "the
provider fell back to a plain lock without saying so"
printf '#!/bin/sh\nexit 0\n' > "$T/bin/vigilance-lock-argv"   # re-pin

# --- BEING LOCKED DOES NOT DEPEND ON SYSTEMD ---------------------------------
# With the user manager hung or gone, the provider starts the locker directly
# and a detached watcher crosses `unlock` when it exits. These cases use a
# PRIVATE locker name: the developer's own swaylock is real, and overnight it
# is running, which a default-named case would read as "already locked".
#
export VIGILANCE_LOCKER_UP=0 VIGILANCE_SESSION=1
LK=vigtestlock
cat > "$T/bin/$LK" <<EOF
#!/bin/sh
# -f: daemonise as ourselves (so comm stays $LK), then report locked.
if [ "\$1" = -f ]; then "\$0" --daemon </dev/null >/dev/null 2>&1 & exit 0; fi
if [ "\$1" = --daemon ]; then
  n=0
  while [ ! -e "$T/stop" ] && [ \$n -lt 60 ]; do
    sleep 0.5; n=\$((n+1))
  done
  exit 0
fi
exit 1
EOF
chmod +x "$T/bin/$LK"
_lkpids() {
  for _p in /proc/[0-9]*; do
    [ "$(cat "$_p/comm" 2>/dev/null)" = "$LK" ] && echo "${_p#/proc/}"
  done; :
}
_lkstop() {   # end every test locker and wait for them to go
  touch "$T/stop"; _n=0
  while [ -n "$(_lkpids)" ] && [ "$_n" -lt 40 ]; do
    sleep 0.25; _n=$((_n+1))
  done
  rm -f "$T/stop"
}
_sysctl() {   # <behaviour>: hang | nobus | inactive
  case "$1" in
    hang)     printf '#!/bin/sh\nexec sleep 30\n' ;;
    nobus)    printf '#!/bin/sh\necho "no bus" >&2\nexit 1\n' ;;
    inactive) printf '#!/bin/sh\n[ "$1" = --user ] && [ "$2" = show ] &&'\
' echo inactive\nexit 0\n' ;;
  esac > "$T/bin/systemctl"
  chmod +x "$T/bin/systemctl"
}
_dhook() {   # [env...] -> RC, timed into DT
  RC=0; : > "$T/err"; _t0=$(date +%s)
  env -u VIGILANCE_LOCK_ACTIVE_FILE VIGILANCE_LOCKER=$LK "$@" \
    VIGILANCE_EDGE=lock VIGILANCE_KIND=act sh "$HOOK" lock \
    >>"$T/out" 2>>"$T/err" || RC=$?
  DT=$(( $(date +%s) - _t0 ))
}

# 1. a HUNG manager: the status query times out, the locker starts directly
_sysctl hang
_dhook
[ "$RC" = 0 ] || fail "with the user manager hung the lock FAILED (rc=$RC):
$(tail -3 "$T/err")"
[ "$DT" -le 9 ] || fail "with the user manager hung the lock took ${DT}s,
past the 10s hook budget's margin"
[ -n "$(_lkpids)" ] || fail "rc 0 with the manager hung, but no locker runs"
grep -q "did not answer a status query; starting $LK DIRECTLY" "$T/err" \
  || fail "the direct start was not said aloud: $(cat "$T/err")"
# ...and its exit crosses unlock, as ExecStopPost would have.
printf 'lock %s\n' "$(date +%s)" > "$VIGILANCE_RUN_DIR/depth"
_lkstop
_n=0
while ! grep -q 'cross unlock: lock -> open src=locker-exit' "$VIGILANCE_LOG" \
    2>/dev/null && [ "$_n" -lt 20 ]; do sleep 0.25; _n=$((_n+1)); done
grep -q 'cross unlock: lock -> open src=locker-exit' "$VIGILANCE_LOG" \
  2>/dev/null || fail "the direct locker exited and nothing crossed unlock:
the record stays at lock with nobody locked. Log: $(cat "$VIGILANCE_LOG" \
2>/dev/null)"

# 2. NO BUS at all: same answer, said with its cause
_sysctl nobus
_dhook
[ "$RC" = 0 ] && [ -n "$(_lkpids)" ] || fail "with no user bus the lock
failed (rc=$RC): $(tail -3 "$T/err")"
_lkstop

# 3. the manager answers but systemd-run HANGS
_sysctl inactive
printf '#!/bin/sh\nexec sleep 30\n' > "$T/bin/systemd-run"
chmod +x "$T/bin/systemd-run"
_dhook
[ "$RC" = 0 ] && [ -n "$(_lkpids)" ] || fail "with systemd-run hung the
lock failed (rc=$RC): $(tail -3 "$T/err")"
[ "$DT" -le 9 ] || fail "with systemd-run hung the lock took ${DT}s"
grep -q "systemd-run did not return within 3s" "$T/err" || fail "the hung
systemd-run was not named: $(cat "$T/err")"
_lkstop

# 4. a direct start that does NOT lock is a failure, said plainly
_sysctl hang
printf '#!/bin/sh\nexit 1\n' > "$T/bin/$LK"
_dhook
[ "$RC" = 1 ] || fail "a direct locker that never came up returned rc=$RC"
grep -q "the screen is NOT locked" "$T/err" || fail "a failed direct start
did not say the screen is not locked"

# 5. a NON-forking locker cannot confirm a lock without systemd
_dhook VIGILANCE_LOCKER_TYPE=simple
[ "$RC" = 1 ] || fail "a simple-type locker with no manager returned rc=$RC"
grep -q "cannot confirm its own lock without systemd" "$T/err" || fail "the
non-forking refusal did not say why"
_sysctl_default; rm -f "$T/bin/systemd-run"

pass
