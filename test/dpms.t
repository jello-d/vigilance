#!/bin/sh
# test/dpms.t - dark at the right level, in BOTH directions, and nothing else.
#
# `dpms` powers outputs OFF at a dark rung and ON at a lit one. It was ON-only
# while powering an output off destroyed views on an older Wayfire/wlroots
# build; that no longer reproduces where it is wired (20 of 20 cycles kept
# every view on dragonfly), and the gate for a box where it might is the
# integrator's WIRING, not this hook. So what is asserted now is the shape:
# each direction does its own half and never the other's, an edge with no
# intent does nothing, a verify only reads, and a decline at a dark edge is
# 78 so a tier where nothing darkened cannot read as one that did.
#
# STUBBING wlopm IS WITHIN THE RULES. The substrate rule is that actuators may
# be stubbed and the TRUST ROOT may not: a stubbed `systemctl` lies about system
# state, but a stubbed `wlopm` is a recorder standing in for hardware, which is
# what every other hook test does. It is also the only way to assert what was
# NOT called.
set -eu
. "$(dirname "$0")/harness_lib"
. "$(dirname "$0")/scenario_lib"
scenario_init dpms

DPMS=$HERE/libexec/hooks/dpms
CALLS=$T/wlopm-calls

# A recorder wlopm. With no arguments it LISTS (the hook uses a bare `wlopm` as
# its "can we talk to a compositor at all" probe); with arguments, it records.
_stub_wlopm() {   # <listing>
  mkdir -p "$T/stub"
  cat > "$T/stub/wlopm" <<EOF
#!/bin/sh
if [ \$# -eq 0 ]; then printf '%s\n' "$1"; exit 0; fi
printf '%s\n' "\$*" >> "$CALLS"
exit 0
EOF
  chmod +x "$T/stub/wlopm"
}

_run() {   # <edge> [kind]
  VIGILANCE_EDGE="$1" VIGILANCE_KIND="${2:-act}" \
    VIGILANCE_INTENT="$(_intent "$1")" \
    PATH="$T/stub:$PATH" "$DPMS" "$1" 2>>"$T/stderr"
}

# The intent table, stated here independently so the test is not merely agreeing
# with whatever the runner exports. If these two ever disagree, that is the bug.
_intent() {
  case "$1" in
    sleep|suspend|resume) echo dark ;;
    wake|lock|unlock)     echo lit ;;
    *)                    echo none ;;
  esac
}

# --- each direction does its OWN half and never the other's ---------------
for _e in sleep suspend resume; do
  : > "$CALLS"
  _stub_wlopm "DP-1 on
DP-2 on"
  _run "$_e" || fail "dpms failed on the dark '$_e' edge"
  grep -qx -- "--off \*" "$CALLS" || fail "dpms did not power every output off
on the dark '$_e' edge (calls: $(cat "$CALLS"))"
  ! grep -q -- "--on" "$CALLS" || fail "dpms issued --on at a dark edge"
done
for _e in wake; do
  : > "$CALLS"
  _run "$_e" || fail "dpms failed on wake"
  grep -qx -- "--on \*" "$CALLS" || fail "dpms did not assert outputs ON at a
lit edge, so the way back from a dark rung does nothing"
  ! grep -q -- "--off" "$CALLS" || fail "dpms issued --off at a lit edge"
done

# --- lock and unlock ACT on nothing: their intent is a verify-only one ------
# Powering outputs off at `lock` would blank a screen the user may still be
# reading the lock prompt on; on at `unlock` belongs to wake's ascent.
: > "$CALLS"
for _e in lock unlock; do
  _run "$_e" || fail "dpms failed acting on '$_e'"
done
[ ! -s "$CALLS" ] || fail "dpms wrote to the compositor on lock/unlock:
$(cat "$CALLS")"

# --- a wlopm that fails while the compositor answers is a FAILURE ----------
mkdir -p "$T/stub"
printf '#!/bin/sh\n[ $# -eq 0 ] && { echo "DP-1 on"; exit 0; }\nexit 1\n' \
  > "$T/stub/wlopm"
