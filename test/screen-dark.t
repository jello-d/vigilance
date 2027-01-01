#!/bin/sh
# test/screen-dark.t - the one check that asks the RUNG'S question.
#
# WHY IT EXISTS. Every other verifier asks about its own mechanism, and each was
# individually correct while a lit screen survived four separate green verdicts:
#
#   a D6 code the panel does not implement      ddc-monitor was satisfied
#   a monitor that vanished from its own map    not in the map to be checked
#   a user session with no darkening mechanism  every hook declined
#   a greeter with none either                  every hook declined
#
# The failure lived in the gap BETWEEN per-device checks, which is exactly where
# a per-device check cannot look. This one is mechanism-blind on purpose: it
# measures what the display emits and compares it to what the rung claims, so it
# holds when a mechanism is broken, when one was never wired, and when the hook
# that owned it declined.
#
# DEFENSE IN DEPTH, not a replacement: the per-device verifiers say WHICH
# mechanism failed, which is what you need to fix it. This says THAT the machine
# is lying, which is what you need to know at all.
set -eu
. "$(dirname "$0")/harness_lib"
harness_init screen-dark

HOOK=$HERE/libexec/hooks/screen-dark
mkdir -p "$T/bin"

# THE BACKLIGHT ROOT IS PINNED AND EMPTY BY DEFAULT. Every case here is about
# a box with no backlight; left unpinned they would read the HOST's, and on a
# laptop at full brightness that happens to give the same answers: a verdict
# about the substrate rather than the code.
mkdir -p "$T/nobacklight"
# AND SO IS THE DRM ROOT, for the same reason: since a dark backlight excuses
# only its own panel, the hook now reads the connectors to find the OTHER
# outputs, and an unpinned case would judge the host's monitors.
mkdir -p "$T/nodrm"
# PEAK is set by the later cases only, so every case above them keeps supplying
# a mean alone and keeps asserting exactly what it used to.
_run() {   # <edge> <luma|-> [kind]   (PEAK= in the environment is optional)
  _r=0
  : > "$T/last"
  if [ "$2" = - ]; then
    VIGILANCE_EDGE="$1" VIGILANCE_KIND="${3:-verify}" \
      VIGILANCE_SYS_BACKLIGHT="${BL_ROOT:-$T/nobacklight}" \
      VIGILANCE_SYS_DRM="${DRM_ROOT:-$T/nodrm}" \
      VIGILANCE_STATE_DIR="${STATE_DIR:-}" \
      VIGILANCE_SCREEN_PEAK="${PEAK:-}" \
      sh "$HOOK" "$1" 2>>"$T/last" || _r=$?
  else
    VIGILANCE_EDGE="$1" VIGILANCE_KIND="${3:-verify}" \
      VIGILANCE_SYS_BACKLIGHT="${BL_ROOT:-$T/nobacklight}" \
      VIGILANCE_SYS_DRM="${DRM_ROOT:-$T/nodrm}" \
      VIGILANCE_STATE_DIR="${STATE_DIR:-}" \
      VIGILANCE_SCREEN_LUMA="$2" VIGILANCE_SCREEN_PEAK="${PEAK:-}" \
      sh "$HOOK" "$1" 2>>"$T/last" || _r=$?
  fi
  cat "$T/last" >> "$T/stderr"
  printf '%s' "$_r"
}
_said() { cat "$T/last" 2>/dev/null; }

# --- 1. THE FOUR MISSES, all caught by one mechanism-blind check ------------
# Each of these was a real green verdict with a lit screen behind it. The
# luminance is the one measured on the live desktop.
[ "$(_run sleep 0.2546)" = 1 ] || fail "a screen emitting 0.2546 at the SLEEP
rung was accepted. That is the exact state that survived four green verdicts:
unimplemented D6, a vanished monitor, and two sessions with no darkening
mechanism at all, because every per-device check was satisfied on its own
terms while nobody asked what the rung actually claims"

# ...and it is the same answer however the machine got there. The point of a
# mechanism-blind check is that it does not need to know.
for _e in sleep suspend resume; do
  [ "$(_run "$_e" 0.44)" = 1 ] || fail "a lit screen at the dark rung '$_e' was
accepted; the check must hold on every rung that claims darkness"
done

# --- 2. a genuinely dark screen passes -------------------------------------
[ "$(_run sleep 0)" = 0 ] || fail "a black screen was reported as drift"
[ "$(_run sleep 0.0009)" = 0 ] || fail "a near-black screen was reported as
drift; a threshold that fails on sub-thousandth luminance would cry wolf on a
panel that is off"

