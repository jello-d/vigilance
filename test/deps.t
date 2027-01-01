#!/bin/sh
# test/deps.t - `setup.sh deps` and the check's deps section.
#
# share/deps is the package's ONLY list of system deps, read by drydock (it
# installs a runtime or test dep whose probe fails) and by `check`. The
# contract (shared-notes _install-placement.md): `deps` prints the validated
# list and exits 0, refuses any option with 1, and an unknown verb is 2
# ("not adopted"); check FAILs a missing runtime dep naming its package,
# WARNs a missing test dep, never probes an optional one, and FAILs a
# malformed list rather than probing nothing in silence.
set -eu
. "$(dirname "$0")/harness_lib"
harness_init deps
. "$HERE/lib/deps_lib"

# --- 1. the verb: the list, validated, and only the list ------------------
_got=$(sh "$HERE/setup.sh" deps) || fail "setup.sh deps exited non-zero"
_want=$(deps_lines < "$HERE/share/deps") || fail "share/deps is malformed"
[ "$_got" = "$_want" ] || fail "setup.sh deps is not share/deps, validated"
_n=$(printf '%s\n' "$_got" | awk 'NF { n++ } END { print n + 0 }')
[ "$_n" -gt 0 ] || fail "setup.sh deps printed no deps"
_rc=0; sh "$HERE/setup.sh" deps --all >/dev/null 2>&1 || _rc=$?
[ "$_rc" = 1 ] || fail "setup.sh deps with an option exited $_rc, not 1"
_rc=0; sh "$HERE/setup.sh" no-such-verb >/dev/null 2>&1 || _rc=$?
[ "$_rc" = 2 ] || fail "an unknown verb exited $_rc, not 2 (not adopted)"

# --- 2. check: each scope's verdict, from a list it can fail --------------
_check() {   # <list> -> the check's output, deps lines only
  mkdir -p "$T/acpi" "$T/cfg"
  env PREFIX="$T/pfx" XDG_BIN_HOME="$T/pfx/bin" XDG_DATA_HOME="$T/pfx/share" \
    XDG_CONFIG_HOME="$T/cfg" VI_VENV="$T/venv" VI_BIN="$T/bin" NO_COLOR=1 \
    VIGILANCE_ACPI_EVENTS="$T/acpi" VIGILANCE_DEPS_LIST="$1" \
    sh "$HERE/setup.sh" check 2>&1 \
    | grep -E 'runtime dep|test dep|runtime and test deps|is malformed' \
    || true
}
cat > "$T/list" <<L
runtime cmd sh dash
runtime cmd vigilance-no-such-cmd pkg-one
test cmd vigilance-no-such-test pkg-two
optional cmd vigilance-no-such-opt pkg-three
L
_out=$(_check "$T/list")
printf '%s\n' "$_out" | grep -q \
  '\[FAIL\] missing runtime dep: cmd vigilance-no-such-cmd (install pkg-one)' \
  || fail "a missing runtime dep was not a FAIL naming its package:
$_out"
printf '%s\n' "$_out" | grep -q \
  '\[WARN\] missing test dep: cmd vigilance-no-such-test (install pkg-two)' \
  || fail "a missing test dep was not a WARN naming its package:
$_out"
if printf '%s\n' "$_out" | grep -q 'pkg-three'; then
  fail "an optional dep was probed and reported: $_out"
fi
printf 'runtime cmd sh dash\n' > "$T/good"
_check "$T/good" | grep -q '\[OK\] *1 runtime and test deps present' \
  || fail "a met list did not say what it counted: $(_check "$T/good")"
printf 'runtime cmd sh\n' > "$T/bad"
_check "$T/bad" | grep -q '\[FAIL\] bad is malformed' \
  || fail "a malformed list was not a FAIL: $(_check "$T/bad")"
_rc=0; VIGILANCE_DEPS_LIST=$T/bad sh "$HERE/setup.sh" deps >/dev/null 2>&1 \
  || _rc=$?
[ "$_rc" = 1 ] || fail "deps over a malformed list exited $_rc, not 1"

# --- 3. a test skip names the package FROM the list -----------------------
[ "$(dep_pkg setfacl)" = acl ] || fail "dep_pkg did not read share/deps"

pass "the verb ($_n deps, option 1, unknown verb 2), check's runtime FAIL,"\
" test WARN, optional unprobed, malformed FAIL, dep_pkg"
