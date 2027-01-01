#!/bin/sh
# test/session-defaults.t - /etc/xdg/vigilance/hooks, read AS the user layer.
#
# Session defaults reach every user's session with no wiring of its own, so
# they must keep the USER layer's place in the order (a locker is not a
# peripheral), never run twice under one name, never reach a system user
# (the greeter), and never be read at all when another uid could write them.
set -eu
. "$(dirname "$0")/harness_lib"
. "$(dirname "$0")/scenario_lib"
scenario_init session-defaults
# A NON-SYSTEM user is the subject: root (the VM's tests) is a system user, so
# the layer is off there by design, and case 4 proves that rule here.
require unprivileged
# A SAFE tree is the subject, and the jail's umask (002) makes every directory
# group-writable, which vigilant rightly refuses (case 5).
umask 022

SD=$VIGILANCE_SESSION_HOOKS
shook() {   # <edge> <name> [rc]: a recorder in the SESSION DEFAULTS
  _hd=$SD/$1.d
  mkdir -p "$_hd"
  cat > "$_hd/$2" <<EOF
#!/bin/sh
printf '%s %s %s\n' "\$VIGILANCE_EDGE" "\$VIGILANCE_FROM" "S:$2" >> "$RECORD"
exit ${3:-0}
EOF
  chmod 755 "$_hd/$2"
}
_rep() { "$VIGILANT" report 2>/dev/null | sed "s|$T|<T>|g" || true; }
_sec() {   # the session-defaults section of report
  _rep | awk '/^-- session defaults --/ { on = 1; next } /^-- / { on = 0 }
    on'
}

# --- 1. ORDER: the defaults are the USER layer, merged by number ----------
# A default 10 runs before a user 20, and both before machine scope on the
# way down; the way up unwinds the merged layer after machine scope.
shook lock 10-sd; hook lock 20-u; mhook lock 10-m
shook unlock 10-sd; hook unlock 20-u; mhook unlock 10-m
go lock
expect_rc 0
expect_record "lock open S:10-sd
lock open 20-u
lock open M:10-m"
: > "$RECORD"
go open
expect_record "unlock lock M:10-m
unlock lock 20-u
unlock lock S:10-sd"
"$VIGILANT" hooks lock 2>/dev/null | grep -q '10-sd \[session\]' \
  || fail "hooks did not label the default as [session]"
"$VIGILANT" status 2>/dev/null | grep -q '(session defaults, user layer)' \
  || fail "status did not name the session defaults root"

# --- 2. SHADOW: one name never runs twice ---------------------------------
: > "$RECORD"
hook lock 10-sd
go lock
expect_record "lock open 10-sd
lock open 20-u
lock open M:10-m"
_sec | grep -q 'OVERRIDE: <T>/hooks/lock.d/10-sd runs INSTEAD' \
  || fail "a differing user copy was not named OVERRIDE:
$(_sec)"
go open

# REDUNDANT: the same code again, which goes stale when the default moves.
cp "$SD/lock.d/10-sd" "$VIGILANCE_HOOK_ROOT/lock.d/10-sd"
_sec | grep -q '\[WARN\] REDUNDANT: <T>/hooks/lock.d/10-sd' \
  || fail "an identical user copy was not a REDUNDANT warning:
$(_sec)"

# --- 3. MASK: a link to /dev/null switches the default off, and says so ---
rm -f "$VIGILANCE_HOOK_ROOT/lock.d/10-sd"
ln -s /dev/null "$VIGILANCE_HOOK_ROOT/lock.d/10-sd"
: > "$RECORD"
go lock
expect_record "lock open 20-u
lock open M:10-m"
_sec | grep -q 'MASK: lock.d/10-sd is switched off' \
  || fail "a mask was not named MASK:
$(_sec)"
if "$VIGILANT" hooks lock 2>/dev/null | grep -q 'BLOCKED'; then
  fail "a mask was listed as a BLOCKED hook: it is meant"
fi
go open
rm -f "$VIGILANCE_HOOK_ROOT/lock.d/10-sd"

# --- 4. A SYSTEM USER never reads them (the greeter's rule) ---------------
printf 'SYS_UID_MAX 4000000000\n' > "$T/sys.defs"
: > "$RECORD"
VIGILANCE_LOGIN_DEFS=$T/sys.defs "$VIGILANT" go lock 2>/dev/null || true
expect_record "lock open 20-u
lock open M:10-m"
VIGILANCE_LOGIN_DEFS=$T/sys.defs "$VIGILANT" status 2>/dev/null \
  | grep -q 'session defaults not read: uid [0-9]* is a system user' \
  || fail "status did not say a system user skips the session defaults"
go open

# --- 5. UNSAFE: owned by another uid, or group-writable, is refused whole --
: > "$RECORD"
VIGILANCE_SESSION_HOOKS_UID=4000000001 "$VIGILANT" go lock 2>/dev/null \
  || true
expect_record "lock open 20-u
lock open M:10-m"
VIGILANCE_SESSION_HOOKS_UID=4000000001 "$VIGILANT" report 2>/dev/null \
  | grep -q '\[FAIL\] session defaults NOT read: .* is UNSAFE' \
  || fail "report did not FAIL a session root owned by another uid"
go open
chmod g+w "$SD/lock.d/10-sd"
: > "$RECORD"
go lock
expect_record "lock open 20-u
lock open M:10-m"
: > "$T/alerts"
mkdir -p "$VIGILANCE_HOOK_ROOT/alert.d"
printf '#!/bin/sh\necho "$VIGILANCE_ALERT_KIND" >> "%s"\n' "$T/alerts" \
  > "$VIGILANCE_HOOK_ROOT/alert.d/10-sink"
chmod +x "$VIGILANCE_HOOK_ROOT/alert.d/10-sink"
"$VIGILANT" enforce >/dev/null 2>&1 || true
grep -qx session-defaults-unsafe "$T/alerts" \
  || fail "enforce raised no session-defaults-unsafe alert: $(cat "$T/alerts")"
chmod g-w "$SD/lock.d/10-sd"
rm -f "$VIGILANCE_HOOK_ROOT/alert.d/10-sink"
go open

# --- 6. TWO PROVIDERS on one lock edge fail report ------------------------
mkdir -p "$T/a/providers" "$T/b/providers"
printf '#!/bin/sh\nexit 0\n' > "$T/a/providers/p"
cp "$T/a/providers/p" "$T/b/providers/p"
chmod 755 "$T/a/providers/p" "$T/b/providers/p"
ln -s "$T/a/providers/p" "$SD/lock.d/10-locker"
ln -s "$T/b/providers/p" "$VIGILANCE_HOOK_ROOT/lock.d/15-mine"
_sec | grep -q '\[FAIL\] 2 lock providers wired on lock.d' \
  || fail "two lock providers were not a FAIL:
$(_sec)"
rm -f "$VIGILANCE_HOOK_ROOT/lock.d/15-mine"
if _sec | grep -q 'lock providers'; then
  fail "one provider was reported as several: $(_sec)"
fi

# --- 7. ONE PATH: another XDG_CONFIG_DIRS entry is named, not read --------
mkdir -p "$T/desk/vigilance/hooks/lock.d"
XDG_CONFIG_DIRS=$T/desk:/etc/xdg "$VIGILANT" report 2>/dev/null \
  | grep -q "\[WARN\] $T/desk/vigilance/hooks is NOT read" \
  || fail "an XDG_CONFIG_DIRS hooks dir was not named as unread"

pass "order, shadow (override, redundant), mask, system user, unsafe,"\
" two providers, one path"
