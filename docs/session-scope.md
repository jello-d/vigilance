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
   `systemctl --global enable`. The locker wiring (`lock.d`, the provider)
   moves to machine scope, `/etc/vigilance/hooks`. Root places files once;
   every process runs as the session's user. User scope stays for additions.
2. ACTIVATED PER SESSION, BY DESKTOP. Bound to `graphical-session.target`
   (started after the compositor imports its environment; a `default.target`
   unit starts before `XDG_CURRENT_DESKTOP` arrives), plus an
   `ExecCondition` helper that reads the desktop name, so "not my desktop"
   reads as skipped, not failed.
3. THE DESKTOP LIST IS DATA. Default: the desktops vigilance has hooks for
   (wayfire, sway, X11 XFCE), in one shipped file; a machine-scope file in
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
   InhibitDelayMaxSec (30s on dragonfly today only via unattended-upgrades;
   tackup declares a drop-in). A listener that never releases would stall
   every suspend.
6. ITS OWN SESSION, ASKED NOT ASSUMED. The listener finds its session from
   the compositor's pid (`/proc/<pid>/sessionid`, then logind), never the
   first graphical session. `Session.Lock` handling and `LockedHint` target
   that session's object path. This also fixes a LATENT bug: `logind-lock`
   today acts on every session's `Session.Lock` on the system bus.
7. LockedHint FROM A VERIFIED LOCK. Set by the `locker-up` verify, not the
   act tier, so `loginctl`, other desktops and the coverage check (9) read
   one honest fact.
8. ONE GRAPHICAL SESSION PER USER, DECLARED. A user manager is per user, not
   per session, and `graphical-session.target` supports one graphical
   session per user (GNOME and KDE live with the same limit). A second
   graphical session of the same user is named in a FAIL, never silently
   missed.
9. A MISSING LISTENER IS LOUD. Every `enforce` pass asks logind whether this
   session holds vigilance's inhibitor (FAIL, alert "a suspend now would not
   be locked", and restart the listener: the check can repair what it
   reports). It also asks whether every graphical session on the seat holds
   SOME sleep inhibitor and sets LockedHint on lock, so an unwired user is
   flagged by any other user's vigilance. `Restart=always` on the unit;
   logind-sleep-audit still catches a sleep with no lock record after
   resume.

### The greeter: its own machine-scope launcher, unchanged

tackup's `/etc/greetd/vigilance-greeter`, exec'd by every greeter sway config
(compositor autostart): machine hook scope only, starts at the `lock` rung
(`VIGILANCE_INITIAL_DEPTH`), darkens only while its session is in the
foreground, holds no sleep inhibitor (a greeter has nothing to lock). It
stays as it is.

The one line between the two: units in `/etc/systemd/user` also start for
`_greetd`'s user manager, and the greeter runs sway, so it passes the
desktop check. The in-session listener therefore reads its session's logind
`Class` and exits n/a for `greeter`.

## Migration, never a gap

1. vigilance ships the listener's inhibitor, resume handling, scoping and
   checks while both system units still exist. Double work is harmless:
   `atleast` / `atmost` are idempotent and the crossing lock serialises.
2. tackup places the units globally and moves `lock.d` to machine scope,
   then verifies live: the inhibitor held, one real suspend audited.
3. tackup stops installing `lock-on-sleep.service` and
   `vigilance-resume.service`, and its check refuses either one installed.
4. vigilance deletes both units and their setup.sh handling.

## Split

- vigilance: the listener (inhibitor, PrepareForSleep both ways, session
  scoping, the greeter-class exit), the ExecCondition helper and desktop
  list, LockedHint from verify, the enforce checks, deleting the two units,
  the VM tests.
- tackup: global placement and `--global enable`, `lock.d` at machine scope,
  the InhibitDelayMaxSec drop-in, the desktop-list file, removing the two
  system units from its wiring, the live verification.

## VM tests

The guest runs sway, wayfire and XFCE for real.

- Two users, two sessions: both inhibitors held, both locked before sleep,
  both `LockedHint=yes`.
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
