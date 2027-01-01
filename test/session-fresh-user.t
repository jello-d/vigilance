#!/bin/sh
# test/session-fresh-user.t - a user nobody configured gets the whole guard.
#
# The session-scope promise (docs/session-scope.md): packages placed once,
# globally, by root, and EVERY desktop session of every user gets the logind
# listener, the idle timer and the session-default hooks, with no file in
# that user's home. Before it, a second human account got nothing: both
# pieces were started from one user's own compositor config.
#
# WHAT IS FAITHFUL HERE, AND WHAT IS NOT:
#
#   faithful   an account created here with an empty home, a REAL logind
#              Class=user wayland session opened through PAM (pam_systemd,
#              as greetd does), a real wayfire, the units rendered from the
#              package and `systemctl --global enable`d, a session launch
#              that starts graphical-session.target the way tackup's does
#              (import the environment, start a target that binds it), the
#              lock provider wired ONLY as a session default, and a real
#              suspend through logind
#   NOT        greetd itself. It serves one session on VT1 and the guest's
#              other scenarios stand on vig's, so this session is opened by
#              `systemd-run -p PAMName=login` on tty2. The greetd session
#              command is tackup's half of the contract, not vigilance's.
#
# AND ITS MIRROR: an enclave-shaped account (severance: a user manager, a
# graphical-session.target and a desktop name, but NO logind session of its
# own) of a NON-system uid, which ConditionUser=!@system does not exclude.
# It must get no idle timer and no listener: session-gate and the
# listener's own check are what keep it out.
set -eu
. "$(dirname "$0")/harness_lib"
. "$(dirname "$0")/session_lib"
session_init session-fresh-user
require wayfire suspend
# The session-defaults tree must be safe or vigilant refuses it whole.
umask 022

FRESH=vigfresh
ENCL=vigencl
UNITS=/etc/systemd/user
SD=/etc/xdg/vigilance/hooks
SHR=/usr/local/share/vigtest-fresh
WRAP=/usr/local/libexec/vigtest-fresh-session
SYS=/opt/vigilance
_made=
_saved=
_session_unit=vigtest-fresh-login

_as() {   # <user> <cmd>...: as that account, with its manager's bus
  _au=$(id -u "$1"); _an=$1; shift
  sudo -u "$_an" -H env "XDG_RUNTIME_DIR=/run/user/$_au" \
    "HOME=$(getent passwd "$_an" | cut -d: -f6)" \
    "DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/$_au/bus" "$@"
}

_cleanup() {
  systemctl stop "$_session_unit.service" >/dev/null 2>&1 || true
  for _u in "$FRESH" "$ENCL"; do
    if id -u "$_u" >/dev/null 2>&1; then
      loginctl disable-linger "$_u" >/dev/null 2>&1 || true
      loginctl terminate-user "$_u" >/dev/null 2>&1 || true
    fi
  done
  sleep 1
  for _u in "$FRESH" "$ENCL"; do
    if id -u "$_u" >/dev/null 2>&1; then
      userdel -r "$_u" >/dev/null 2>&1 || true
    fi
  done
  systemctl --global disable vigilance-logind.service \
    vigilance-idle.service >/dev/null 2>&1 || true
  # EVERY FILE THIS TEST PLACED, removed; what was there before, put back.
  # The integrator's own wiring may live in the same directories.
  for _p in $_made; do rm -f "$_p" 2>/dev/null || true; done
  for _p in $_saved; do
    mv -f "$T/saved$_p" "$_p" 2>/dev/null || true
  done
  for _d in "$SD/lock.d" "$SD" /etc/xdg/vigilance "$SHR"; do
    rmdir "$_d" 2>/dev/null || true
  done
  session_done
}
scratch_on_exit '_cleanup'

_place() {   # <dst>: remember it, saving whatever it replaces
  if [ -e "$1" ] || [ -L "$1" ]; then
    mkdir -p "$T/saved$(dirname "$1")"
    mv -f "$1" "$T/saved$1"
    _saved="$_saved $1"
  fi
  _made="$_made $1"
}