# --- 3. a LIT rung is deliberately NOT asserted ----------------------------
# A black wallpaper, a dark theme, a mostly-black terminal: none is drift.
# Asserting the lit direction would make this the crying-wolf check that gets
# switched off, and then the dark direction goes with it.
[ "$(_run lock 0)" = 0 ] || fail "a black screen at a LIT rung was called drift.
A dark wallpaper is not a fault, and a check that fires on one is a check that
gets disabled, taking the direction that matters with it"
[ "$(_run unlock 0)" = 0 ] || fail "same, on unlock"

# AND THE ORDINARY CASE: a normally-lit screen at a lit rung. Testing only the
# black-at-lit case above missed this entirely: removing the lit guard still
# passed, because a black screen reads as dark whichever rung you ask about.
# This is the one that bites: every waking moment is a lit screen at a lit rung,
# so a hook that judged that direction would fire constantly.
[ "$(_run lock 0.2546)" = 0 ] || fail "a NORMALLY LIT screen at a lit rung was
reported as drift. That is every waking moment of the machine, so this check
would fire constantly and be switched off within a day, taking the dark
direction, the one that matters, with it"
[ "$(_run open 0.44)" = 0 ] || fail "same at the open rung"

# --- 4. NOTHING TO MEASURE is n/a, not a pass and not drift ----------------
# A greeter reached over ssh, a tty, a headless box: there is no compositor to
# grab from. Claiming either verdict would be inventing one.
printf '#!/bin/sh\nexit 1\n' > "$T/bin/grim"
chmod +x "$T/bin/grim"
_orig_path=$PATH
PATH="$T/bin:$PATH"; export PATH
[ "$(_run sleep -)" = 78 ] || fail "with no capturable display the hook did not
decline with 78. 0 would launder 'I could not look' into 'the screen is dark',
which is the conflation that produced every failure this hook exists to catch"
PATH=$_orig_path; export PATH

# --- 5. it ACTUATES NOTHING ------------------------------------------------
# Refusing to pick a mechanism is the whole design: an act tier here would have
# to choose DDC or DPMS or a backlight, and choosing is what the per-device
# hooks are for.
[ "$(_run sleep 0.2546 act)" = 0 ] || fail "the act tier did something. This
hook must not actuate: deciding HOW to darken is exactly what it refuses to
know, which is what lets it judge every mechanism impartially"

# --- A BACKLIGHT AT 0 IS DARK, WHATEVER THE FRAMEBUFFER SAYS ---------------
# THE FLAW THIS FILE MISSED, found on a live box. `grim` copies the
# COMPOSITOR'S framebuffer; the backlight is a panel property outside the
# compositor entirely, so a capture reads the same whether the panel is
# blazing or completely off. This hook claimed to measure "what the display
# emits" and never could.
#
# It looked correct only because lock-blank was painting the surface black on
# that box. Gating lock-blank to the hardware that needs it removed the mask,
# and this began reporting "still emitting, mean luminance 0.277" once a
# minute at a rung where display-watch recorded bl=0: a panel that was
# genuinely, physically dark.
#
# Every case above passes with the bug present, because none of them models a
# backlight at all. That is why it shipped.
mkdir -p "$T/haslight/intel_backlight"
printf '400\n' > "$T/haslight/intel_backlight/max_brightness"
printf '0\n'   > "$T/haslight/intel_backlight/brightness"
printf '0\n' > "$T/haslight/intel_backlight/actual_brightness"
BL_ROOT=$T/haslight
[ "$(_run sleep 0.276981)" = 0 ] || fail "a panel held dark by its backlight
was reported as still emitting. That is the live manifold state exactly: bl=0
at the sleep rung, framebuffer still showing the lock surface. The capture
cannot see a backlight, so judging emission by the capture alone is a claim
this hook was never able to make"

# ...and the threshold matches hook_lib's, so the two tiers cannot disagree
# about what "dark" means on a device that floors above zero.
printf '40\n' > "$T/haslight/intel_backlight/brightness"     # exactly max/10
printf '40\n' > "$T/haslight/intel_backlight/actual_brightness"
[ "$(_run sleep 0.276981)" = 0 ] || fail "a backlight at max/10 was called lit;
hook_lib treats that as dark, and two tiers disagreeing about the word is how a
box reports drift and a fix that cannot clear it"

