# Session scope: every user's session, no runtime root

A DESIGN, agreed with the user 2026-12-31, not yet built. Discussed with
tackup before any code. Delete this file once it has landed; the README, man
page and THEORY.md then carry what it says.

## The problem

Two root-run system units carry a hard-coded user, filled in at install
(`User=@USER@`, `/run/user/@UID@`):

- `lock-on-sleep.service`: `Before=sleep.target`, `go lock atleast`, then
  `verify`.
- `vigilance-resume.service`: after suspend, `go lock atmost`.

A second human logged in suspends unlocked, and the units run as the
installing user even when that user is not logged in. A user added without a
tackup run gets nothing at all: vigilance's user units and the locker
wiring (`lock.d`) are per-user today, so no unit, hook or locker exists for
them.

## The pattern it follows

No vanilla desktop runs a root lock-before-sleep unit. Each desktop brings
its own locker (gnome-shell, kscreenlocker, swayidle + swaylock,
xfce4-screensaver), and the shared layer is logind: `Session.Lock`,
`PrepareForSleep`, delay inhibitors, `LockedHint`. Packages install
globally; each piece activates only in its own desktop, by compositor
autostart, XDG autostart (`OnlyShowIn=` on `XDG_CURRENT_DESKTOP`) or a
user unit with a desktop condition. vigilance is the compose-it-yourself
kind, and does the same.

## The design

### In-session: like any desktop's locker