# --- the package, as an integrator places it --------------------------------
[ -x "$SYS/bin/vigilant" ] || fail "no shared vigilant at $SYS/bin"
[ -x "$SYS/bin/swayidle-mgr" ] || fail "no shared swayidle-mgr at $SYS/bin:
the copy install did not place it, so the global idle unit cannot start"
_caps=$("$SYS/bin/vigilant" capabilities) \
  || fail "the installed vigilant has no capabilities verb"
for _c in 'session-hooks 1' 'idle-unit 1'; do
  printf '%s\n' "$_caps" | grep -qx "$_c" \
    || fail "the installed vigilant does not advertise '$_c'"
done
mkdir -p "$UNITS"
for _u in vigilance-logind.service vigilance-idle.service; do
  _place "$UNITS/$_u"
  sed -e "s|@PLUGINS@|$SYS/libexec|g" -e "s|@VIGILANT@|$SYS/bin/vigilant|g" \
    "$HERE/systemd/$_u" > "$UNITS/$_u"
done
# What tackup's session start does: a target that BINDS the session one.
_place "$UNITS/vigtest-session.target"
printf '%s\n' '[Unit]' 'Description=vigtest: a desktop session is up' \
  'BindsTo=graphical-session.target' 'Wants=graphical-session-pre.target' \
  'After=graphical-session-pre.target' > "$UNITS/vigtest-session.target"
systemctl --global enable vigilance-logind.service vigilance-idle.service \
  >/dev/null 2>&1 || fail "systemctl --global enable refused the units"

# The lock provider, wired ONLY as a session default (root-owned, 0755).
mkdir -p "$SD/lock.d"
chmod 755 /etc/xdg/vigilance "$SD" "$SD/lock.d"
_place "$SD/lock.d/10-swaylock"
ln -s "$SYS/libexec/providers/systemd-locker" "$SD/lock.d/10-swaylock"

# The session launch: wayfire, then the environment, then the target.
mkdir -p "$SHR" "$(dirname "$WRAP")"
_place "$SHR/wayfire.ini"
printf '[core]\nplugins = session-lock\n' > "$SHR/wayfire.ini"
_place "$WRAP"
cat > "$WRAP" <<EOF
#!/bin/sh
export WLR_BACKENDS=headless WLR_RENDERER=pixman WLR_LIBINPUT_NO_DEVICES=1
export XDG_SESSION_TYPE=wayland XDG_CURRENT_DESKTOP=Wayfire
wayfire -c $SHR/wayfire.ini > "\$XDG_RUNTIME_DIR/wayfire.log" 2>&1 &
_wf=\$!
_n=0
while [ "\$_n" -lt 40 ]; do
  _s=\$(ls "\$XDG_RUNTIME_DIR"/wayland-* 2>/dev/null | grep -v '\\.lock\$' \\
    | head -1)
  if [ -n "\$_s" ]; then break; fi
  sleep 0.5; _n=\$((_n + 1))
done
export WAYLAND_DISPLAY=\$(basename "\$_s")
systemctl --user import-environment WAYLAND_DISPLAY XDG_CURRENT_DESKTOP \\
  XDG_SESSION_TYPE
systemctl --user start vigtest-session.target
wait "\$_wf"
systemctl --user stop vigtest-session.target
EOF
chmod 755 "$WRAP"
systemctl daemon-reload >/dev/null 2>&1 || true

# --- a fresh account, and a real graphical session for it -------------------
useradd -m -s /bin/sh "$FRESH" || fail "could not create $FRESH"
_fu=$(id -u "$FRESH")
_fh=$(getent passwd "$FRESH" | cut -d: -f6)
[ ! -e "$_fh/.config" ] || fail "fixture: $FRESH's home is not empty"
systemd-run --unit="$_session_unit" -p PAMName=login -p User="$FRESH" \
  -p TTYPath=/dev/tty2 -p StandardInput=null \
  -E XDG_SEAT=seat0 -E XDG_VTNR=2 -E XDG_SESSION_TYPE=wayland \
  -E XDG_SESSION_CLASS=user -E XDG_SESSION_DESKTOP=wayfire \
  "$WRAP" >/dev/null 2>&1 || fail "systemd-run could not open the session"

