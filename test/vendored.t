#!/bin/sh
# SPDX-License-Identifier: Apache-2.0
# vendored.t - this repo's copies of canonical files are what they claim.
# CANONICAL COPY: agent-tools lib/test/vendored.t; vendored by `vendor add`,
# kept by `vendor sync`. Edit the canonical, never a copy.
#
# Reads `vendored.list` at the repo root (found by walking up from here): per
# copy, "DEST SOURCE PATH" and an indented "sha256 HEX" line under it. Two
# questions, two dependencies:
#
#   1. EDITED IN PLACE? Each copy against the hash it was vendored at. Needs
#      nothing but this repo, so it runs everywhere, a public clone included.
#   2. BEHIND? The copy against the canonical, by `vendor check`, ONLY when
#      agent-tools is installed. When it is not, or a copy's source was not
#      given, the pass line says the comparison was skipped: optional, never
#      silent.
#
# VENDOR overrides the command (a test seam); empty means "look on PATH".
set -u
_d=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
_root=$_d
while [ ! -f "$_root/vendored.list" ]; do
  [ "$_root" != / ] || { echo "FAIL vendored: no vendored.list above $_d"
                         exit 1; }
  _root=$(dirname -- "$_root")
done

_hash() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum < "$1" | cut -d' ' -f1
  elif command -v shasum >/dev/null 2>&1; then
    shasum -a 256 < "$1" | cut -d' ' -f1
  else
    echo "FAIL vendored: no sha256sum or shasum to hash with"; exit 1
  fi
}

# One line per copy, "DEST SOURCE PATH HASH"; `-` for a missing hash.
_recs=$(awk '/^[ \t]*(#|$)/ { next }
  /^[ \t]/ { if (n && $1 == "sha256") h = $2; next }
  { if (n) print d, s, p, (h == "" ? "-" : h)
    d = $1; s = $2; p = $3; h = ""; n = 1 }
  END { if (n) print d, s, p, (h == "" ? "-" : h) }' "$_root/vendored.list")
_n=0 _bad=
while read -r _f _s _p _h _x; do
  case ${_f:-#} in \#*) continue ;; esac
  _n=$((_n + 1))
  if [ ! -f "$_root/$_f" ]; then _bad="$_bad
  $_f: listed but missing"
  elif [ "$(_hash "$_root/$_f")" != "${_h:-}" ]; then _bad="$_bad
  $_f: EDITED IN PLACE; move the edit into ${_s:-?} ${_p:-?}"
  fi
done <<EOF
$_recs
EOF
[ "$_n" -gt 0 ] || { echo "FAIL vendored: vendored.list lists no copies"
                     exit 1; }
[ -z "$_bad" ] || { printf 'FAIL vendored: %s\n' "$_bad"; exit 1; }

_v=${VENDOR-}
[ -n "$_v" ] || _v=$(command -v vendor 2>/dev/null) || _v=
if [ -z "$_v" ]; then
  echo "ok vendored ($_n copies match their recorded hash; agent-tools not" \
    "installed, so the comparison with the canonical was skipped)"
  exit 0
fi
_out=$("$_v" check -C "$_root" 2>&1) || {
  printf 'FAIL vendored: vendor check failed:\n%s\n' "$_out"; exit 1; }
case $_out in
  *'[SKIP]'*)
    echo "ok vendored ($_n copies match their recorded hash; vendor lacked" \
      "a canonical for some, so their comparison was skipped)" ;;
  *) echo "ok vendored ($_n copies match their recorded hash and the" \
       "agent-tools canonical)" ;;
esac