# --- BUT A LIT BACKLIGHT STILL JUDGES THE FRAMEBUFFER -----------------------
# Without this, "always pass when a backlight exists" would satisfy the case
# above while switching the hook off entirely on every laptop in the fleet.
printf '400\n' > "$T/haslight/intel_backlight/brightness"
printf '400\n' > "$T/haslight/intel_backlight/actual_brightness"
[ "$(_run sleep 0.276981)" = 1 ] || fail "with the backlight at FULL and a lit
framebuffer, the screen is emitting and the rung claims dark. Passing that
would disable this check on every box that has a backlight"

# --- THE REQUESTED VALUE IS NOT THE REPORTED ONE ---------------------------
# This hook read `brightness` until 2026-10-05, which is what was ASKED FOR.
# `actual_brightness` is what the hardware reports, and the kernel exposes both
# precisely because they can differ: a write can be clamped, ignored, or
# overridden by firmware or another driver.
#
# SO A VERIFIER ON THE REQUESTED VALUE SAYS "we asked for 0" AND NOT "it IS 0",
# which is this package's signature false green arriving in the one tier whose
# whole job is to catch it. The runner already read actual_brightness in both
# coherence and the hardware section, so the two tiers could disagree about
# whether this very panel is dark, while the comment further up carefully
# guards the THRESHOLD against exactly that kind of drift.
#
# A/B'd AGAINST THE OLD HOOK, with the real tree layout reproduced so its
# self-location worked: on this fixture the old one returned 0 and the new one
# returns 1. Latent rather than live, because the two agree 80/80 on manifold.
printf '0\n'   > "$T/haslight/intel_backlight/brightness"
printf '300\n' > "$T/haslight/intel_backlight/actual_brightness"
[ "$(_run sleep 0.276981)" = 1 ] || fail "the backlight was asked for 0 while
the PANEL REPORTS 300 of 400, and this hook called the screen dark. It read the
requested value, so it certified an intention rather than a state: the display
is emitting, the rung claims dark, and the tier that exists to notice that said
nothing"

# AND A DEVICE WITHOUT actual_brightness FALLS BACK, NAMING THAT IT DID -------
# The attribute is standard in the sysfs backlight ABI and present on every
# device in this fleet, but a driver that omits it must not make this branch
# vanish. It drops to the requested value and SAYS so, because a silent
# fallback is how the original choice went unexamined.
mkdir -p "$T/nofield/acme_bl"
printf '400\n' > "$T/nofield/acme_bl/max_brightness"
printf '0\n'   > "$T/nofield/acme_bl/brightness"
BL_ROOT=$T/nofield
[ "$(_run sleep 0.276981)" = 0 ] || fail "a device with no actual_brightness
made the backlight branch vanish. The fallback exists so a driver that omits
the attribute still gets a verdict"
grep -q 'REQUESTED value' "$T/last" \
  || fail "with no actual_brightness the hook fell back to the requested value
and did not SAY so. The claim then rests on weaker evidence than usual and
nothing tells the reader:
$(cat "$T/last")"
BL_ROOT=

# --- A BACKLIGHT SPEAKS FOR ITS OWN PANEL, NOT FOR THE MACHINE -------------
# Measured on dragonfly at the sleep rung: eDP-1 at backlight 0 while two
# docked monitors on DP-7 and DP-9 kept scanning out the lock wallpaper, and
# `verify sleep` said ok because this hook passed the moment it saw a dark
# backlight. The backlight now excuses only the connector its `device` link
# names, and every other active output is still judged.
_conn() {   # <root> <name> <status> <enabled> <dpms>
  mkdir -p "$1/$2"
  printf '%s\n' "$3" > "$1/$2/status"
  printf '%s\n' "$4" > "$1/$2/enabled"
  printf '%s\n' "$5" > "$1/$2/dpms"
}
_dock() {   # fresh dragonfly-shaped tree: backlit eDP-1 plus two externals
  rm -rf "$T/dock"
  mkdir -p "$T/dock/bl/intel_backlight"
  printf '496\n' > "$T/dock/bl/intel_backlight/max_brightness"
  printf '0\n'   > "$T/dock/bl/intel_backlight/actual_brightness"
  _conn "$T/dock/drm" card0-eDP-1 connected enabled On
  _conn "$T/dock/drm" card0-DP-7 connected enabled On
  _conn "$T/dock/drm" card0-DP-9 connected enabled On
  _conn "$T/dock/drm" card0-DP-1 disconnected disabled Off
  ln -s "$T/dock/drm/card0-eDP-1" "$T/dock/bl/intel_backlight/device"
  BL_ROOT=$T/dock/bl
  DRM_ROOT=$T/dock/drm
}

