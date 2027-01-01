# vigilance

**Cross an edge, and be vigilant that it took effect.**

vigilance owns what a machine does when you step away and when you come back:
lock, darken the peripherals, mute, restore. Two pillars, and the second is the
reason this exists as a framework rather than a script:

1. make sure all the things go dark when they should, and
2. make sure the mechanism that does it is still **working**.

It hardcodes no mechanism. It knows nothing of logind, swayidle, swaylock or
systemd; each of those is a hook that binds vigilance to one environment. The
point is not to patch the tools into behaving, it is to be smart about working
*around* them, and to notice when one has quietly stopped doing its job.

## The ladder

One dimension: how far the machine has withdrawn. Present tense throughout, so
a state names a condition the machine is **in**, never something that happened
to it.

    open     fully here; unlocked and lit
    lock     session secured; the screen is still lit
    sleep    peripherals down (DDC standby, backlights 0, LEDs off)
    suspend  machine in S3/hibernate

`vigilant go <state>` is declarative: say where you want to be and every edge in
between is crossed. `go suspend` from `lock` therefore fires the `sleep` hooks
as well, which is why suspending actually powers the monitor down instead of
leaving it lit.

Because it is declarative, `go` travels in **either** direction. That is right
when you genuinely mean "wherever we are, end up at `lock`", and wrong whenever
the request itself has a direction in it, which most do. So both one-way intents
have a name:

    go <state> atleast   deepen toward it, never raise    secure this session
    go <state> atmost    raise toward it, never descend   restore the display

Each of those exists because the plain verb went the other way on a live box.
Answering a lid-close with it lit the panel and left it lit for thirty minutes.
Answering a *resume* with it re-locked a session 1.5 seconds after the user had
unlocked it, because a resume can arrive once the ladder is already back at
`open`, and from there the plain verb descends.

**Edges** are the transitions, and hooks are keyed by them. A descent edge
shares its name with the state it enters; only the ascent needs words of its
own:

    open -> lock      lock        lock -> open      unlock
    lock -> sleep     sleep       sleep -> lock     wake
    sleep -> suspend  suspend     suspend -> sleep  resume

Ascent is **not** the descent reversed, and conflating them leaves hardware in
the wrong state. Leaving `sleep`, the saved level is valid, so a hook restores
it. Leaving `suspend`, USB has re-enumerated and a QMK keyboard has forgotten
everything, so the saved state is stale and the hook must re-assert from config.
Same hook, same direction, different correct behaviour, which is why the runner
passes the rung being **left** as `$2`.

Why it is built this way, what it assumes about the platform, and which
check enforces which invariant: `THEORY.md`.

## Commands

    vigilant go <state>       traverse to state, crossing every edge between
    vigilant go <state> atleast   deepen to state; never raise toward it
    vigilant go <state> atmost    raise to state; never descend toward it
    vigilant force <state>    assert state, ignoring the recorded depth
    vigilant only <state>     cross exactly one edge into state
    vigilant status           where we are, and where hooks live
    vigilant verify [edge]    ask the hardware whether it agrees
    vigilant hooks [edge]     what would run, in order, resolved
    vigilant plan [edge]      the same PER CONTEXT: session vs greeter,
                              each in its own direction's order. Exits
                              non-zero if a machine hook is wired to a
                              target the greeter cannot traverse to,
                              which today is invisible: [ -x ] is false
                              for a uid that cannot look.
    vigilant report           does reality match what we believe?
    vigilant rescue           one key: record everything, then recover
    vigilant due [edge]       when SHOULD this edge have fired?
    vigilant enforce          the supervision loop, for a timer
    vigilant audit            did past events produce the edges they should?
    vigilant timer            what is counting, and how long is left
    vigilant timer reset      restart the inhibit escalation clock without
                              ending the hold ("this one is expected")
    vigilant keep-awake 1h    hold the idle lock and blank off (1h, 2h, off,
                              cycle, more, less); never the battery suspend
                              or a lid close, and on expiry the held lock
                              happens if the seat stayed idle
    vigilant holders [--json] who is holding the screen up: keep-awake,
                              logind's idle inhibitors, and every holder.d
                              source (one JSON object per line with --json)
    vigilant holder-go <id>   bring that holder's window into view, routed
                              back to the source that issued the id
    vigilant idle [--json]    seconds idle, whether something else holds
                              idle off (null when the compositor cannot be
                              asked), keep-awake; as root, for seat0's active
                              graphical session, 78 for anything else
    vigilant session          which logind session is ours: this uid's
                              Class=user one (0 found, 1 none, 2 cannot tell)
    vigilant capabilities     what this build can do, `<name> <contract>`
                              per line (`session-hooks 1`, `idle-unit 1`)

The verb set is closed and the **argument is the state**, so a new rung can
never collide with a command name.

There is deliberately **no `vigilant check`**. The wiring audit is `setup.sh
check`, the only thing that knows the prefix, the dependency list and the plugin
tree it installed; a second implementation would be the same fact in two places.
It existed briefly as a stub aliased to `status` while three documents described
it as a wiring audit. That is worse than a missing command, because the missing
one fails loudly. It now does.

For the same reason there is **no `vigilant ack`** any more: it shipped for a
few hours as the name for what is now `vigilant timer reset`, and the name was
the problem, since it named the gesture rather than the subject and so could
not tell a reader what it would do. It refuses and points at the new verb,
because a notification delivered before the rename names it and a toast can sit
in a tray for days.

Exit codes are a contract, because units branch on them: `0` ok (including a
no-op), `1` crossed but a hook failed, `2` usage, `3` refused (a precondition
was not met and nothing happened).

`rescue` is meant for a single unmodified key, pressable blind when the screen
is gone. It records the full state **before** recovering, because the fault is
intermittent and the button is the only instrument that will be running. It
actuates nothing itself: recovery is `force open`, which crosses every ascent
edge through the hooks, so anything it drives exists once instead of twice.

## Twelve hook kinds

