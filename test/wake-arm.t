#!/bin/sh
# test/wake-arm.t - a dark screen on wlroots always has a keypress wake armed.
#
# The way back from `sleep` used to be ONLY the idle timer's `resume`, which
# swayidle arms only after its own timeout fired. A hand-run `go sleep` armed
# nothing and stranded a DPMS-off panel (dragonfly, 2026-12-28). wake-arm arms
# a waker of its own at every dark crossing. Asserted here: what it spawns
# (name, argv, session), that arming is idempotent, that `wake` and the
# waker's own resume both end it and neither kills a stranger, what verify
# reports, and that every way of failing to arm says so instead of passing.
#
# swayidle and vigilant are stubbed: recorders standing in for the
# compositor's idle protocol and the runner, as every hook test does.
set -eu
. "$(dirname "$0")/harness_lib"
harness_init wake-arm

WA=$HERE/libexec/hooks/wake-arm
SD=$T/state
mkdir -p "$SD" "$T/stub" "$T/run"

# A REAL listening socket, because the hook asks `-S`, not "is it set".
command -v python3 >/dev/null 2>&1 || fail "the test host lacks python3"
python3 -c 'import socket, sys
s = socket.socket(socket.AF_UNIX); s.bind(sys.argv[1])' "$T/run/wl-test"

# The stub swayidle records its argv and stays alive as a SHELL, so its comm
# is the link name the hook ran it through. It ends itself after 20s so a
# failing case cannot leave it behind.
cat > "$T/stub/swayidle" <<EOF
#!/bin/sh
for a; do printf '<%s>\n' "\$a"; done > "$T/argv"
printf '%s\n' "\$WAYLAND_DISPLAY" > "$T/wl"
n=0; while [ \$n -lt 20 ]; do sleep 1; n=\$((n + 1)); done
EOF
cat > "$T/stub/vigilant" <<EOF
#!/bin/sh
printf '%s|%s\n' "\$VIGILANCE_SOURCE" "\$*" >> "$T/vig-calls"
EOF
chmod +x "$T/stub/swayidle" "$T/stub/vigilant"