_dock
[ "$(_run sleep 0.5)" = 1 ] || fail "with the laptop's backlight at 0 and two
external outputs still ON and showing a picture, the hook called the screen
dark. That is dragonfly exactly: two lit monitors certified by a backlight
that speaks for neither of them"
grep -q 'DP-7' "$T/last" && grep -q 'DP-9' "$T/last" || fail "the lit external
outputs were not NAMED, so the reader cannot tell which screen to go and look
at:
$(_said)"
grep -q 'eDP-1' "$T/last" && fail "the backlit panel itself was reported as
lit. Its backlight is at 0, which settles it whatever the framebuffer says:
$(_said)"

# The same externals, genuinely black: no false alarm.
_dock
[ "$(_run sleep 0)" = 0 ] || fail "two external outputs capturing black, beside
a dark backlit panel, were reported as lit:
$(_said)"

# An external DRM reports as powered OFF is dark by power: no capture needed,
# and a lit capture of it (a framebuffer that is still drawn) is not drift.
_dock
_conn "$T/dock/drm" card0-DP-7 connected enabled Off
_conn "$T/dock/drm" card0-DP-9 connected enabled Off
[ "$(_run sleep 0.5)" = 0 ] || fail "both externals are DPMS Off per DRM, which
is a power state, and the hook still judged their framebuffer:
$(_said)"

# One off, one on: only the one still on is named.
_conn "$T/dock/drm" card0-DP-9 connected enabled On
[ "$(_run sleep 0.5)" = 1 ] || fail "DP-9 is still on and lit beside DP-7 off"
grep -q 'DP-9' "$T/last" || fail "the lit output was not named: $(_said)"
grep -q 'DP-7 (' "$T/last" && fail "DP-7 is DPMS Off and was still named as
lit: $(_said)"

# AN OUTPUT ddc-monitor HOLDS IN DDC STANDBY IS EXCUSED. The framebuffer
# cannot see standby, so without this a monitor doing exactly as told would be
# reported every minute. The record lives in ddc-monitor's own state dir, a
# sibling of this hook's.
_dock
mkdir -p "$T/dock/state/10-ddc-monitor" "$T/dock/state/01-screen-dark"
printf 'card0-DP-7\ncard0-DP-9\n' \
  > "$T/dock/state/10-ddc-monitor/.dark-outputs"
STATE_DIR=$T/dock/state/01-screen-dark
[ "$(_run sleep 0.5)" = 0 ] || fail "both externals are recorded by ddc-monitor
as held in a DDC power state, and the hook reported their framebuffer as lit.
Standby is invisible to a capture, so the record is the only witness:
$(_said)"
printf 'card0-DP-7\n' > "$T/dock/state/10-ddc-monitor/.dark-outputs"
[ "$(_run sleep 0.5)" = 1 ] || fail "only DP-7 is in DDC standby; DP-9 is lit
and must still be caught"
grep -q 'DP-7 (' "$T/last" && fail "DP-7 is in DDC standby and was named as
lit: $(_said)"
STATE_DIR=

# AN EXTERNAL NOTHING CAN CAPTURE ALONE is n/a, not a pass. A supplied grabber
# or `import` cannot be scoped to one output, so the honest answer is that it
# was not checked, never a whole-surface frame passed off as one output's.
_dock
VIGILANCE_SCREEN_GRAB="$T/bin/never-called"; export VIGILANCE_SCREEN_GRAB
[ "$(_run sleep -)" = 78 ] || fail "with no way to capture the externals
alone, the hook did not decline. A pass would certify two monitors nothing
looked at:
$(_said)"
grep -q 'NOT checked' "$T/last" || fail "the decline did not say what went
unchecked: $(_said)"
unset VIGILANCE_SCREEN_GRAB