chmod +x "$T/stub/wlopm"
_rc=0; _run sleep || _rc=$?
[ "$_rc" = 1 ] || fail "dpms exited $_rc when wlopm --off failed against a
reachable compositor; that is a mechanism that did not act, not n/a"

# --- VERIFY reads the listing back, and an `off` output at a lit rung is drift
: > "$CALLS"
_stub_wlopm "DP-1 on
DP-2 off"
if _run lock verify; then
  fail "dpms verify passed with an output 'off' at a lit rung; that is exactly
the drift this tier exists to report"
fi
[ ! -s "$CALLS" ] || fail "dpms verify WROTE to the compositor; a verify must
change nothing, it only reads"

# ...and agrees when every output is on.
_stub_wlopm "DP-1 on
DP-2 on"
_run lock verify || fail "dpms verify failed with all outputs on"

# --- at a DARK rung an output still ON is the drift -------------------------
: > "$CALLS"
_stub_wlopm "DP-1 off
DP-2 on"
if _run sleep verify; then
  fail "dpms verify passed at a dark rung with DP-2 still on"
fi
grep -q 'DP-2' "$T/stderr" || fail "dpms verify did not name the lit output"
_stub_wlopm "DP-1 off
DP-2 off"
_run sleep verify || fail "dpms verify failed with every output off at sleep"
[ ! -s "$CALLS" ] || fail "dpms verify WROTE to the compositor at a dark rung"

# --- NO REACHABLE COMPOSITOR IS n/a, NOT FAILURE ---------------------------
# These hooks also run in MACHINE scope, where the greeter's session may not be
# ours to talk to. A hook that failed there would alert on every greeter edge,
# which is how a supervisor teaches its human to ignore it.
mkdir -p "$T/stub"
printf '#!/bin/sh\nexit 1\n' > "$T/stub/wlopm"
chmod +x "$T/stub/wlopm"
_run wake || fail "dpms treated an unreachable compositor as a FAILURE; a
device that will not answer is absent, not drift"

_rc=0; _run sleep || _rc=$?
[ "$_rc" = 78 ] || fail "dpms exited $_rc at a dark edge with no reachable
compositor; it darkened nothing, so it must decline (78), not confirm (0)"

# An empty listing is the same case: talking to something that reports no
# outputs is not a compositor we can act on.
printf '#!/bin/sh\n[ $# -eq 0 ] && exit 0\nexit 0\n' > "$T/stub/wlopm"
chmod +x "$T/stub/wlopm"
_run wake || fail "dpms failed on an empty output listing"

# --- wlopm ABSENT entirely degrades gracefully -----------------------------
# wlopm lives in /usr/bin next to coreutils here, so "absent" cannot be arranged
# by trimming PATH: doing that removes readlink and dirname too, and the hook
# fails in its own preamble rather than on the thing under test. (It did exactly
# that on the first run of this file.) So build a PATH holding precisely the
# tools the hook needs and nothing else.
mkdir -p "$T/nowlopm"
for _t in readlink dirname awk cat rm; do
  _p=$(command -v "$_t") || fail "the test host lacks $_t"
  ln -sf "$_p" "$T/nowlopm/$_t"
done
[ ! -e "$T/nowlopm/wlopm" ] || fail "the no-wlopm PATH still has wlopm"
# 78, NOT 0. Degrading gracefully is still the requirement; what changed is
# that "graceful" now has a word of its own. Exit 0 said "I did the work" and
# "the tool is not installed" in the same breath, so a box with no wlopm
# reported an edge where every hook CONFIRMED: the conflation the n/a
# contract was added to break, still living in the older plugins.
_rc=0
VIGILANCE_EDGE=wake VIGILANCE_KIND=act VIGILANCE_INTENT=lit \
  PATH="$T/nowlopm" "$DPMS" wake 2>>"$T/stderr" || _rc=$?
[ "$_rc" = 78 ] || fail "with wlopm absent dpms exited $_rc, not 78. It must
DECLINE: a shipped plugin has to degrade gracefully on a box without its tool,
and 0 would count it as a hook that checked something"

pass
