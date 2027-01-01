#!/bin/sh
# test/no-escalation.t - the README's privilege promise, made checkable.
#
# "The tools and hooks never escalate": no sudo, pkexec, doas, run0, setcap,
# setuid bit, ambient capability or polkit policy anywhere in what ships,
# with ONE declared exception: lib/deps_lib, the fleet's installer library,
# whose `setup.sh deps install` runs `sudo apt-get install` for missing
# packages (shared-notes _install-placement.md). The README said "a property
# you can check" for months while nothing checked it; this is the check.
#
# CODE ONLY: comments are stripped first, since prose may name the tools
# (setup.sh explains why dropping a root-owned tree needs sudo). And the
# exception must still HOLD the escalation, or an exempted path could quietly
# become a second one without this file noticing.
set -eu
. "$(dirname "$0")/harness_lib"
harness_init no-escalation
cd "$HERE"

EXEMPT=lib/deps_lib
_hits= _n=0
for _f in $(git ls-files bin libexec lib systemd udev acpi indicator \
    setup.sh); do
  [ -f "$_f" ] || continue
  [ "$_f" != "$EXEMPT" ] || continue
  _n=$((_n + 1))
  _h=$(sed 's/^[[:space:]]*#.*//; s/[[:space:]]#.*//' "$_f" \
    | grep -nwE 'sudo|pkexec|doas|run0|setcap|AmbientCapabilities' \
    || true)
  _s=$(sed 's/^[[:space:]]*#.*//; s/[[:space:]]#.*//' "$_f" \
    | grep -nE 'chmod +([ugoa]*\+[rwx]*s|[0-7]?[4-7][0-7]{3})' || true)
  [ -z "$_h$_s" ] || _hits="$_hits
$_f: $_h $_s"
done
[ "$_n" -gt 20 ] || fail "scanned only $_n files; the corpus is wrong"
[ -z "$_hits" ] || fail "escalation outside $EXEMPT (the README promises the
tools and hooks never escalate):$_hits"

_pol=$(git ls-files | grep -iE '\.policy$|polkit' || true)
[ -z "$_pol" ] || fail "a polkit policy ships: $_pol"

# THE EXCEPTION STILL HOLDS IT, and exactly as documented: one sudo apt-get.
_e=$(sed 's/^[[:space:]]*#.*//' "$EXEMPT" \
  | grep -cE '^[[:space:]]*sudo apt-get install ' || true)
[ "$_e" = 1 ] || fail "$EXEMPT runs sudo apt-get $_e time(s), not 1: the
exception is no longer the one the README declares"

pass "$_n files escalate nothing; $EXEMPT holds the one sudo apt-get"