# WHERE THE BACKLIGHT'S CONNECTOR IS UNKNOWN (no device link to a DRM
# connector), the internal connector types stand in for it, so the backlit
# panel is still not judged by its framebuffer.
_dock
rm "$T/dock/bl/intel_backlight/device"
_conn "$T/dock/drm" card0-DP-7 connected enabled Off
_conn "$T/dock/drm" card0-DP-9 connected enabled Off
[ "$(_run sleep 0.5)" = 0 ] || fail "with no device link the backlit eDP panel
was judged by its framebuffer, which a capture cannot use against a backlight:
$(_said)"
BL_ROOT=
DRM_ROOT=

# --- SCIENTIFIC NOTATION IS A NUMBER --------------------------------------
# THE BUG THAT FIRED 275 TIMES ON manifestor, on the box where the mechanism
# was working BEST. hook_luma_is_dark matched strings (`0|0.00*`), and
# ImageMagick emits an exponent for very small means, which is precisely the
# success case. A genuinely black lock surface measured 3.64999e-05, blacker
# than the other box ever gets, and was reported as still emitting.
#
# A check that fires hardest where the mechanism works is worse than no check:
# it teaches the reader that the tier is noise, on the one box whose OLED has
# no other way to go dark.
for _v in 3.64999e-05 3.44196e-05 1.0e-9 0E0; do
  [ "$(_run sleep "$_v")" = 0 ] || fail "a luminance of $_v (black to nine
decimal places) was reported as a lit screen. Comparing a number as a string
cannot read an exponent, and an exponent is what a working blank produces"
done

# ...and the threshold still bites on the other side of it.
[ "$(_run sleep 0.0100001)" = 1 ] || fail "a luminance just over the 0.01
threshold was accepted; the fix must not widen what counts as dark"
[ "$(_run sleep 1e3)" = 1 ] || fail "a LARGE value in exponent form was read as
dark. Parsing the exponent must not mean trusting the sign of it"

# A NON-NUMBER IS NOT DARK. awk turns garbage into 0 silently, and 0 is the one
# answer that switches this tier off rather than merely annoying it.
[ "$(_run sleep abc)" = 1 ] || fail "a non-numeric luminance was treated as
black. That is the reading that makes a broken measurement look like a working
blank, which is the failure mode this whole hook exists to catch"

# --- A MEAN CANNOT SEE A CURSOR, which is the wrong STATISTIC, not a bad cut --
# THE USER SAW IT ON THE GLASS FIRST. On manifestor a notification coming to the
# forefront brings the pointer up, and with the lock surface painted black that
# leaves a white cursor sitting on an OLED: the burn-in lock-blank exists to
# prevent, held perfectly still for as long as nobody touches the mouse.
#
# The mean is structurally unable to report it. Measured through the real
# pipeline on a 2880x1800 panel at the 5% capture scale, against a 0.01 cut:
#
#   shape                      lit px   mean        peak
#   48x48 solid white            2304   0.000450    1.00
#   a realistic arrow pointer     931   0.000184    0.62 to 0.77
#   a 24px arrow                  264   0.0000526   0.35
#   a thin I-beam, the sparsest    123   0.0000255   0.084
#   four dim scattered pixels        4   0.00000014  0.0004
#
# EVERY ONE OF THOSE MEANS IS DARK. A fully white cursor lifts the mean 22x less
# than the threshold, so the old check certified the exact state it existed to
# catch. These are the measured pairs, so the rows are the evidence rather than
# illustrations.
PEAK=1
[ "$(_run sleep 0.000450)" = 1 ] || fail "a 48x48 WHITE CURSOR
on a surface that averages black was accepted. The mean is 22x below the
threshold by construction, so the mean alone can never see it"
PEAK=0.765728
[ "$(_run sleep 0.000184)" = 1 ] || fail "a realistic arrow
pointer (peak 0.77) was accepted"
PEAK=0.35314
[ "$(_run sleep 0.0000526)" = 1 ] || fail "a 24px pointer (peak
0.35) was accepted; a smaller cursor must not fall through the cut"
PEAK=0.0843671
[ "$(_run sleep 0.0000255)" = 1 ] || fail "a thin I-BEAM (peak
0.084) was accepted. That is the sparsest realistic pointer shape and so the
tightest margin the 0.02 threshold has; losing it loses text cursors"

# ...AND THE NOISE FLOOR MUST NOT FIRE, which is the half that decides whether
# this check survives contact with a real box. A capture of a genuinely black
# surface still carries a few dim pixels, and the downscale averages them to
# 0.0004: 50x under the threshold. A check that fires on a working blank is the
# cry-wolf this suite bans, and it would take the cursor case down with it.
PEAK=0.000396735
[ "$(_run sleep 0.00000014)" = 0 ] || fail "four dim scattered
pixels (peak 0.0004, the measured noise floor of a real black capture) were
reported as a bright spot. This tier would then fire on every correct blank"
PEAK=0
[ "$(_run sleep 0)" = 0 ] || fail "a pure black surface
with no bright spot anywhere was rejected"

