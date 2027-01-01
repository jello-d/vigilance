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
# A caller's integrator (drydock, the VM rig) would turn every "install
# refuses off a terminal" case below into a warning.
unset DEPS_INTEGRATOR 2>/dev/null || :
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

# --- 4. deps install, and install's deps hook (deps_install, deps_ensure) --
# One runtime dep, a file the stub apt-get creates; sudo and apt only log.
# THE STUB sudo RESETS THE ENVIRONMENT, as the real one does, so the paths
# are baked into the stubs and nothing passes through by accident.
mkdir -p "$T/dstub"
cat > "$T/dstub/apt-get" <<STUB
#!/bin/sh
echo "apt-get \$*" >> "$T/dlog"
shift
for p; do : > "$T/dhave-\${p#pkg-}"; done
STUB
cat > "$T/dstub/sudo" <<STUB
#!/bin/sh
echo "sudo \$*" >> "$T/dlog"
exec env -i PATH="\$PATH" HOME="\$HOME" "\$@"
STUB
chmod +x "$T/dstub/apt-get" "$T/dstub/sudo"
printf 'runtime file %s pkg-a\n' "$T/dhave-a" > "$T/dlist"
_di() {   # the setup.sh, the stubs first on PATH, every prefix in T
  mkdir -p "$T/acpi" "$T/cfg"
  env PATH="$T/dstub:$PATH" VIGILANCE_DEPS_LIST="$T/dlist" \
    PREFIX="$T/dpfx" XDG_BIN_HOME="$T/dpfx/bin" \
    XDG_DATA_HOME="$T/dpfx/share" XDG_CONFIG_HOME="$T/cfg" NO_COLOR=1 \
    VIGILANCE_ACPI_EVENTS="$T/acpi" sh "$HERE/setup.sh" "$@"
}
_rc=0; _di deps install bogus >/dev/null 2>&1 || _rc=$?
[ "$_rc" = 1 ] || fail "deps install took a bad scope (exit $_rc)"
_rc=0; _di deps frob >/dev/null 2>&1 || _rc=$?
[ "$_rc" = 1 ] || fail "deps took a word other than install (exit $_rc)"
rm -f "$T/dlog" "$T/dhave-a"
_di deps install > "$T/di.out" 2>&1 \
  || fail "deps install failed: $(cat "$T/di.out")"
[ -e "$T/dhave-a" ] || fail "deps install did not install the missing dep"
# AS ROOT (the VM guest) apt runs directly and nothing asks: deps_lib's
# rule, so the expectation follows the runner's uid.
if [ "$(id -u)" = 0 ]; then
  grep -qx 'apt-get install pkg-a' "$T/dlog" \
    || fail "deps install as root was not one apt-get: $(cat "$T/dlog")"
  ! grep -q '^sudo' "$T/dlog" || fail "deps install as root ran sudo"
  grep -q 'installing: apt-get install pkg-a' "$T/di.out" \
    || fail "deps install as root did not say what: $(cat "$T/di.out")"
else
  grep -qx 'sudo apt-get install pkg-a' "$T/dlog" \
    || fail "deps install was not one sudo apt-get: $(cat "$T/dlog")"
  grep -q 'needs root' "$T/di.out" \
    || fail "deps install did not say root is needed: $(cat "$T/di.out")"
fi
rm -f "$T/dlog" "$T/dhave-a"
_o=$(_di install 2>&1 </dev/null) \
  && fail "an install off a terminal with a dep missing passed: $_o"
case $_o in *'deps install (it needs root'*) ;;
  *) fail "the failed install did not name the command: $_o" ;; esac
[ ! -e "$T/dlog" ] || fail "an install off a terminal ran apt"
[ ! -e "$T/dpfx/bin/vigilant" ] \
  || fail "the failed install placed vigilant before its deps were met"
_o=$(DEPS_INTEGRATOR=drydock _di install 2>&1 </dev/null) \
  || fail "under an integrator, a missing dep failed the install: $_o"
case $_o in *'WARNING: missing runtime dep'*) ;;
  *) fail "under an integrator, the miss was not named: $_o" ;; esac
_o=$(_check "$T/dlist")
case $_o in *'[FAIL] missing runtime dep'*) ;;
  *) fail "check did not FAIL the missing dep: $_o" ;; esac
_o=$(VIGILANCE_DEPS_LIST="$T/dlist" env PREFIX="$T/dpfx" \
  XDG_BIN_HOME="$T/dpfx/bin" XDG_DATA_HOME="$T/dpfx/share" \
  XDG_CONFIG_HOME="$T/cfg" NO_COLOR=1 VIGILANCE_ACPI_EVENTS="$T/acpi" \
  sh "$HERE/setup.sh" check 2>&1) || :
case $_o in *'run: '*'setup.sh deps install (it needs root'*) ;;
  *) fail "check's FAIL did not name the remedy: $_o" ;; esac

pass "the verb ($_n deps, option 1, unknown verb 2), check's runtime FAIL,"\
" test WARN, optional unprobed, malformed FAIL, dep_pkg; deps install (bad"\
" scope 1, one sudo apt-get), install fails off a terminal naming the"\
" command and placing nothing, warns under an integrator, check's remedy"
