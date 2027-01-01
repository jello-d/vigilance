#!/bin/sh
# idle-suspend.t - the optional idle-suspend seam in swayidle-mgr. vigilance
# ships no suspend policy; an integrator sets SUSPEND_TIMEOUT + SUSPEND_CMD (via
# idle.conf or env) and swayidle-mgr must then add exactly one more swayidle
# `timeout` running that command, and add NONE when the seam is unset. A stub
# swayidle captures the timer list _run assembles. This is load-bearing: a
# mistyped seam means no suspend timer, which is a flat battery.
. "$(dirname "$0")/harness_lib"
harness_init idle-suspend

# swayidle stub: print the args _run exec's it with.
mkdir -p "$T/bin"
printf '#!/bin/sh\nprintf "%%s\\n" "$*"\n' > "$T/bin/swayidle"
chmod +x "$T/bin/swayidle"

# Run just _run, with swayidle stubbed on PATH so the assembled timer list is
# captured rather than executed.
#
# VIGILANT_CMD IS A REAL EXECUTABLE (/bin/true), not /nonexistent as before.
# _run now REFUSES to arm anything when `vigilant` cannot be resolved, because a
# timer armed with a command that cannot run fails silently forever: the exact
# 2026-09-12 idle-lock outage. That guard is the point, so the test must satisfy
# it rather than route around it. _need_vigilant is extracted alongside _run for
# the same reason: the function has to exist for the guard to be the thing under
# test instead of a "not found" error.
#
# SUSPEND_CMD is /bin/echo, deliberately NOT /bin/true: with a real VIGILANT_CMD
# the sleep/resume block now appears in the list too, and a seam-unset assertion
# grepping for /bin/true would match THOSE and fail on the wrong thing.
runfn=$(sed -n '/^_need_vigilant() {/,/^}/p;/^_run() {/,/^}/p' \
  "$HERE/bin/swayidle-mgr")
run_run() {   # SUSPEND_TIMEOUT and SUSPEND_CMD passed as env
  env -i PATH="$T/bin:/usr/bin:/bin" HOME="$T" LOCK_TIMEOUT=480 \
    BLANK_DELAY=120 TICK_TIMEOUT=60 VIGILANT_CMD=/bin/true SELF=self \
    "$@" sh -c "set -eu
$runfn
_run"
}

# THE HEARTBEAT IS ARMED, and it is armed SEPARATELY from the lock timer.
# A wedged swayidle is running with correct argv and emits nothing, so every
# liveness check in this suite passes while the box never locks again. The
# watchdog needs an expectation to compare silence against, and `idle-lock` is
# far too rare to be one: a whole day can pass without a single lock. This
# short observational timeout is what turns silence into evidence.
out=$(run_run SUSPEND_TIMEOUT= SUSPEND_CMD=)
echo "$out" | grep -q 'timeout 60 self event idle-tick' \
  || fail "no proof-of-life tick armed: $out"
echo "$out" | grep -q 'resume self event active' \
  || fail "the tick has no resume, so only half of each transition is
recorded and a log cannot show the timer CYCLING, only that it fired once"
# ...and it must not have displaced the lock timer, which is the whole point of
# arming it as its own timeout: swayidle measures each from the last input.
echo "$out" | grep -q 'timeout 480' \
  || fail "arming the tick displaced the lock timer: $out"

# seam set -> exactly the suspend timeout + command appears, lock timer intact
out=$(run_run SUSPEND_TIMEOUT=1200 SUSPEND_CMD=/bin/echo)
echo "$out" | grep -q 'timeout 480' || fail "lock timer missing: $out"
echo "$out" | grep -q 'timeout 1200 /bin/echo' \
  || fail "seam set but no 'timeout 1200 /bin/echo': $out"

# seam unset (defined-empty, as the script's :- defaults leave it) -> no suspend
out=$(run_run SUSPEND_TIMEOUT= SUSPEND_CMD=)
echo "$out" | grep -q 'timeout 480' || fail "lock timer missing (unset case)"
echo "$out" | grep -qE '1200|/bin/echo' \
  && fail "a suspend timer appeared with the seam unset: $out" || :

# only one of the pair set -> still no suspend timer (both are required)
out=$(run_run SUSPEND_TIMEOUT=1200 SUSPEND_CMD=)
echo "$out" | grep -q '1200' \
  && fail "suspend timer added with SUSPEND_CMD empty: $out" || :