Five are **per-edge**, keyed by the edge being crossed:

    <edge>.d          DO it      actuators; drive the hardware
    <edge>.verify.d   CHECK it   did the edge actually take effect?
    <edge>.report.d   TELL       announce it outward (logind's SetLockedHint)
    <edge>.due.d      WHEN       when SHOULD this edge have fired?
    <edge>.block.d    WHY NOT    is something legitimately preventing it?

Seven are **cross-cutting**: they sit at the top of a scope rather than under an
edge, because each asks about the seat or the machine rather than a transition.

    audit.d           DID IT       did a PAST event produce its edge?
    alert.d           SHOUT        tell the HUMAN; raised by vigilant itself
    idle.d            HOW LONG     seconds since the last seat input
    watchdog.d        STILL FIRING is the mechanism alive AND emitting?
    concur.d          AGREED       does a deadline's owner agree the seat
                                   was quiet? One it never saw pass is
                                   DEFERRED, not missed.
    cursor.d          HIDDEN       does something auto-hide the pointer?
    holder.d          WHO          what holds idle off where logind cannot
                                   see? (a compositor's own inhibitors)

An audit hook names the edge in its own output, because one event source (a
journal) reports events for several edges. A `holder.d` source exits 0 naming
who holds idle off, 1 when nothing does, 78 when it cannot ask; any failure to
ask must be 78, never 1, because "nothing held" is what lets the watchdog call
a silent idle timer a wedge. Only its first line is the holder's identity
(alerts dedup on their text); indented lines after it, such as the shipped
wayfire source's window titles, are shown by `vigilant holders` alone. An
`idle.d` answer is a number and the **minimum** wins, so the source that saw
input most recently is the one that stops a stale clock manufacturing a false
overdue.

### The three questions

`verify`, `due` and `audit` differ in **tense**, and no one of them can answer
another. That is why they are three kinds and not one cleverer one:

    verify   NOW    does the hardware match the rung we believe we are at?
    due      SOON   is an edge pending and past its deadline?
    audit    PAST   did an event that already happened produce its edge?

Only the third can see an event that produced **no** edge. That is not a
hypothetical: a system unit ordered `Before=sleep.target` died 203/EXEC on every
single sleep for a whole refactor, and the box slept unlocked. Nothing was in a
wrong state afterwards and nothing was pending, so `verify` and `due` were both
blind to it, while the unit reported `enabled` and `canonical`. Both of those
hold for a unit naming a binary that does not exist. A failed `Before=` oneshot
does not stop the sleep.

`due` and `block` are read **inward** from the environment; `report` is written
**outward** to it. Both directions are hooks, so playing nice with a stock
mechanism never means hardcoding an assumption about which mechanism it is.

The verify tier is the one that earns the name. Without it an edge can log a
clean crossing over hardware that never moved, which is exactly how a monitor
once sat dark for two days behind a green light.

A hook may exit **78** to say **not applicable**: "there is nothing here for
me to do". That is deliberately distinct from 0, because exit 0 means both "I
did the work" and "not applicable", and nothing downstream can then tell a tier
where every hook *confirmed* from one where every hook *declined*. On a desktop
whose monitor has no DPMS standby and which has no panel backlight, both screen
verifiers declined and `verify sleep` said OK: the screen was checked by
nothing, and the tier that exists to catch exactly that reported green.

`vigilant verify` itself exits **78** when an edge has **no** verify hooks at
all, which closes the same hole one level up. `lock-on-sleep.service` runs
`vigilant verify lock` as `ExecStartPost` and systemd reads only the *status*,
so with 0 there an emptied `lock.verify.d` let the box suspend with its lock
verified by nothing. `report` gains a **coverage** section naming every edge
that acts with no verify tier, asked statically so it can see an edge the
machine is not currently on.

So `verify` now names them: `ok (3 checked, 1 n/a: panel-backlight)`, and an
edge where *every* hook declined is reported as `NOTHING CHECKED`, a FAIL: the
state is unknown rather than good. Using 78 is optional; a hook that exits 0 is
counted as having checked, so nothing existing changes behaviour.

A verify hook may also exit **75** to say **not due**: "I checked recently".
`hook_lib` supplies `hook_throttle <seconds>` for it, and the third code is
there for the same reason as the second: *nothing is wired to look* is a
failure, while *everything was checked within the hour* is the machine being
covered, and collapsing those two would make a fully throttled tier read as a
verify nobody performed, in the safe-looking direction. So 75 is counted apart
again, and a tier where every hook deferred is reported as such rather than as
`NOTHING CHECKED`.

**Only the standing recheck offers the deferral**, through
`VIGILANCE_RECHECK=1`. An explicit `vigilant verify` is always real, including
the one `lock-on-sleep.service` runs before a suspend, because "I looked an hour
ago" is not an answer to "is the session secured right now". What makes a slow
cadence safe is that the recheck forces a **full** verify on the first pass
after the rung changes, which is when drift is actually introduced: a keyboard
backlight once drifted 14 seconds after a crossing. See
`VIGILANCE_PERIPHERAL_EVERY` in the man page for the measurements behind it.

`block` hooks **fail open** by design: only an explicit exit 10 blocks an edge.
A broken block hook must never be able to suppress a lock, because suppressing
a lock is a security failure while allowing a redundant one is merely noise.

Hooks are **time-bounded**. They run in lexical order and the lock provider is
not first, so a hook that hangs blocks every later hook on its edge, including
the one that locks the screen. Under `lock-on-sleep.service` that removes the
guarantee outright: systemd kills the unit at its 25s timeout and nothing can
veto a suspend, so the box sleeps unlocked. Each hook therefore runs in a
session of its own (`libexec/run-bounded`, agent-tools' `run_bounded`), and a
timeout kills that whole session with a SIGKILL backstop, defaulting to 10s
and set by `VIGILANCE_HOOK_TIMEOUT` (`0` disables). What a hook that EXITED
started on purpose (a locker) is left alone, because killing a locker unlocks
the screen. The same bound covers `alert.d`, which is reached from a hook
failure: a notifier that hangs would otherwise block the very edge whose
failure raised it. With no `setsid` the bound falls back to `timeout(1)`,
whose SIGKILL reaches the hook but not a child ignoring TERM, and with neither
it is gone; `vigilant report` warns of both. The `audit.d` tier has its own
larger budget (`VIGILANCE_AUDIT_TIMEOUT`, 60s): it reads an external event log
and is legitimately slower than anything on the lock path, and sharing the
edge bound would retire the forensic tier by crying wolf.

`report` also compares the **edge budget** against `lock-on-sleep.service`'s
`TimeoutStartSec`: two numbers in two files that must relate, with nothing
else relating them. The number that matters is not the total but the time before
the screen is *locked*: hooks run in lexical order and `block.d` runs before all
of them, so anything ordered ahead of the provider delays the lock itself, while
`report.d` and `verify.d` run after it and risk only the unit being killed.

They also only apply in one direction. **A block may refuse to take the machine
down; it may never refuse to bring it back up.** Refusing a descent is the
tier's purpose and is safe: the machine stays awake and usable. Refusing an
ascent leaves it in a dark rung with the one path out vetoed, which would make
"the screen is dark and nothing will bring it back" a supported configuration,
and it disabled `vigilant rescue`, the panic key, until this was fixed.
Nothing is lost: the `unlock` edge performs no authentication (the locker does),
so blocking it never kept anyone out. A block hook wired on `unlock`, `wake` or
`resume` is ignored and reported by `vigilant report` as a wiring error.

The log is built in and mechanism-free, because a supervisor that only records
when an integrator wires something up is not a supervisor. Alerting a human is
policy (a toast, a bar, an intervention flag), so that is a hook. A flag
that persists needs to know when to come down, so a failing act or verify hook
stays **outstanding** (`vigilant outstanding`, a ledger beside the log) until
that same hook runs clean, and its `hook-failed` alert hands the sink
`VIGILANCE_ALERT_RECHECK`, a command answering "still needed?" with grep's
exits (0 yes, 1 no, 2 cannot tell).

**Every session is its own.** Like any desktop's locker, vigilance runs as the
session's user, for that session only: `vigilant session` names it (this uid's
`Class=user` session, so an enclave or a greeter has none), and the listener
(`vigilance-logind.service`, admitted per desktop by `desktop-gate`) holds a
logind sleep delay inhibitor, locks and verifies before sleep, and restores
after. The idle timer (`vigilance-idle.service`, the shared `swayidle-mgr`)
starts with the same target and also passes `session-gate`: a user manager
with no session of its own (an enclave, a lingering account) gets none. A
seated session its seat is not showing leaves the hardware (machine scope) to
the one it is. `enforce` FAILs and restarts a listener whose
inhibitor is missing; `report` names any user's session nothing guards. See
`docs/session-scope.md`.

Every crossing records **who asked**, as `cross lock: open -> lock src=idle`,
which is what lets the log answer the question people actually bring to it: why
did my screen go dark, and why did it come back. `VIGILANCE_SOURCE` carries it,
block hooks read it (it is why `phantom-guard` can debounce an idle re-fire
while letting a human's keybind through), and vigilant itself never branches on
it: **the vocabulary is open**, so wiring a new gesture means naming it, not
teaching the framework about it. A crossing nobody labelled records `unset`,
distinguishably. Two things are worth knowing before reading a log: a **lid
close arrives as `logind`** and cannot be told apart, because logind applies
its own `HandleLidSwitch` policy and emits the same `Session.Lock`; and an
unlock is `locker-exit`, the locker's unit stopping, so a crash and a human
typing their password read alike. `vigilance(1)` lists what the shipped callers
set, under **WHO ASKED**; the list is deliberately in one place only, because
the one it replaced was carried in two and both went stale.

## Two scopes, and why the greeter comes free

    /etc/vigilance/hooks        machine, root-owned, EVERY session
    ~/.config/vigilance/hooks   user-owned, no sudo ever

Peripherals belong to the **machine**: a monitor and a keyboard backlight should
behave the same whether or not anyone is logged in. Locking, audio and
notifications belong to a **user**.

That split is what lets a **greeter** session work with no configuration of its
own. It simply has no user scope, so it gets the machine hooks and nothing else,
and the peripherals dim at the login screen exactly as they do in a session
while nothing user-shaped (audio, notifications, the lock provider) even exists
to run. No duplicated config, no second code path, and no per-session filtering
pushed down into the mechanism. The greeter begins at the `lock` rung rather
than traversing to it, since there is no user session to protect.

The alternative designs are worse in instructive ways. One shared tree needs
per-session filtering, which makes the mechanism session-aware. Copying the
config for the greeter means two things to keep in step, and the copy is what
goes stale. A greeter cannot read an encrypted user home anyway.

**Ordering** follows the layering, in both directions. Machine is the lower
layer, so it comes up first and goes down last, exactly as systemd orders
units:

    descent   user 10->90, then machine 10->90
    ascent    machine 90->10, then user 90->10

Dependencies point user -> machine and never the reverse: a USB DAC powered
down by a machine hook must be back before a user hook tries to unmute it.

**Session defaults** reach every user without wiring their own:
`/etc/xdg/vigilance/hooks`, root-owned, is read *as the user scope* (the
`/etc/xdg/autostart` pattern), so the locker keeps the user layer's place in
the order. A user entry of the same name shadows a default, and a link to
`/dev/null` masks it, so one name never runs twice; `report` names each as
MASK, REDUNDANT or OVERRIDE. System users (the greeter, enclaves) never read
it, and a tree another uid could write is refused whole.

## What ships

`bin/` has the commands. `vigilant` is the edge runner; `swayidle-mgr` is a thin
single-instance idle timer; `idle-capture` and `lock-watch` are opt-in
diagnostics.

`libexec/` holds plugins that are **available and wired by nobody**.
An integrator chooses which run on which edge, because that is policy:

    hooks/dpms             power outputs off/on (wlroots, via wlopm): the
                           PRIMARY way a screen goes dark
    hooks/wake-arm         arm a keypress wake at every dark crossing, so
                           a DPMS-off screen always has its way back
    hooks/sway-dpms        power outputs off/on (SWAY sessions only)
    hooks/x11-dpms         the same, in an X11 session (xset dpms)
    hooks/ddc-monitor      real screen-off over DDC/CI (VCP D6), modeset-safe
    hooks/panel-backlight  the built-in panel backlight (an extra, or the
                           fallback where DPMS is excluded)
    hooks/lock-blank       paint the LOCK SURFACE black, and restore it: the
                           last resort, for a panel nothing can power down
                           (declines where a sysfs backlight can do it)
    hooks/screen-dark      VERIFY the screen is actually dark (framebuffer
                           + backlight, per output; DDC standby via
                           ddc-monitor's record)
    hooks/swayidle-watchdog  is the idle timer FIRING, not merely running?
    hooks/input-counters   idle.d: seconds since input, from kernel counters
    hooks/x11-idle         idle.d: the same, ASKED of an X server (xprintidle)
    hooks/swayidle-concur  concur.d: does the idle timer AGREE the seat has
                           been quiet for the stretch `idle.d` measured? A
                           deadline that passes is only a FAULT if it does.
                           Reads the timer's own heartbeat, so it needs no
                           privilege and no daemon. It deliberately cannot say
                           WHY a timer saw nothing, because a honoured
                           compositor idle inhibitor and a wedged timer look
                           identical from outside; both get the bounded
                           deferral escalation rather than an accusation
    hooks/cursor-autohide  cursor.d: is the POINTER auto-hidden on this seat?
    hooks/wayfire-idle-holder  holder.d: who holds idle off in wayfire (needs
                           wayfire-mods' idle-audit plugin)
                           Only asked where the panel is darkened by painting
                           black, because there a notification brings the
                           pointer up and those pixels emit. Answers for
                           wayfire (the plugin must be MAPPED, not merely
                           configured) and for X11 helpers; 78 elsewhere,
                           because a config-only mechanism such as sway's
                           `hide_cursor` cannot be asked at run time
    hooks/kbd-backlight    the keyboard backlight (vendor LED, discovered)
    hooks/mute-leds        the mute / mic-mute indicator LEDs
    hooks/logind-hint      SetLockedHint, so the rest of the desktop knows
    hooks/phantom-guard    debounce a spurious re-lock (a block hook)
    hooks/journal          an alert sink that works in any session
    hooks/swayidle-due     read swayidle's own timers as a `due` deadline
    hooks/locker-up        VERIFY the session is locked (or is not)
    hooks/logind-sleep-audit  did each real sleep produce its `lock` edge?
    hooks/swayidle-idle-audit did each idle timer firing produce its `lock`?
    providers/systemd-locker  bring a locker up as a transient systemd unit,
                           or directly if the user manager will not answer
    triggers/logind-lock   cross `lock` on logind's Session.Lock
    triggers/power-key     a power-key press lights a dark display (acpid)
    triggers/desktop-gate  ExecCondition: is this a desktop vigilance serves?
    triggers/session-gate  ExecCondition: has this uid a session of its own?

`power-key` is a sign of life that does not go through the compositor. When
the keyboard does nothing and the question is whether the machine is alive, a
compositor keybinding is the one thing guaranteed dead, so a press of the power
key is read by acpid instead, from `acpi/vigilance-power-key`, a rule a root
integrator renders into `/etc/acpi/events`. It runs `vigilant go lock atmost`
as the active seat's user: from a dark rung the panel lights and the session
stays locked, and from `open` it does nothing, so it can never lock a machine
in use. logind's own power-key action is the integrator's to set to `ignore`.
`setup.sh check` tells ARMED (acpid running, rule loaded) from merely placed,
and fails if any other rule also matches the key, since acpid runs every match
and a stock power-button rule shuts the machine down.

**DPMS is the primary mechanism.** `dpms` powers outputs off at a dark rung
and on at a lit one, and `wake-arm` goes with it: on wlroots nothing but an
external client turns an output back on, so every dark crossing arms a
keypress waker (a second swayidle, named `vigilance-wake`, whose resume is
`go lock atmost`). The idle timer's own `resume` covers only the dark screen
it asked for; a hand-run `go sleep` once stranded a powered-off panel.

**No record is trusted unchecked.** A request the ladder declines ("already
at `lock`") verifies the rung first and logs the verdict, and a LIT rung
found dark gets the `wake` act tier re-run in place, by that request or by
the standing recheck (`REPAIRED`, plus a `drift-repaired` alert). So the
display-on key relights a dark panel at `open` too. A lit screen at a dark
rung is re-darkened only when the idle clock shows nobody has touched the
machine since it went dark; otherwise it is reported and left alone, so a
stale record never blanks a user. A record of `open` over our own locker,
still running, is re-recorded as `lock`. Every crossing logs what its act
tier did, so a wake whose power-on declined says so on the next line. Hooks
find the compositor's socket themselves (`hook_wayland`): the resume unit has
no `WAYLAND_DISPLAY`, and that is how a resume once recorded `lock` over a
powered-off panel.

The fallbacks, in order: DDC standby (`ddc-monitor`) where a monitor offers
it, the backlight (`panel-backlight`), and last `lock-blank`, for a panel
that can be neither powered down nor dimmed to black. `dpms` was ON-only
while powering an output off crashed the Nvidia wlroots stack on manifestor;
the gate for such a box is the WIRING, so an integrator that does not trust
DPMS there leaves `dpms` out of `sleep.d` and keeps it on `wake.d`, where it
is also the recovery for an output something else switched off.

`locker-up` is the `lock` edge's missing partner. The framework's rule is that
for every hook which acts, a paired hook asserts it took effect, and the most
important actuator in the suite had none: on a real box the `lock` edge was
verified by three hooks that all check a **peripheral**. They assert the screen
is lit; not one asked whether the session was secured. Wire it in the **user**
scope only, never the machine scope, because a greeter *is* the locked state and
has no locker at all.

Two hooks guard the idle path, and neither substitutes for the other:
`swayidle-idle-audit` asks whether a timer that **fired** produced its edge, and
`vigilant report` asks whether the timers can fire **at all** by reading the
running swayidle's argv. The second exists because the first cannot see an exec
failure: when the command does not run, the log entry it would have written is
never written either. That is not hypothetical, and it is why both are here.

### What cannot be guaranteed

**Nothing can veto a suspend.** A unit ordered `Before=sleep.target` delays the
transition while it runs, and a delay inhibitor delays it too, but when either
fails or times out, logind proceeds. There is no supported way to refuse a
suspend outright, and a suite that could refuse one could strand a laptop on a
critical battery. So the suspend lock's goal is not prevention: it is that
sleeping unlocked becomes **loud and recorded** rather than a green light.
`lock-on-sleep.service` therefore runs `vigilant verify lock` after crossing, so
that "the unit succeeded" is a claim about the session and not merely about the
hooks.

## Platforms: what is generic, and what you should not wire

Most of this is platform-neutral. Seven of the shipped hooks are sysfs, I2C or
logind, with no Wayland in them at all. They work unchanged under X11, any
Wayland compositor, or none:

    ddc-monitor  panel-backlight  kbd-backlight  mute-leds
    logind-hint  journal  logind-sleep-audit  phantom-guard

Only `dpms` and `wake-arm` are compositor-bound (wlroots, via `wlopm` and
swayidle), alongside the swaylock provider and the swayidle `due` hook.
Those are plugins precisely so another environment can swap them.

**The rule that decides whether a screen hook helps or hurts:**

> Input restores a blanked screen for free exactly when the component that owns
> **input** also owns the **blanking**.

On X11 the server owns both, so `xset dpms` wakes on a keypress. A full desktop
(GNOME, KDE) blanks internally, same result. On bare wlroots the blanking is
delegated to an external client over IPC, which is why swayidle's canonical
config has to PAIR `output * power off` with `resume 'output * power on'`.

vigilance is by definition external. So anything it blanks, something must
explicitly unblank. Hence:

- **`panel-backlight` is a trade, not a free win.** A backlight written through
  sysfs is invisible to the input stack. Where the platform can safely blank
  the panel itself, this hook is both REDUNDANT and INFERIOR: same darkness,
  by a route a keypress cannot undo. Prefer the platform's mechanism and leave
  it unwired. It exists for the case where the platform cannot.
- **`lock-blank` exists because nothing else can repaint a locked screen.**
  Under `ext-session-lock` the lock surface renders above every layer-shell
  layer, so no overlay can cover it, and on a panel with no DPMS standby the
  hardware can only DIM: measured on a QD-OLED, `VCP 10 = 0` is dim, not
  black. So the locker has to do it, and swaylock is patched with a two-signal
  interface (`SIGUSR2` blank, `SIGRTMIN` restore) carrying no timer and no
  policy: WHEN to blank is this hook's business, driven by the ladder. On an
  OLED a black pixel is an off pixel, so this is a real power-down of the
  emitting surface without a power state the panel may not return from. It
  changes what is drawn, never whether the session is locked.
  It is **hardware-gated**, because it is a last resort and not a preference:
  a box with a usable sysfs backlight declines with **78**, since
  `panel-backlight` already takes that panel genuinely dark. Wiring it there
  costs the lock wallpaper and buys nothing, and worse, on an ascent the
  machine scope unwinds first, so the backlight comes back up showing a *black*
  lock surface and the wallpaper arrives after it: a visible black flash on
  every wake. The predicate is deliberately cheap ("is there a usable sysfs
  backlight") rather than honest ("can every output be darkened some other
  way"), which would need the output list and a ddcutil round trip on the lock
  path. `VIGILANCE_LOCK_BLANK=always|never` overrides it; `always` is for the
  mixed case the cheap test answers wrong, an internal panel with a backlight
  plus an external monitor without one.

- **`screen-dark` is the only check that asks the RUNG'S question.** Every other
  verifier asks about its own mechanism, and each can be satisfied or n/a on its
  own terms while the thing the rung MEANS goes unexamined. That is not
  theoretical: a lit screen survived four separate green verdicts: an
  unimplemented `D6` code, a monitor that vanished from its own map, a user
  session with no darkening mechanism, and a greeter with none either, and
  every hook was individually correct each time. The failure lived in the gap
  *between* per-device checks, which is exactly where a per-device check cannot
  look. It compares what the display is SHOWING against what the rung claims,
  so it holds when a mechanism is broken, never wired, or declined. Keep both:
  the device checks say WHICH mechanism failed, this says THAT the machine is
  lying.

  It does **not** measure emitted light, and an earlier version of this
  paragraph said it did. `grim` copies the *compositor's framebuffer*; a
  backlight is a panel property outside the compositor, so a capture reads the
  same whether the panel is blazing or completely off. Measured on manifold:
  `bl=0` at the `sleep` rung while this reported "still emitting, 0.277" once a
  minute. It had only looked right because `lock-blank` was painting the
  surface black there, and gating that hook to the hardware needing it removed
  the mask. So the backlight is now read directly: an observation, not an
  assumption.

  And a backlight speaks for its own panel, not for the machine. A laptop
  docked to two monitors reached `sleep` with its backlight at 0 while both
  externals kept showing the lock wallpaper, and this check passed, because it
  stopped at the backlight. It now excuses only the connector the backlight
  belongs to and judges every other active output: DRM's own power state where
  that says Off, otherwise a capture of that output alone (`grim -o`). DDC
  standby is invisible to a capture, so an output `ddc-monitor` put into a
  power state is excused through the record it keeps; a monitor it only dimmed
  is not, since dim is still emitting.

- **`sway-dpms` is how a GREETER goes dark, and it is safe in machine scope
  because it cannot act outside sway.** A greeter has no locker, so `lock-blank`
  has nothing to signal; on a panel advertising no DPMS standby `ddc-monitor`
  can only dim. So a greeter's sleep edge killed the keyboard and left the
  screen lit, on the session nobody is present to notice. The gate is the tool:
  `swaymsg` only talks to sway, so in a Wayfire session, which gets the same
  machine hooks, it simply cannot act and declines. `dpms` (wlopm) reaches sway
  too, so a box wiring both darkens a sway greeter twice, harmlessly.

- **`ddc-monitor` is not redundant with anything, and cannot be undone by
  input.** It speaks I2C to the monitor's own scaler, which no compositor and
  no X server can do: DPMS drops the video signal and leaves the panel to
  decide what that means. The corollary is that a keypress never reaches the
  monitor, so wiring it means the ascent must be armed by something.
- **Dark means POWERED DOWN, not hidden.** A backlight at 0 and a black lock
  surface leave the panel powered and are verified by reading back the layer
  that was written; a wedged eDP link echoed every backlight write while the
  panel stayed lit for nine hours. Wire `dpms` and `wake-arm` (or
  `ddc-monitor` standby) wherever it is safe, and treat the backlight and
  `lock-blank` as extras there and as fallbacks only where DPMS is excluded.

Which is one invariant, enforced in `bin/vigilant` and worth stating plainly:

> **Nothing may put the machine into a dark rung unless it arms its own way
> back.**

The idle timer's dark descent pairs its `timeout` with a `resume`, so
activity brings the screen back; any OTHER caller of a dark rung (a hand-run
`go sleep`) gets its way back from `wake-arm`, wired on the dark edges.
`vigilant enforce` refuses to FORCE a descent into a dark rung for the same
reason. The blackouts in this suite's history were all one bug in different
clothes: something went dark by a route with nothing armed to undo it.

## systemd owns the lock's lifetime

The lock is a transient `--user` unit, not a child process. The unit name is the
singleton, `systemctl start` blocks until the lock commits, and `ExecStopPost`
fires on unlock **and** on a crash. `Type=forking` with `GuessMainPID=no` is
load-bearing: swaylock forks a password backend, so cgroup emptiness is the
honest liveness signal for a process that forks helpers.

The suspend guarantee is a **system** unit ordered `Before=sleep.target`, so the
box cannot sleep unlocked. `go suspend` does not suspend: it fires that edge's
hooks, invoked by the unit. systemd stays the actuator and vigilant only crosses
edges, because the moment it initiates a power transition it competes with the
trust root instead of riding it.

`systemd/` ships eight units. The two that need root are `@USER@`/`@UID@`/
`@HOME@`-templated, because **`%h` in a system unit resolves to root's home**
regardless of `User=`. That is precisely how the suspend lock was fiction for a
whole refactor:

    lock-on-sleep.service     SYSTEM, Before=sleep.target: the suspend lock
    vigilance-resume.service  SYSTEM, After=suspend.target: come back to `lock`
    vigilance-logind.service  --user, the Session.Lock listener
    vigilance-enforce.timer   --user, the supervision loop, every minute
    vigilance-audit.timer     --user, the forensic pass, daily + Persistent
    vigilance-idle.service    --user, keeps the idle timer alive

`vigilance-idle.service` is **enabled against `graphical-session.target`**,
which a session starts only once the compositor has imported `WAYLAND_DISPLAY`
and `XDG_CURRENT_DESKTOP`. Three gates skip it where there is no desktop session
of this uid's own: `ConditionUser=!@system`, `desktop-gate` and `session-gate`.
It runs the one shared `swayidle-mgr` (`<prefix>/bin`, beside the plugins).

Supervision is **report-only** with ONE bounded exception, and it will never
force a descent into a **dark** rung, because such a descent has nothing armed
to bring the machine back. Not caution in the abstract: it is exactly how the
resume unit once blanked an active user's screen for 32 seconds.

The exception is the **idle inhibit bound**. A held logind idle inhibitor
legitimately suppresses every idle timeout, so a deadline passes and nothing is
wrong; unbounded, it is also how a leaked inhibitor keeps a machine unlocked
indefinitely with nothing saying so. Past `VIGILANCE_INHIBIT_REPORT` (3h) that
is reported, naming the holding process; past `VIGILANCE_INHIBIT_FORCE` (4h) the
session is secured anyway, as `go lock atleast` with
`VIGILANCE_SOURCE=inhibit-bound` so the crossing is attributable.

`vigilant timer` shows what is counting and how long is left, and `vigilant
timer reset` answers the report by restarting the clock. That is what makes
the force safe rather than a blind timer: reaching it needs a notification
ignored for the whole gap between the bounds **and** a seat genuinely idle past
the edge's own deadline, so a call somebody is attending is never cut off.
Either knob at `0` disables that half.

## The tray indicator (optional)

`indicator/` is an SNI tray icon for who is keeping the screen awake: an eye in
a ring, after the 1984 poster, round so it does not run together with the square
icons beside it. The RING is yours: light grey, lit gold as a clock while your
keep-awake runs, clockwise from 12 o'clock for the time left and scaled to the
two-hour maximum, so one hour reaches 6 o'clock. The EYE is everyone else's: a
closed slit on a dark disc while nothing holds the screen up, and wide open on a
red face, a black iris with a catchlight, while an app does. Both can show at
once; struck through means `vigilant` did not answer. It is a PRESENTER: it
polls `vigilant holders --json` every 5 seconds and acts only through
`vigilant`, so stopping it changes nothing about what locks.

    left click     go to the holder's window (each click the next one); with
                   nothing else holding, `keep-awake cycle` (1h, 2h, off)
    scroll         keep-awake one hour more (up) or less (down)
    middle click   keep-awake off

It is an install-time OPTION (`./setup.sh indicator`, its own venv inside the
payload, a `--user` unit), and `./setup.sh check` reports it running or
installed-but-not-running only on a box that installed it.

## Install

    ./setup.sh install     symlink the tools (+ man) into ~/.local
    ./setup.sh service     + enable the --user Session.Lock listener
    ./setup.sh all         both
    ./setup.sh check       tools, deps, plugins, units, man, device access
    ./setup.sh deps        the system deps (share/deps), one per line
    ./setup.sh deps install [runtime|test|optional...]
                           install the missing ones (sudo and apt, dnf or
                           pacman; default runtime). `install` offers it
                           on a terminal, fails naming it off one, and
                           only warns under an integrator (DEPS_INTEGRATOR)
    ./setup.sh test        the in-repo suite
    ./setup.sh uninstall   remove what install placed
    ./setup.sh indicator   OPTIONAL: the tray icon (install|app|service|
                           check|uninstall; default install)

`install` is the tools alone, which is what a provisioning layer delegates to.
`VIGILANCE_INSTALL_COPY=1` copies instead of symlinking, for a system prefix a
greeter must be able to read (a clone under a 0750 home cannot be followed by
another user).

## Privilege: declare it, check it, never take it

**Vigilance never escalates.** The tools, hooks, triggers and units carry no
`sudo`, `pkexec`, `setuid`, `setcap` or polkit policy, and that is a property
checked rather than promised (`test/no-escalation.t`). The ONE exception is
the installer, not the runtime: `./setup.sh deps install` runs the system's
package manager (apt-get, dnf or pacman) under `sudo` for missing system
packages, and `install` offers it on a terminal (the fleet's shared
installer library, `lib/deps_lib`). Any other system gets the list in
words. Otherwise it runs with the privilege it is given; where it needs more,
it **declares** the gap, **checks** whether a host closed it, and **reports**
what the gap costs. The action is always someone else's.

That leaves exactly five privileged facts, and one mechanism for all five:

    systemd/lock-on-sleep.service  -> /etc/systemd/system  a SYSTEM sleep unit
    systemd/vigilance-resume.service                       cannot expand %h
    udev/99-vigilance.rules        -> /etc/udev/rules.d    device access, below
    the `vigilant` group + members -> groupadd, usermod     device access, below
    VIGILANCE_INSTALL_COPY=1       -> a root-owned prefix, chowned root:root
                                      and stripped of group write

`setup.sh check` verifies all five and names the remedy for each. The last one
is a privilege **boundary**, not tidiness: a greeter executes hooks out of that
tree, so a file the unprivileged account can rewrite would run in another
security context. `cp -a` preserves the source's ownership even under root, so
the install chowns explicitly and `check` asserts it stayed that way.

Two things are deliberately **not** privileged. Hooks stay user-owned under
`~/.config`, because the ones that matter fire inside the user's own session and
the integrator should be able to edit them. And the idle clock reads only
kernel **counters**, never `/dev/input/event*`: a count carries no scancode, so
the mechanism is incapable of observing content rather than merely unwilling.

### Device access: the `vigilant` group

**Nothing here is a new mechanism.** The pattern is Debian's own:
`base-passwd`'s `users-and-groups` describes `audio` and `video` as "a group
... to give a set of users access to a device", and the box already carries
some forty groups doing exactly that (`scanner`, `lpadmin`, `render`, `kvm`,
`i2c`, `tcpdump`).
A set of users is precisely the case here: the desktop user **and** the greeter
both run these hooks. Each technique is lifted from a rule already installed:

    GROUP=/MODE= on a device node       i2c-tools' 60-i2c-tools.rules
    chgrp + chmod g+w on a sysfs attr   brightness-udev's 90-brightnessctl.rules
    ATTRS{class}=="0x03*" narrowing     ddcutil's 60-ddcutil-i2c.rules

**The one deviation is the group name**, and it is the same reason three times:
each standard group is *wider* than the capability being granted, so joining it
to move a brightness attribute buys an unrelated privilege.

    nodes                         distro group  what else that group guards
    /sys/class/leds/*/brightness  input         /dev/input/event*, i.e. raw
                                                READ of every keystroke
    /sys/class/backlight/*        video         /dev/dri/card0
    /dev/i2c-*                    i2c           EVERY bus, SMBus and SPD
                                                included, not just displays

The LED row is the decisive one. `input` guards two unrelated capabilities under
one name, so dimming a keyboard backlight would cost keystroke read, and that
price would fall on every consumer of this framework. Measured on both boxes:
the `input` group has **no members**, so nobody ever took that escalation.

The grant is **narrowed by node, not by class**, which is what keeps it smaller
than membership: only the attributes the shipped hooks touch are re-grouped, so
`input3::capslock` and the non-display i2c buses keep their distro groups
untouched. Writing a brightness attribute confers no ability to read events.

#### Why not the modern seat mechanisms

Both are the answer a reader should reach for first, and both are ruled out by
measurement rather than by argument:

* A **`uaccess` ACL** is seat-bound. Before a graphical login the seat belongs
  to the greeter, so the ACL reads `user:_greetd:rw-` with no entry for the
  desktop user, and the two SYSTEM units above are `User=<desktop user>` with no
  session at all.
* **logind's `SetBrightness`** refuses a seatless caller in as many words
  (`Your session has no seat, refusing`), which is those same units; and it
  accepts only `backlight` or `leds`, so it cannot cover DDC at any privilege
  level. Using it would mean two mechanisms where the group gives one.

A group grant is **seat-independent**, which is what a system unit needs, and it
is **additive**: the `uaccess` ACL still applies for the logged-in case, so the
ordinary desktop path loses nothing. And for sysfs there is no choice at all,
because it cannot carry a POSIX ACL: `setfacl` on a sysfs attribute returns
`EOPNOTSUPP` where the same call on a devtmpfs node returns `EPERM`. That is why
`brightness-udev` reaches for `chgrp` too.

Every user that runs vigilance must be in the group, the greeter user included
if greeter coverage is on. Without it the hooks are denied and **silently
no-op**, because `brightnessctl` failure is swallowed by design; `vigilant
report` probes the nodes for writability, since a requirement nothing verifies
is only a comment.

## Dependencies

`share/deps` is the only list: `sh setup.sh deps` prints it, one dep per
line (`<scope> <kind> <arg> <pkg>`), and `sh setup.sh check` probes it. A
missing RUNTIME dep FAILs the check naming its package, because most fail
soft in the hooks (one declines, `hook_dark` swallows the error), so their
absence is otherwise silent; a missing test dep warns; optional ones (the X11
and sway extras) are listed, never required. An integrator installs from it
(drydock installs a runtime or test dep whose probe fails). Multi-output
spanned locks additionally use the integrator's display-shape and wallpaper
tooling when present.

POSIX shell throughout; no daemon of its own.

## Tests

Two substrates run the **same** scenarios, because the integration between them
matters more than either one:

    sh test/run       stub substrate: fast, no root, no systemd
    sh test/vm/run    VM substrate: real systemd, logind and suspend

The rule that keeps it honest: the stub substrate stubs **actuators**, never the
**trust root**. Hardware is replaced by recorder hooks; systemd, logind and
suspend are never stubbed, because a stubbed `systemctl` lies, and a lying stub
is how a green test coexists with a broken box. A scenario needing them declares
`require systemd` and is skipped **visibly**, so a green stub run can never be
mistaken for full coverage.

This is not theoretical. Every bug in this suite's history was a wiring error,
not a logic error, and each one survived a green stub run.

**The stub substrate never touches the desk it runs on.** `test/run`,
`test/mutate` and every test run alone enter `test/jail` (bubblewrap): its
own pid namespace, no network or bus, an empty `/run` and `$HOME`, a
read-only root and no device nodes, so a wrong test (or a mutant, wrong on
purpose) cannot find, unlock or blank the live session. `test/jail.t`
checks each wall from inside. With no bwrap the suite refuses to run;
`TEST_HOST_REASON=<why>` runs it unjailed, for tracing a live bug, and
says so. The VM substrate needs none of this: the guest is the sandbox.

### The third tier: do the guards actually bite?

    sh test/mutate           break each guard on purpose (~70s)
    sh test/mutate <name>    just one

`test/mutants.rec` is a corpus: each record removes one guard and names the
tests that must notice. A guard nothing can kill is decorative, and decorative
guards are how "everything is green" and "nothing is checked" became the same
sentence here more than once.

It is paranoid about **itself**, because every failure of this discipline has
been in the instrument rather than the subject: a pattern that matched nothing
(so the file was untouched and the pass read as "the guard does not bite"), a
`sed` delimiter that clashed with `||`, and a mutation that produced unbalanced
shell and so "killed" on a syntax error while proving nothing. So the driver
asserts the mutation **landed**, that the result still **parses**, and that the
named tests were **green beforehand**: then, and only then, that one dies.

Matching is exact and whole-line: no regex, nothing to clash with the `||`, `*`
and `$` these lines are full of, and an absent line is a hard error rather than
a silent skip. `mutants.t` runs with the normal suite and re-checks that every
target line still exists, so rewording a guarded line fails in seconds instead
of quietly disarming a mutation nobody runs until next month.

The ladder is **declared once**, as a table of `rung / descent edge / ascent
edge / intent`. Five functions used to know the vocabulary by heart and five
more lists repeated it, with the rung list written out twice: eleven places
to edit in step and nothing to notice if one was missed. Intent belongs to the
**rung**, not the edge, which is why it collapses: `resume` is dark and `wake`
is lit purely because of where each *lands*. Adding a row to the table adds the
rung, both its edges, its intent, and every list that enumerates them. Policy
stays separate (`NEVER_ENFORCED`), because `suspend` is a real edge that simply
is not ours to force.

`hook_lib` separates the save/restore **discipline** from the **actuator**.
Define `level_get` and `level_set`, call `hook_level_dark` / `hook_level_lit`,
and you inherit the rules without inheriting `brightnessctl`: save once, assert
every time, **keep** the save when a device refuses a write, **drop** it when
the device cannot be read at all. That last distinction is the one that matters:
collapsing it left a stale save failing every ascent for four days.
`hook_dark`/`hook_lit` are now thin brightnessctl adapters over the same
implementation, so `brightnessctl` is the first caller rather than the shape of
the interface. `ddc-monitor` had to re-implement all of it by hand for a VCP
write, which is what made the split necessary.

`input-counters` is an `idle.d` source that needs **no privilege, no daemon,
and cannot see a keystroke**. It reads monotonic counters the kernel already
keeps: `i8042` IRQ totals for a PS/2 keyboard or trackpoint, and `urbnum` on
the parent USB device for USB input (xHCI handles NAKs in hardware, so a URB
completes only when the device actually sends a report; measured flat at idle).
Devices are found by walking **up** from `/sys/class/input`, so only things
that genuinely produce input events count. Counts carry no scancode, button or
coordinate, so the mechanism is *incapable* of observing content rather than
merely unwilling. The supervision timer already calls it once a minute, which
is exactly the sampling loop such a clock needs, so there is nothing new to
wedge, and the sampler is a systemd unit, the independent observer again.

Its limit is measured, not assumed: **anything that talks to an input device
increments that device's counter**. A QMK keyboard observed emitting a burst
every 40-60s with nobody present resets the clock that often, so it can never
witness the 480s a lock deadline needs. That errs toward *active*, which
suppresses a finding rather than inventing one, but a clock that returns a
number would make `report` call the deadline measurable while it was
unreachable. So the hook records the **longest quiet stretch it has ever seen**;
a ceiling far below the box's deadlines is the tell.

`report` carries a **deadlines** section asking, per deadline, whether anything
can measure it. The deadline that matters is expressed in *idle* time, and
vigilant could not read idle time: its only clock was time-since-entering-the-
rung, which over-reports on a machine in use (it once called `lock` 1616s
overdue while the machine was being typed on). So an idle anchor was refused
outright, which made the SOON question unanswerable and left a whole tier
inert. `idle.d` is that missing number: a cross-cutting source that prints
seconds since last input, or exits **78** for "I cannot tell". 78 is not 0:
0 means "input one second ago", so reading a missing answer as a number would
silently reset every deadline forever. With several sources the **minimum**
wins, so a stale one cannot manufacture a false overdue against a machine
somebody is sitting at.

**Forcing is retired.** `VIGILANCE_ENFORCE=force` does nothing. It was
unreachable by construction (`sleep` refused as a dark rung, `lock` refused as
idle-anchored, the intersection of forceable and measurable was empty), and
it had been superseded: every failure it would have acted on is now caught
closer to the cause. One sliver remained, and it is the failure that created
this package: the idle timer alive, correctly armed, and silently not firing.
A wedged timer passes the argv check, logs no event for `audit`, and leaves the
machine at a rung it genuinely matches. That wants *detecting*, which the idle
clock now makes possible.

`vigilant plan` ends with a **wiring fingerprint** over scope, edge, tier, hook
name and resolved target. Identical on two boxes means identical wiring; if it
differs, diff the `plan` output to see how. Boxes drifting apart silently is
documented history here rather than a worry, and the target is in the hash
deliberately: two boxes agreeing on the *name* of a hook that points at
different code is the shape the shadowed `/usr/local` binaries took.

## License

Apache-2.0.

## Development

An 80-column limit is enforced by a tracked pre-commit hook. Enable it once per
clone:

    git config core.hooksPath .githooks