_run() {   # <edge> [kind] [extra env...]
  _e=$1; _k=${2:-act}
  shift; [ $# -gt 0 ] && shift
  env VIGILANCE_EDGE="$_e" VIGILANCE_KIND="$_k" VIGILANCE_STATE_DIR="$SD" \
    XDG_RUNTIME_DIR="$T/run" WAYLAND_DISPLAY=wl-test \
    PATH="$T/stub:$PATH" "$@" "$WA" "$_e" 2>>"$T/stderr"
}
_pid() { cat "$SD/.pid" 2>/dev/null || true; }
_alive() { [ -n "$1" ] && [ -d "/proc/$1" ]; }
_reap() { _p=$(_pid); _alive "$_p" && kill -KILL "$_p" 2>/dev/null; :; }

# --- no compositor: n/a at a dark edge, act and verify -----------------------
for _k in act verify; do
  _rc=0
  # The runtime dir is PINNED: unpinned, discovery read the developer's own
  # and armed a waker on the live session (the seam trap).
  env VIGILANCE_EDGE=sleep VIGILANCE_KIND=$_k VIGILANCE_STATE_DIR="$SD" \
    XDG_RUNTIME_DIR="$T/run" PATH="$T/stub:$PATH" WAYLAND_DISPLAY= \
    "$WA" sleep 2>>"$T/stderr" || _rc=$?
  [ "$_rc" = 78 ] || fail "with no WAYLAND_DISPLAY a dark $_k exited $_rc,
not 78: nothing wlroots-shaped darkened the screen, so there is nothing to arm"
done
_rc=0; _run sleep act WAYLAND_DISPLAY=gone || _rc=$?
[ "$_rc" = 78 ] || fail "a WAYLAND_DISPLAY naming no socket exited $_rc, not 78"
[ ! -e "$SD/.pid" ] || fail "an n/a decline still spawned a waker"

# --- a caller WITHOUT WAYLAND_DISPLAY still arms: the socket is found -------
# The resume unit has none; a waker it could not arm is a dark screen with
# no keypress way back. Discovery is hook_lib's, one `wayland-*` socket.
mkdir -p "$T/disc"
python3 -c 'import socket, sys
s = socket.socket(socket.AF_UNIX); s.bind(sys.argv[1])' "$T/disc/wayland-5"
_rc=0
env VIGILANCE_EDGE=sleep VIGILANCE_KIND=act VIGILANCE_STATE_DIR="$SD" \
  XDG_RUNTIME_DIR="$T/disc" PATH="$T/stub:$PATH" WAYLAND_DISPLAY= \
  "$WA" sleep 2>>"$T/stderr" || _rc=$?
[ "$_rc" = 0 ] || fail "with no WAYLAND_DISPLAY but one compositor socket,
the dark act exited $_rc instead of arming"
_n=0
while [ ! -s "$T/wl" ] && [ "$_n" -lt 30 ]; do sleep 0.1; _n=$((_n + 1)); done
[ "$(cat "$T/wl" 2>/dev/null)" = wayland-5 ] || fail "the waker was not
handed the discovered socket (got '$(cat "$T/wl" 2>/dev/null)')"
_reap; rm -f "$SD/.pid" "$SD/.idle-seen" "$T/wl" "$T/argv"

# --- a dark act arms one waker, under its own name ---------------------------
_run sleep || fail "wake-arm failed to arm at the dark 'sleep' edge"

# --- its bookkeeping is invisible to report's saved-level scan --------------
# report reads every UNDOTTED file holding a number as a brightness save not
# yet restored, so a pid kept there is a FAIL at every lit rung (found by the
# VM's session-ladder.t). The contract is the dot, so assert it directly.
for _f in "$SD"/*; do
  [ -f "$_f" ] || continue
  case "$(cat "$_f" 2>/dev/null)" in ''|*[!0-9]*) continue ;; esac
  fail "wake-arm keeps '$(basename "$_f")', an undotted file holding a
number, which report reads as an unrestored saved level"
done

P=$(_pid)
_alive "$P" || fail "wake-arm exited 0 and no waker is running"
[ "$(cat "/proc/$P/comm")" = vigilance-wake ] || fail "the waker's comm is
'$(cat "/proc/$P/comm")', not vigilance-wake. Under the name swayidle,
swayidle-mgr's stop sweeps it and report reads it as the idle timer"
[ "$(ps -o sid= -p "$P" | tr -d ' ')" = "$P" ] || fail "the waker is not
its own session leader, so the runner's bounded timeout can reach it"
grep -qx '<timeout>' "$T/argv" && grep -qx '<1>' "$T/argv" \
  || fail "the waker does not arm a 1s timeout: $(cat "$T/argv")"
grep -qx "<touch \"$SD/.idle-seen\">" "$T/argv" \
  || fail "the waker's timeout does not stamp idle-seen: $(cat "$T/argv")"
_res=$(sed -n '/^<resume>$/{n;p;}' "$T/argv" | sed 's/^<//; s/>$//')
case "$_res" in
  "env VIGILANCE_SOURCE=wake-arm $T/stub/vigilant go lock atmost;"*) ;;
  *) fail "the waker's resume is not an attributed 'go lock atmost': $_res" ;;
esac
case "$_res" in *"kill -KILL $P") ;; *) fail "the waker's resume does not
end the waker itself (pid $P): $_res" ;; esac

# --- arming is idempotent ---------------------------------------------------
_run suspend || fail "a second dark edge failed with a waker already armed"
[ "$(_pid)" = "$P" ] || fail "a second dark edge replaced a live waker"
_alive "$P" || fail "a second dark edge killed the live waker"

# --- verify at a dark rung -------------------------------------------------
_rc=0; _run sleep verify || _rc=$?
[ "$_rc" = 1 ] || fail "verify passed a waker that never saw its 1s of idle
(rc $_rc); under an idle inhibitor its resume is never armed"
grep -q 'never saw 1s of idle' "$T/stderr" || fail "the unarmed-resume
verdict does not say why"
rm -f "$SD/.idle-seen"
# A WAKER SECONDS OLD gets its 1s of idle before the verdict: a verify run in
# the same second as the crossing must wait for the stamp, not fail on it.
touch "$SD/.pid"
( sleep 1; : > "$SD/.idle-seen" ) &
_run sleep verify || fail "verify failed a waker whose 1s of idle arrived
during the verify; a check run straight after the crossing reports a false
FAIL (the VM's session-greeter.t does exactly that)"
_run sleep verify || fail "verify failed a live waker that has armed"
_run resume verify || fail "verify failed a live waker at the resume edge"

# --- lock and unlock act on nothing; lit verify sees the leftover ----------
_run lock || fail "the lock edge failed"
_run unlock || fail "the unlock edge failed"
_alive "$P" || fail "a lock or unlock edge killed the waker"
_rc=0; _run unlock verify || _rc=$?
[ "$_rc" = 1 ] || fail "a lit verify passed with a waker still listening"
grep -q 'outlived the dark rung' "$T/stderr" || fail "the leftover-waker
verdict does not say what is wrong"

# --- wake disarms, and the dark verify then fails -------------------------
_run wake || fail "the wake edge failed"
sleep 0.2
_alive "$P" && fail "the wake edge left the waker (pid $P) running"
[ ! -e "$SD/.pid" ] && [ ! -e "$SD/.idle-seen" ] \
  || fail "the wake edge left the waker's state behind"
_run wake verify || fail "a lit verify failed with no waker left"
_rc=0; _run sleep verify || _rc=$?
[ "$_rc" = 1 ] || fail "verify passed a dark rung with no waker (rc $_rc)"
grep -q 'no keypress waker is armed' "$T/stderr" || fail "the missing-waker
verdict does not say a keypress will not wake the screen"

# --- the waker's own resume wakes, then ends the waker --------------------
_run sleep || fail "re-arming after a wake failed"
P=$(_pid)
_res=$(sed -n '/^<resume>$/{n;p;}' "$T/argv" | sed 's/^<//; s/>$//')
: > "$T/vig-calls"
sh -c "$_res" || fail "the waker's resume command failed"
sleep 0.2
[ "$(cat "$T/vig-calls")" = "wake-arm|go lock atmost" ] || fail "the resume
ran '$(cat "$T/vig-calls")', not an attributed 'go lock atmost'"
_alive "$P" && fail "the waker survived its own resume"

# --- a stamp from a dead waker does not vouch for a new one ---------------
# A waker killed from outside leaves its idle-seen; the next one has not yet
# armed its resume, and verify must not borrow the old stamp.
_run sleep || fail "re-arming after the resume failed"
P=$(_pid)
: > "$SD/.idle-seen"
kill -KILL "$P"; sleep 0.2
_run sleep || fail "re-arming over a killed waker failed"
_rc=0; _run sleep verify || _rc=$?
[ "$_rc" = 1 ] || fail "verify passed a fresh waker on a dead one's stamp"
_reap

# --- neither path kills a stranger holding a recycled pid -----------------
sleep 30 &
S=$!
printf '%s\n' "$S" > "$SD/.pid"
_run wake || fail "the wake edge failed over a recycled pid"
_alive "$S" || fail "the wake edge killed a process that is not a waker"
_res2=$(printf '%s' "$_res" | sed "s/$P/$S/g")
sh -c "$_res2" || :
_alive "$S" || fail "a resume whose waker is gone killed the recycled pid"
kill "$S" 2>/dev/null || :

# --- every way of failing to arm is a FAILURE, not n/a ---------------------
# A compositor is reachable, so `dpms` can power the screen off; a waker
# that cannot be armed strands it.
mkdir -p "$T/bare"
for _t in readlink dirname cat rm ln setsid sh sleep touch; do
  _p=$(command -v "$_t") || fail "the test host lacks $_t"
  ln -sf "$_p" "$T/bare/$_t"
done
_rc=0
env VIGILANCE_EDGE=sleep VIGILANCE_STATE_DIR="$SD" XDG_RUNTIME_DIR="$T/run" \
  WAYLAND_DISPLAY=wl-test PATH="$T/bare" "$WA" sleep 2>>"$T/stderr" || _rc=$?
[ "$_rc" = 1 ] || fail "with swayidle absent wake-arm exited $_rc, not 1"
grep -q 'swayidle is not installed' "$T/stderr" || fail "the absent-swayidle
failure does not name swayidle"
ln -sf "$T/stub/swayidle" "$T/bare/swayidle"
_rc=0
env VIGILANCE_EDGE=sleep VIGILANCE_STATE_DIR="$SD" XDG_RUNTIME_DIR="$T/run" \
  WAYLAND_DISPLAY=wl-test PATH="$T/bare" "$WA" sleep 2>>"$T/stderr" || _rc=$?
[ "$_rc" = 1 ] || fail "with vigilant absent wake-arm exited $_rc, not 1"
printf '#!/bin/sh\nexit 0\n' > "$T/stub/swayidle"
_rc=0; _run sleep || _rc=$?
[ "$_rc" = 1 ] || fail "a waker that died at once was claimed (rc $_rc)"
grep -q 'exited at once' "$T/stderr" || fail "the died-at-once failure does
not say so"
[ ! -e "$SD/.pid" ] || fail "a dead waker's pid file was left behind"

# --- a captured tier does not wait on the waker -----------------------------
cat > "$T/stub/swayidle" <<'EOF'
#!/bin/sh
n=0; while [ $n -lt 20 ]; do sleep 1; n=$((n + 1)); done
EOF
_t0=$(date +%s)
_out=$(_run sleep) || fail "arming under a captured stdout failed"
[ $(( $(date +%s) - _t0 )) -lt 5 ] || fail "a captured tier waited on the
waker: its descriptors are still the hook's"
_reap

pass