# --- AND IT REFUSES TO ARM AT ALL when vigilant cannot be resolved ----------
# The guard that makes the rest of this file safe to trust. swayidle-mgr's one
# job is the idle-LOCK timer, and without `vigilant` it cannot do it, so it
# must abort LOUDLY rather than arm timers that fire into nothing.
#
# That is not a hypothetical failure mode, it is the 2026-09-12 outage: a sweep
# removed the binary a running swayidle held in its argv, the 480s idle-lock
# fired into a missing path from then on, and NOTHING noticed for hours. It is
# also the failure the shared-command migration would otherwise re-create:
# publishing `vigilant` deletes the ~/.local/bin copy this used to hardcode.
_rc=0
_out=$(env -i PATH="$T/bin:/usr/bin:/bin" HOME="$T" LOCK_TIMEOUT=480 \
  BLANK_DELAY=120 VIGILANT_CMD=/nonexistent/vigilant SELF=self \
  SUSPEND_TIMEOUT= SUSPEND_CMD= \
  sh -c "set -eu
$runfn
_run" 2>&1) || _rc=$?
[ "$_rc" != 0 ] || fail "_run armed the idle timer with an unresolvable
'vigilant'; that timer fires into nothing, silently, forever"
case "$_out" in
  *"cannot resolve"*"vigilant"*) ;;
  *) printf '%s\n' "$_out" >&2
     fail "the refusal did not name what could not be resolved" ;;
esac
echo "$_out" | grep -q 'timeout 480' \
  && fail "it printed a timer list despite refusing; the guard is too late" || :

# --- `argv` PRINTS WHAT A FRESH LAUNCH WOULD ARM ---------------------------
# A DAEMON PINS ITS ARGV AT START, so deploying new code does not reach a
# RUNNING timer: every config-level check passes while the process keeps what
# it resolved at launch. That has bitten three times here: a swept binary a
# running swayidle still pointed at, a heartbeat armed nowhere, and a watchdog
# that then accused the healthy timer of being wedged.
#
# The integrator compares this against /proc/<pid>/cmdline and restarts on a
# difference, so it has to come from the SAME code path that arms it. A second
# function describing the argv would be a second source of truth for exactly
# the thing not to have two of.
# FLATTENED, because argv prints ONE ARGUMENT PER LINE, which is what makes
# it safe to consume, so a grep for "timeout 480" can never match the raw
# output. The integrator joins it the same way before comparing.
out=$(run_run SUSPEND_TIMEOUT= SUSPEND_CMD= ARGV_ONLY=1 | tr '\n' ' ')
echo "$out" | grep -q 'timeout 480' \
  || fail "argv did not report the lock timer: $out"
echo "$out" | grep -q 'idle-tick' \
  || fail "argv did not report the heartbeat, which is the one thing a stale
daemon is missing and therefore the whole reason to compare"

# A LOGIND-DEPENDENT EVENT MUST BE ARMED, and it looks like a no-op, which is
# exactly why it needs an assertion: swayidle only opens its logind connection
# when one is configured, and without that connection it never reads
# BlockInhibited, so a `what=idle` inhibitor is taken correctly by the asking
# app and consulted by nobody. That is how a Zoom call reached the 480s
# deadline on a live box and got the microphone muted mid meeting.
#
# ANYONE TIDYING would delete `after-resume true` as dead weight, and nothing
# observable would change until the next call. Measured in
# test/session-inhibit.t: timeout/resume alone FIRES through a held inhibitor,
# and either of these arms defers it.
# ONLY THESE TWO TOKENS, and not `lock`/`unlock`, for two reasons. They are the
# arms measured to work, and `lock`/`unlock` are rejected by design because
# they duplicate vigilance's own Session.Lock listener. But the deciding reason
# is mechanical: the FIRST version of this assertion accepted `(^| )lock `, and
# it matched ` lock ` inside the `vigilant go lock` COMMAND, so it passed with
# the arm deleted. A mutation caught it. Same shape as swayidle-due's old
# `index(cmd, "lock")`, which also matched "unlock".
echo "$out" | grep -Eq '(^| )(after-resume|before-sleep) ' \
  || fail "argv arms no logind-dependent event, so swayidle never connects to