_fsess() {   # the fresh account's Class=user session id, or empty
  for _s in $(loginctl list-sessions --no-legend | awk '{print $1}'); do
    if [ "$(loginctl show-session "$_s" -p Name --value 2>/dev/null)" = \
         "$FRESH" ] && [ "$(loginctl show-session "$_s" -p Class --value \
         2>/dev/null)" = user ]; then
      printf '%s' "$_s"; return 0
    fi
  done
}
_i=0
while [ "$_i" -lt 60 ] && [ -z "$(_fsess)" ]; do sleep 0.5; _i=$((_i + 1))
done
_sid=$(_fsess)
[ -n "$_sid" ] || fail "no Class=user session for $FRESH:
$(loginctl list-sessions --no-legend 2>&1)
$(journalctl -u "$_session_unit" --no-pager -n 15 2>&1)"
_ty=$(loginctl show-session "$_sid" -p Type --value)
[ "$_ty" = wayland ] || fail "$FRESH's session is type=$_ty, not wayland, so
session-gate would rightly skip it and this measures nothing"

_active() {   # <user> <unit>
  [ "$(_as "$1" systemctl --user is-active "$2" 2>/dev/null)" = active ]
}
_i=0
while [ "$_i" -lt 60 ]; do
  if _active "$FRESH" vigilance-idle.service \
     && _active "$FRESH" vigilance-logind.service; then break; fi
  sleep 0.5; _i=$((_i + 1))
done
_state() {   # <user>: what the two units did, for a failure
  for _u in vigilance-logind.service vigilance-idle.service; do
    _as "$1" systemctl --user status "$_u" --no-pager 2>&1 | head -8
  done
  _as "$1" systemctl --user is-active graphical-session.target 2>&1
}
_active "$FRESH" graphical-session.target || fail "the session launch did not
start graphical-session.target for $FRESH: $(_state "$FRESH")"
_active "$FRESH" vigilance-logind.service || fail "no listener for a fresh
user: $(_state "$FRESH")"
_active "$FRESH" vigilance-idle.service || fail "no idle timer for a fresh
user: $(_state "$FRESH")"
pgrep -u "$_fu" -x swayidle >/dev/null 2>&1 || fail "the idle unit is active
for $FRESH but no swayidle runs as that uid"
_ex=$(_as "$FRESH" systemctl --user show vigilance-idle.service \
  -p ExecMainPID --value)
_arg=$(tr '\0' ' ' 2>/dev/null < "/proc/$_ex/cmdline" || true)
case $_arg in *swayidle*) ;; *)
  fail "the idle unit's main process is not swayidle: $_arg" ;; esac

# Its guard, asked of the real logind.
_guarded() {
  systemd-inhibit --list --no-pager --no-legend 2>/dev/null \
    | awk -v u="$_fu" '$1 == "vigilance" && $2 == u && / delay$/ \
      && / sleep / { f = 1 } END { exit !f }'
}
_i=0
while [ "$_i" -lt 40 ] && ! _guarded; do sleep 0.25; _i=$((_i + 1)); done
_guarded || fail "the listener holds no sleep delay inhibitor for $FRESH:
$(systemd-inhibit --list --no-pager 2>&1 | head -12)"

# The session default is its lock wiring, with nothing of its own.
_as "$FRESH" "$SYS/bin/vigilant" hooks lock 2>/dev/null \
  | grep -q '10-swaylock \[session\]' || fail "$FRESH does not see the
session-default lock provider: $(_as "$FRESH" "$SYS/bin/vigilant" hooks lock \
  2>&1)"
[ ! -e "$_fh/.config/vigilance/hooks" ] || fail "fixture: $FRESH has a user
hook tree, so the session defaults are not what is being tested"