# A NON-NUMERIC PEAK IS NOT DARK EITHER, the same reason as the mean's: awk
# would turn it into 0 and 0 is the answer that silences the check.
PEAK=banana
[ "$(_run sleep 0)" = 1 ] || fail "a non-numeric PEAK was treated as
no bright spot. Garbage must never read as the reassuring answer"

# --- AN UNKNOWN PEAK IS A WEAKER PASS, AND HAS TO SAY SO -------------------
# The exit code is 0 either way, so without a word of explanation "the surface
# averages black" and "nothing is emitting anywhere" are indistinguishable: the
# conflation this change is about, surviving in the one place left for it.
PEAK= ; [ "$(_run sleep 0)" = 0 ] || fail "an answer carrying no peak was
treated as a failure. An older deployed hook and a mean-only fixture both look
like this, and neither is evidence that something is emitting"
case "$(_said)" in
  *'NOT checked'*)
    case "$(_said)" in
      *'not a power state'*) ;;
      *) fail "the unknown-peak pass admits the bright-spot question was not
checked, but does not say that black CONTENT is not a power state. That second
half is the point: the panel is on and scanning out:
$(_said)" ;;
    esac ;;
  *) fail "an unknown peak passed SILENTLY, so it reads exactly like a surface
proven to have nothing emitting on it. That is the conflation the whole change
exists to remove:
$(_said)" ;;
esac

# --- AND THE FAILURE NAMES THE PANEL'S STATE --------------------------------
# "dark" was being used for two things: a panel that EMITS NOTHING whatever is
# drawn on it (a backlight at zero, a monitor in standby) and a panel that is on
# and scanning out black CONTENT. Only the first survives something else
# drawing. A reader who cannot tell them apart cannot judge the risk.
PEAK=1 ; _r=$(_run sleep 0.000450)
case "$(_said)" in
  *'panel itself is ON'*) ;;
  *) fail "the bright-spot failure does not say the panel is still on and
scanning out. Without it the message reads as a monitor that failed to power
down, which is a different fault with a different remedy:
$(_said)" ;;
esac
case "$(_said)" in
  *'AVERAGES black'*) ;;
  *) fail "the failure does not distinguish itself from the whole-surface case.
Both exit 1, so the words are the only thing telling a reader whether the screen
is lit or merely carrying a bright spot:
$(_said)" ;;
esac

# --- THE MEASUREMENT, NOT THE THRESHOLD ------------------------------------
# EVERY CASE ABOVE GOES THROUGH THE OVERRIDE, which short-circuits the capture
# pipeline entirely. That is exactly how the alpha-channel bug survived its own
# test file: all the threshold cases passed with it still in. So one case drives
# the REAL grim-to-magick pipeline and lets it produce its own numbers.
#
# AND THE STUB MODELS A REAL COMPOSITOR'S CURSOR RULE. `grim` omits the pointer
# unless given `-c`, so the stub emits a frame with a bright block ONLY when it
# sees that flag, exactly as a compositor would. The hook must therefore pass
# `-c` or it measures a frame with no cursor in it and reports black: the second
# of the two independent blindnesses, and either one alone still certifies the
# state.
_vskip=${_vskip:-}
if command -v magick >/dev/null 2>&1; then
  magick -size 400x250 xc:black -fill white -draw 'rectangle 10,10 26,26' \
    PNG32:"$T/with-cursor.png" 2>/dev/null
  magick -size 400x250 xc:black PNG32:"$T/no-cursor.png" 2>/dev/null
  cat > "$T/bin/grim" <<EOF
#!/bin/sh
for _a in "\$@"; do [ "\$_a" = -c ] && exec cat "$T/with-cursor.png"; done
exec cat "$T/no-cursor.png"
EOF
  chmod +x "$T/bin/grim"
  _rc=0
  PATH="$T/bin:$PATH" WAYLAND_DISPLAY=wayland-0 \
    VIGILANCE_EDGE=sleep VIGILANCE_KIND=verify \
    VIGILANCE_SYS_BACKLIGHT="$T/nobacklight" \
    sh "$HOOK" sleep 2>>"$T/realmeas" || _rc=$?
  [ "$_rc" = 1 ] || fail "with a REAL capture of a black frame carrying a white