logind and a held idle inhibitor is read by nothing. An app in a call cannot
defer the idle lock. argv was: $out"

# THE RESUME ARM MUST NOT BE ABLE TO DESCEND, and the argv is where that is
# visible: the verb is the whole of it. A resume is an ASCENT, and a plain
# declarative `go lock` cannot say so, so when this arm meets a ladder already
# at `open` it travels DOWN and locks a screen in use. It happened on manifold
# on 2026-10-20: the box resumed from S3, the S3 unit ascended, a fingerprint
# unlock finished 1.5s later, and this arm arrived third and re-locked the
# session. Two callers answer one resume and the crossing lock serialises them,
# so a fast unlock lands between them.
#
# ASSERTED ON THE QUALIFIER rather than on the absence of anything, because
# that is the half a revert removes: the eleven healthy `wake: sleep -> lock`
# crossings in that log look identical under either verb, so no assertion about
# an ascent can tell them apart. Only the words can.
echo "$out" | grep -q 'resume env VIGILANCE_SOURCE=input [^ ]* go lock atmost' \
  || fail "the resume arm does not carry \`atmost\`. A resume is an ascent, and
a plain \`go lock\` from 'open' DESCENDS: this arm then locks the screen of a
user who has already unlocked. argv was: $out"

# IT MUST NOT LAUNCH. The comparison runs on every apply, and a query that
# starts a second idle timer would be worse than the drift it detects.
#
# TOLD APART BY LINE COUNT, which is the only thing that distinguishes them
# here: the stub prints every argument on ONE line, `argv` prints one PER line.
# Flattening for the greps above erases exactly that difference, so this
# assertion has to run on the raw output: a mutation that ignored ARGV_ONLY
# and exec'd the stub survived until it did.
_raw=$(run_run SUSPEND_TIMEOUT= SUSPEND_CMD= ARGV_ONLY=1 | wc -l)
[ "$_raw" -gt 1 ] || fail "argv produced $_raw line(s). That is what the stub
prints when it is EXECUTED, so the query launched the timer instead of
describing it: on a real box, a second idle daemon on every apply"

# ...and the seam still appears when set, so argv reports the real list rather
# than a hardcoded sketch of it.
out=$(run_run SUSPEND_TIMEOUT=1200 SUSPEND_CMD=/bin/echo ARGV_ONLY=1 \
      | tr '\n' ' ')
echo "$out" | grep -q 'timeout 1200 /bin/echo' \
  || fail "argv omitted the idle-suspend seam, so a box with one would be
restarted on every apply for a difference that is not real"

# THE SAME ARGV WHICHEVER PATH RAN IT. The unit runs the script as
# libexec/../bin/swayidle-mgr, a shell through the /usr/local/bin link; SELF
# was `command -v "$0"`, so each baked its own spelling into every callback
# and the integrator's compare never matched the running timer (tackup,
# 2027-01-01). The real script, not the lifted _run: SELF is set outside it.
mkdir -p "$T/pkg/bin" "$T/pkg/libexec" "$T/lnk" "$T/xrd"
cp "$HERE/bin/swayidle-mgr" "$T/pkg/bin/swayidle-mgr"
chmod +x "$T/pkg/bin/swayidle-mgr"
ln -s "$T/pkg/bin/swayidle-mgr" "$T/lnk/swayidle-mgr"
_argv_via() {
  env -i PATH="$T/bin:/usr/bin:/bin" HOME="$T" XDG_RUNTIME_DIR="$T/xrd" \
    WAYLAND_DISPLAY=wayland-9 VIGILANT_CMD=/bin/true "$1" argv
}
_a1=$(_argv_via "$T/pkg/libexec/../bin/swayidle-mgr") \
  || fail "argv via the unit's path failed"
_a2=$(_argv_via "$T/lnk/swayidle-mgr") || fail "argv via a link failed"
[ "$_a1" = "$_a2" ] || fail "argv depends on the path that ran it:
via ..: $(printf '%s' "$_a1" | tr '\n' ' ')
via link: $(printf '%s' "$_a2" | tr '\n' ' ')"
_real=$(readlink -f "$T/pkg/bin/swayidle-mgr")
case $_a1 in *"$_real event idle-lock"*) ;;
  *) fail "argv's callbacks do not name the resolved script: $_a1" ;; esac

pass