# --- a real suspend locks the fresh user's session first --------------------
_as "$FRESH" "$SYS/bin/vigilant" force open >/dev/null 2>&1 || true
_vl=$_fh/.local/state/vigilance.log
_p0=$(wc -l 2>/dev/null < "$_vl" || echo 0)
logind_suspend 8
[ "$SUSPEND_RC" = 0 ] || fail "the suspend cycle failed:
$(logind_suspend_evidence)"
_new=$(tail -n +$((_p0 + 1)) "$_vl" 2>/dev/null || true)
printf '%s\n' "$_new" | grep -q 'cross lock: open -> lock src=suspend' \
  || fail "a real suspend did not lock the fresh user's session first:
$_new
$(logind_suspend_evidence)"
_i=0
while [ "$_i" -lt 20 ] && ! pgrep -u "$_fu" -x swaylock >/dev/null 2>&1; do
  sleep 0.25; _i=$((_i + 1))
done
pgrep -u "$_fu" -x swaylock >/dev/null 2>&1 || fail "the fresh user's session
crossed lock, but no swaylock runs as $FRESH: the session-default provider
did not bring it up. $_new"
_i=0
while [ "$_i" -lt 40 ] && ! _guarded; do sleep 0.25; _i=$((_i + 1)); done
_guarded || fail "after resume the listener did not re-take its inhibitor"
pkill -USR1 -u "$_fu" -x swaylock 2>/dev/null || true

# --- the mirror: an enclave-shaped account gets none of it -----------------
# A lingering manager (Class=manager, no session of its own), a desktop
# name and a display in its environment, graphical-session.target started:
# everything desktop-gate and ConditionUser look at, and no session.
useradd -m -s /bin/sh "$ENCL" || fail "could not create $ENCL"
_eu=$(id -u "$ENCL")
loginctl enable-linger "$ENCL" >/dev/null 2>&1 || fail "no linger for $ENCL"
_i=0
while [ "$_i" -lt 40 ] && [ ! -S "/run/user/$_eu/bus" ]; do
  sleep 0.25; _i=$((_i + 1))
done
[ -S "/run/user/$_eu/bus" ] || fail "no user manager came up for $ENCL"
_wd=$(_as "$FRESH" systemctl --user show-environment 2>/dev/null \
  | sed -n 's/^WAYLAND_DISPLAY=//p')
_as "$ENCL" systemctl --user set-environment XDG_CURRENT_DESKTOP=Wayfire \
  "WAYLAND_DISPLAY=${_wd:-wayland-1}" >/dev/null 2>&1 || true
_as "$ENCL" systemctl --user start vigtest-session.target >/dev/null 2>&1 \
  || true
sleep 6
_active "$ENCL" graphical-session.target || fail "fixture: $ENCL's
graphical-session.target is not up, so the gates were never asked"
if _active "$ENCL" vigilance-idle.service; then
  fail "an enclave-shaped account (no session of its own) got an idle timer:
$(_state "$ENCL")"
fi
if _active "$ENCL" vigilance-logind.service; then
  fail "an enclave-shaped account got a listener: $(_state "$ENCL")"
fi
if pgrep -u "$_eu" -x swayidle >/dev/null 2>&1; then
  fail "a swayidle runs as the enclave-shaped $ENCL"
fi
# A SKIP, not a failure loop: the gate's "none" must not be restarted.
_nr=$(_as "$ENCL" systemctl --user show vigilance-idle.service \
  -p NRestarts --value 2>/dev/null || echo '?')
_res=$(_as "$ENCL" systemctl --user show vigilance-idle.service \
  -p Result --value 2>/dev/null || echo '?')
[ "$_nr" = 0 ] || fail "the idle unit restarted $_nr time(s) in $ENCL after
its gate said no; a skip must not loop: $(_state "$ENCL")"
case $_res in
  exec-condition|success) ;;
  *) fail "the idle unit's result in $ENCL is '$_res', not a skip:
$(_state "$ENCL")" ;;
esac

pass "fresh user: listener, idle, session-default lock, suspend locked;"\
" enclave-shaped: none (idle result $_res)"