1. GLOBAL PLACEMENT, NO RUNTIME ROOT. The user units (`vigilance-logind`,
   the enforce and audit timers, swayidle-mgr's) go in `/etc/systemd/user`,
   `systemctl --global enable`. The locker wiring (`lock.d`, the provider,
   `locker-up`, mute) moves to SESSION DEFAULTS, `/etc/xdg/vigilance/hooks`,
   read AS the user layer and merged with it by name (the /etc/xdg/autostart
   pattern), NOT to machine scope: machine hooks go down after every user
   hook, which would put the provider behind mute-on-lock. Root places files
   once; every process runs as the session's user. User scope stays for
   additions and overrides (a same-name entry shadows, /dev/null masks).
2. ACTIVATED PER SESSION, BY DESKTOP. Bound to `graphical-session.target`
   (started after the compositor imports its environment; a `default.target`
   unit starts before `XDG_CURRENT_DESKTOP` arrives), plus an
   `ExecCondition` helper that reads the desktop name, so "not my desktop"
   reads as skipped, not failed. `ConditionUser=!@system` on every unit
   excludes system-range users (`_greetd`, and tackup's enclaves such as
   `jello-titan`, uid 999), as tackup's audio units already do.
3. THE DESKTOP LIST IS DATA. Default: the desktops vigilance has hooks for
   (wayfire, sway, X11 XFCE), in one shipped file, spelled exactly as
   `XDG_CURRENT_DESKTOP` spells it (here `Wayfire`); a machine-scope file in
   `/etc/vigilance` overrides it (tackup declares it). claims.t ratchets the
   list against the desktops the tests cover.
4. LOCK BEFORE SLEEP, BY A DELAY INHIBITOR. `vigilance-logind` holds a
   logind sleep delay inhibitor (polkit `inhibit-delay-sleep`: implicit yes
   for any session). On `PrepareForSleep(true)`:
   `VIGILANCE_SOURCE=suspend vigilant go lock atleast`, then `vigilant
   verify`, then release. On `PrepareForSleep(false)`: `go lock atmost`
   (src=resume), then re-take. One owner for both directions.
5. RELEASE ON EVERY PATH, BOUNDED. Lock failing, verify failing, the bound
   (about 20s) expiring: FAIL in the log and an alert, then release. A
   killed listener's inhibitor dies with its process. The bound stays under
   InhibitDelayMaxSec, which tackup sets explicitly (30s) in
   `/etc/systemd/logind.conf.d`, so unattended-upgrades' copy is not the one
   we depend on. A listener that never releases would stall every suspend.
6. ITS OWN SESSION, ASKED NOT ASSUMED. The listener finds its session from
   the compositor's pid (`/proc/<pid>/sessionid`, then logind), never the
   first graphical session, and PROCEEDS ONLY IF that session is owned by
   its own uid and is `Class=user`; anything else is n/a. An enclave
   (tackup/severance) has its own user manager, its own
   `graphical-session.target` and `XDG_CURRENT_DESKTOP=Wayfire`, and draws
   in the owner's compositor, so without the uid check it would resolve to
   the OWNER's session and lock it across the enclave wall. The unit
   conditions (2) and tackup's `enclave-off` mask row are belts; the
   listener does not rely on them. `Session.Lock` handling and `LockedHint`
   target that session's object path. This also fixes a LATENT bug:
   `logind-lock` today acts on every session's `Session.Lock` on the
   system bus.
7. LockedHint FROM A VERIFIED LOCK. Set by the `locker-up` verify, not the
   act tier, so `loginctl`, other desktops and the coverage check (11) read
   one honest fact.
8. ONE GRAPHICAL SESSION PER USER, DECLARED. A user manager is per user, not
   per session, and `graphical-session.target` supports one graphical
   session per user (GNOME and KDE live with the same limit). A second
   graphical session of the same user is named in a FAIL, never silently
   missed.
9. HARDWARE BELONGS TO THE SEAT'S ACTIVE SESSION. The greeter's rule
   ("darkens only while its session is in the foreground") becomes general:
   machine-scope hooks (panel power, DDC, backlights, kbd-rgb, the
   peripherals resume re-asserts) run only for the session logind reports
   `Active` on the seat; for an inactive one they are n/a, said in the log.
   An inactive session still LOCKS and sets LockedHint, so two sessions
   never fight over the hardware. Act and verify tiers only; the locker
   provider and `locker-up` act for the session, not the seat, and run in
   either scope (the runner's SESSION_HOOKS), so even a provider wired at
   machine scope keeps an inactive session's lock. A session becoming
   Active again (a VT switch) triggers a full verify of its current rung,
   whose drift
   repair re-asserts that session's hardware state.
10. THE LISTENER ENDS WITH ITS SESSION. A killed compositor can skip
    stopping `graphical-session.target` (tackup's orphan check 7), so the
    listener watches its session (logind `State`, `SessionRemoved`, or the
    compositor pid) and releases its inhibitor and exits when it goes; it
    never reacts on behalf of a dead session.
11. A MISSING LISTENER IS LOUD. Every `enforce` pass asks logind whether this
    session holds vigilance's inhibitor (FAIL, alert "a suspend now would not
    be locked", and restart the listener: the check can repair what it
    reports). It also asks whether every graphical session on the seat holds
    SOME sleep inhibitor and sets LockedHint on lock, so an unwired user is
    flagged by any other user's vigilance. `Restart=always` on the unit;
    logind-sleep-audit still catches a sleep with no lock record after
    resume.

12. THE IDLE TIMER IS PER SESSION TOO. `vigilance-idle.service` is enabled
    globally against `graphical-session.target` and runs the one shared
    `swayidle-mgr` (`<prefix>/bin`, beside the plugins), like the listener.
    Its third gate, `session-gate`, admits only a uid with a `Class=user`
    session of its own: an enclave or a lingering account of ANY uid range
    has a user manager, a `graphical-session.target` and a desktop name,
    and an idle timer there would lock, blank or sleep its owner's screen.
    It needs the session launch to start `graphical-session.target` for
    every user: on tackup desktops today only one user's `wayfire.ini`
    does, so tackup's greetd session command takes that job.
    `vigilant capabilities` says `idle-unit 1`.

### The greeter: its own machine-scope launcher, unchanged

tackup's `/etc/greetd/vigilance-greeter`, exec'd by every greeter sway config
(compositor autostart): machine hook scope only, starts at the `lock` rung
(`VIGILANCE_INITIAL_DEPTH`), darkens only while its session is in the
foreground, holds no sleep inhibitor (a greeter has nothing to lock). It
stays as it is.

What keeps the two apart: units in `/etc/systemd/user` would also start for
`_greetd`'s user manager, and the greeter runs sway, so it passes the
desktop check. `ConditionUser=!@system` keeps the units out of `_greetd`,
and the listener's own check (its session's uid and `Class=user`) makes it
n/a for `greeter` even without that.

## Migration, never a gap

1. vigilance ships the listener's inhibitor, resume handling, scoping and
   checks while both system units still exist. Double work is harmless:
   `atleast` / `atmost` are idempotent and the crossing lock serialises.
2. tackup places the units globally and moves the session rows to
   `/etc/xdg/vigilance/hooks`, retiring its user copies in the same run,
   then verifies live: the inhibitor held, one real suspend audited.
3. tackup stops installing `lock-on-sleep.service` and
   `vigilance-resume.service`, and its check refuses either one installed.
4. vigilance deletes both units and their setup.sh handling.

## Split

- vigilance: the listener (inhibitor, PrepareForSleep both ways, session
  scoping by uid and Class, ending with its session), the active-session
  rule for machine-scope hooks, the ExecCondition helper and desktop
  list, LockedHint from verify, the enforce checks, deleting the two units,
  the VM tests.
- tackup: global placement and `--global enable`, the session defaults,
  starting `graphical-session.target` from the greetd session command for
  every user, publishing the shared `swayidle-mgr` and retiring the
  per-user copies,
  the InhibitDelayMaxSec drop-in, the desktop-list file, removing the two
  system units from its wiring, the live verification.

## VM tests

The guest runs sway, wayfire and XFCE for real.

- Two users, two sessions: both inhibitors held, both locked before sleep,
  both `LockedHint=yes`, and ONLY the active session's hardware hooks ran
  (the inactive one's are n/a in its log).
- An enclave-shaped user (system-range uid, its own user manager and
  `graphical-session.target`, `XDG_CURRENT_DESKTOP` set, no logind
  session): no listener, no inhibitor, no idle timer, the owner's session
  untouched. The same with a NON-system uid: session-gate skips it.
- A fresh user logged in through greetd, with no config of its own: the
  listener, the idle timer and the session defaults, and a real suspend
  locks it.
- The compositor killed without its target stopping: the listener
  releases and exits.
- A desktop not on the list: no listener, no inhibitor, and the coverage
  check does not count it as ours.
- The greeter: no inhibitor; dark and wake still work.
- The listener killed mid-session: enforce FAILs within one pass and
  restarts it.
- A same-user second graphical session: named.
- The bound: a locker that never commits releases the inhibitor at the
  bound, with a FAIL.

## Open

- Whether a session on an inactive VT can complete ext-session-lock
  (tackup's second-user-vmcheck). If not, it hits the bound and is named.
- Whether the greeter's sway starts `graphical-session.target` (wayfire's
  does here). Either way the Class check decides.
- A related finding, its own fix: logind lists swayidle holding a sleep
  delay inhibitor ("Swayidle is preventing sleep"), while
  `bin/swayidle-mgr` says its `after-resume true` arm takes none. A wedged
  swayidle holding it could stall each suspend to InhibitDelayMaxSec.
  LATENT; check, then fix or correct the comment.

## Left out on purpose

- Owning idle or locking for GNOME or KDE: their desktop does.
- Any root helper: logind is already the cross-session lever.