block, and the real ImageMagick measuring it, the hook returned $_rc instead of
1. Either it did not pass grim -c (so it measured the cursorless frame, which is
what a compositor really gives you) or the peak never reached the threshold
through the actual pipeline. Every case above this one uses the override and
would pass with both of those broken:
$(cat "$T/realmeas" 2>/dev/null)"
  rm -f "$T/bin/grim"

  # AND A SUPPLIED GRABBER REACHES THE SAME MEASUREMENT. A KDE Plasma session
  # has neither grim nor import and reaches for spectacle; without
  # VIGILANCE_SCREEN_GRAB such a box could only override the WHOLE ANSWER,
  # which replaces the statistic along with the capture and makes the tier a
  # fixture, or patch hook_lib to supply a tool.
  #
  # DRIVEN THROUGH THE REAL PIPELINE for the same reason as the case above: the
  # point is that only the FRAME'S SOURCE changes while the threshold, the
  # alpha handling and the whole-surface rule stay shared. So the grabber emits
  # the cursor frame and the hook must reach the same verdict it reached from
  # grim, with no grim or import on PATH at all.
  cat > "$T/bin/plasma-grab" <<EOF
#!/bin/sh
exec cat "$T/with-cursor.png"
EOF
  chmod +x "$T/bin/plasma-grab"
  _rc=0
  PATH="$T/nothing:/usr/bin:/bin" \
    VIGILANCE_SCREEN_GRAB="$T/bin/plasma-grab" \
    VIGILANCE_EDGE=sleep VIGILANCE_KIND=verify \
    VIGILANCE_SYS_BACKLIGHT="$T/nobacklight" \
    sh "$HOOK" sleep 2>>"$T/grabmeas" || _rc=$?
  [ "$_rc" = 1 ] || fail "with a SUPPLIED grabber handing over the same frame,
the hook returned $_rc instead of 1. The knob has to feed the real measurement
rather than bypass it, or an integrator on a third stack gets a tier that
either declines for ever or measures a value it was handed:
$(cat "$T/grabmeas" 2>/dev/null)"
  rm -f "$T/bin/plasma-grab"

  # AND AN OUTPUT GRAB REALLY IS SCOPED. Every docked-output case above goes
  # through the override, which answers for every output alike, so none of them
  # could tell a grab of DP-9 from a grab of the whole surface. This stub hands
  # back a lit frame for DP-7, a black one for DP-9, and a lit one when no
  # output is named, so only a hook that really passes `-o` gets it right.
  cat > "$T/bin/grim" <<EOF
#!/bin/sh
_o=
_p=
for _a in "\$@"; do [ "\$_p" = -o ] && _o=\$_a; _p=\$_a; done
case "\$_o" in
  DP-9) exec cat "$T/no-cursor.png" ;;
  *)    exec cat "$T/with-cursor.png" ;;
esac
EOF
  chmod +x "$T/bin/grim"
  _dock
  _rc=0
  PATH="$T/bin:$PATH" WAYLAND_DISPLAY=wayland-0 \
    VIGILANCE_EDGE=sleep VIGILANCE_KIND=verify \
    VIGILANCE_SYS_BACKLIGHT="$BL_ROOT" VIGILANCE_SYS_DRM="$DRM_ROOT" \
    sh "$HOOK" sleep 2>"$T/outmeas" || _rc=$?
  [ "$_rc" = 1 ] && grep -q 'DP-7 (' "$T/outmeas" \
    && ! grep -q 'DP-9 (' "$T/outmeas" || fail "through the real pipeline,
DP-7 captures lit and DP-9 captures black, and the hook returned $_rc with:
$(cat "$T/outmeas")
A hook that did not pass grim -o measured the whole surface for both"
  rm -f "$T/bin/grim"
  BL_ROOT=
  DRM_ROOT=
else
  # NAMED, NOT SILENT. Everything above needs magick, so
  # without it those assertions simply do not run while the
  # verdict below still claims them. environment.t already
  # carries this pattern: say what was NOT checked.
  _vskip="$_vskip magick (install $(dep_pkg magick))"
fi

pass "mean and peak, the measured noise floor, the real pipeline, a\
 supplied grabber, and docked outputs${_vskip:+ (not checked:$_vskip)}"
