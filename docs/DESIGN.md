# Bugsy: design

Bugsy is a bug-reporting addon for WoW: Forever 1.60.1 (Interface `16001`, Lua 5.1). It replaces
the usual error collector and its viewer, and adds what they lack: problems grouped with evidence,
attribution that keeps its uncertainty, a report a player can hand to an author, and a small
library authors can use to add context.

The measured and source-verified facts this rests on are in [FOREVER-PROBE.md](FOREVER-PROBE.md).
The report format is [REPORT-SCHEMA.md](REPORT-SCHEMA.md), the author library
[LIBRARY.md](LIBRARY.md), and the plan [BACKLOG.md](BACKLOG.md). Reviews: Codex round 1
(2026-11-17) shaped §3-§10; its findings are folded in, not listed separately.

## 1. What the player and the author get

The player can answer, from Bugsy's window:
- what went wrong (a readable summary, how many times, first and last seen);
- which addon seems involved, and how sure that is;
- what to give the author (a report previewed before copying);
- where to report it (the author's destination when known, "unknown" when not);
- whether anything was sent: **never**. Bugsy contacts nobody. A copied report is "copied", not
  "submitted".

The author gets, in the first report: exact versions, the full accessible error and stack, how
often and since when, what the player was doing, the context their own addon chose to record, and
what Bugsy could not read (restricted, truncated, sampled), stated rather than silently missing.

Two kinds of problems:
1. **Detected**: Lua errors, `LUA_WARNING`, blocked and forbidden actions, and failures an addon
   caught and reported itself through the library.
2. **Player-reported**: "Report a problem" with no error (an empty AltStable tab, a failed sync, a
   wrong Glass Gear arrow). The player picks the addon; Bugsy attaches what that addon registered.

## 2. Shape

One player-facing addon, folder `!Bugsy` (title "Bugsy"), loading early by name.
One embedded library, `LibBugsy-1.0`, for authors (phase 2). Five layers, each with one job:

```
 capture  ──raw records──▶  incidents  ──▶  diagnostics  ──▶  presentation
 (critical path)            (store)        (deferred)        (UI)        ──▶ export
```

| Layer | Files | Runs | Job |
|---|---|---|---|
| Capture | `Compat.lua`, `Capture.lua` (native handler, events, collector provider) | inside the error handler / event / callback | Take what exists only now into a bounded queue. Nothing else. |
| Incidents | `Signature.lua`, `Store.lua` | deferred drain | Signatures, grouping into problems, samples, counters, caps, SavedVariables. |
| Diagnostics | `Attribution.lua`, `Patterns.lua`, `Context.lua` | drain / on view | Who is involved and why we think so; known-pattern explanations; the environment. |
| Presentation | `Locale.lua`, `Theme.lua`, `Widgets.lua`, `Model.lua`, `UI.lua`, `ReportUI.lua`, `Options.lua`, `Minimap.lua` | on demand | The window (problems, details, the report flow), its looks, quiet notices, the Options page, the minimap button. |
| Export | `Report.lua`, `Json.lua` | on demand | The canonical report, Markdown and JSON, redaction, size trimming. |

The reporting engine never depends on LibGlass or GlassUI. The window's Pearl look (#28, B-21)
**borrows** a LibGlass another addon loaded (Bugsy embeds no library, #26), and is built under one
`pcall` with the Forever look as its fallback, so a LibGlass error can still be reported.

## 3. Capture

### Providers and event ownership

Exactly one provider owns each kind at any moment.

| Mode | Lua errors | Entered when |
|---|---|---|
| **native** | our handler | no collector global at our file load (the intended setup) |
| **collector** | another error collector's per-error callback (`Capture.COLLECTOR`) | that collector's global with its API present at file load, or appearing later from any other mode |
| **displaced** | possibly nobody: Bugsy says it is unsure | the handler changed and no error has reached our handler since |
| **chained** | our handler, through another addon's wrapper | displaced, then a real error (one with a client error height) reached our handler (several UI suites and large addons wrap the previous handler) |
| **front** | our front handler, installed **ahead** of that wrapper, which it passes each error on to | displaced or chained, no collector, and Bugsy's one attempt this session succeeded (D14) |

`LUA_WARNING` and `ADDON_ACTION_*` belong to **our event frame in every mode**. In collector
mode, the collector's copies of them (messages starting `LUA_WARNING: ` or `[ADDON_ACTION_`; the
`[%s] ` prefix is the same in all its locales) are skipped. So every occurrence counts, in any
locale, with no once-per-addon limit and no takeover window to double-count (Fable review).

**Detection.** At every `ADDON_LOADED`, at `PLAYER_LOGIN`, at the start of every drain and when
the window opens, `geterrorhandler() ~= ourHandler` means only "the handler changed" (P11 checks
the comparison is reliable). It is a transition, not a verdict: the mode becomes displaced, and
the next real error reaching our handler makes it chained. A late replacement between checks is
seen at the next drain or window open. Then Bugsy tries once to go in front (below). A wrapper
that later **gives our entry point back** (it restores the handler it had saved) ends displaced or
chained at the next check: our handler installed again is native, our front installed again is
front, still passing on to the handler it replaced (#47). Nothing is installed or tried for it,
and the transition is recorded with `action = "restored"`. The evidence that errors came
through that wrapper is dropped with it: the same function installed again is displaced until an
error reaches us through it again. Bugsy records a
transition only when the current handler differs from the last one recorded, from the same read
of the handler that set the mode:
`handlerChanges` keeps the last 5 `{ at, afterAddon, action }` (`action = "front"` for our own
front installation, `"restored"` for an entry point given back) and counts older ones in
`handlerChangesDropped`. It enters collector mode only when the collector's global exists
**and** its API checks out: `GetDB`, `GetErrorByID` and `GetSessionId` are functions, and so is
`EventRegistry.RegisterCallback`. It never claims the new handler *is* the collector's; the status
line says it is "reading from another error collector". Otherwise: displaced, then front.

**Liveness evidence.** A call counts as an error delivered through the installed handler only
when `GetErrorCallstackHeight()` is a number at that moment: the client has an error in flight
(measured, FOREVER-PROBE §7: nil for a direct `geterrorhandler()(msg)` call and for `xpcall`). A
nil-height call, typically a library holding our original handler, is recorded and changes
neither the mode nor the evidence a check reads. While our front is installed the mode stays
front. Collector mode is never left from a handler. Liveness runs under its own `pcall`, inside
the handler's guard (#53): its getters are the client's or an addon's replacement, and one that
throws is an internal failure, never an error out of Bugsy's handler. The call goes on
(capture, and the front's pass-on, once, with every argument), and it runs outside the capture
body, so the measured levels hold.

**Front (D14; Codex design review, three rounds, 2026-11-17).** An addon that wraps the handler can
keep some errors for itself or stop passing errors on (measured in the owner's setup, §7). So,
in a check, when the mode is displaced or chained, no collector API is usable, the saved setting
`front` is on (read **once a session**, at our `ADDON_LOADED`; `/bugsy front` changes the next
session) and this session has not tried yet, Bugsy:
1. marks the attempt (one a UI session, success or not), keeps the current handler as its next
   handler (never changed afterwards), and calls the **current** global setter with
   `Capture.front` under `pcall`;
2. counts it installed only if `geterrorhandler() == Capture.front` afterwards, whether the
   setter returned or threw (a collector's no-op setter fails this; nothing is restored), and
   records the transition with `action = "front"`.

`Capture.front` runs, in this order: the **passing guard** (while it is passing an error on, any
call into either of our entry points is not recorded: the first call with the same message is the
wrapper passing it back, `passReturned`; any other is a distinct report made meanwhile, dropped and
counted as a loss, `passSuppressed`, which the status and reports include);
**collector exclusion** (in collector mode no native capture, `nativeInCollector`, but it still
passes on); the busy guard; liveness; capture with the **same nesting as the handler**
(front → `pcall` → body, so the measured levels and `FALLBACK_LEVEL` hold); then **passing on**,
synchronously and once, `pcall(next, msg, ...)` with every argument (failures counted,
`forwardFailed`, never rethrown). Our original handler runs the same guards, in the same order.

Best effort, stated in the limits: a wrapper that **defers** its pass-on reaches our original
handler later and is recorded a second time; a distinct report made **synchronously** while the
wrapper runs is dropped; the wrapper's own stack levels may be off by Bugsy's frames (it computes
them itself; fixed offsets point at our frames); its code runs **outside Bugsy's budget** (the
critical path's bounds cover Bugsy's own work only). A later wrapper that saves our front is
noticed (displaced, then chained when a real error reaches the front through it); there is no
second attempt, so the chain later wrapper → front → first wrapper stays intact. Each sample
records how it arrived: `entry = "handler" | "front" | "event" | "collector"`.

**Backfill and counting.** The collector's error objects are mutable and cumulative: `counter` grows
across sessions (a repeat from another session moves the object to this session **without**
resetting it), and `stack`, `locals` and `time` are rewritten on some repeats. Bugsy keeps a
weak-keyed watermark per object (`seen[obj] = counterAtLastRead`). The switch is one
non-yielding routine: **register** the live callback, then
**reconcile** `GetDB()`, both sharing the watermark; our event frame stays registered (D10). Registering first also covers a notification
raised while reconciling. The mode becomes `collector` only once the registration has returned
(#61): a registration that raises leaves the mode as it was (`displaced` at our load, since the
collector keeps the handler and ours would take its errors away), is counted
(`subscribeFailed`) and logged as an internal failure, and the status says Bugsy couldn't connect
to the collector. Every normal check (an addon's load, login, a drain, the window) tries again;
the reconcile that follows a successful registration reads what the collector stored meanwhile.
One subscription a session, one reconcile per switch.
- **Seeding** (an object read for the first time, at reconcile or in a live callback): its
  `counter` is not trusted as this session's count. An object from another session sets the
  watermark and counts nothing. An object already in this session counts **one** occurrence and
  marks the problem `countIncomplete` ("at least"): how many of its counter happened this session
  cannot be reconstructed. The watermark is set to the counter.
- **After seeding**, each read adds `counter - watermark`; a counter lower than the watermark
  (a reset) re-seeds.
- **Exactness is relative to the baseline.** When the standalone collector is present at our file
  load, the switch (and so the seeding) runs at our file load. It starts its session during its own
  file load, so errors raised by addons loading between it and us precede our baseline: those
  objects seed as "at least one" (`countIncomplete`). Deltas **after** an object's seed are exact;
  nothing before it is claimed.
- The evidence (message, stack, locals) is **copied as strings at read time**, never kept by
  reference. Warnings and actions are not backfilled: our event frame owned them until the switch.
- Provenance: `provider = "collector"`, `stackOrigin = "collector"` (the stack may be from an
  earlier repeat), `observedAt` = our read time. A **live** callback runs synchronously inside
  the collector's handler, so `inCombat`, `instanceType` and `taintLog` read there are occurrence-time
  facts; at **reconcile** they are markers `{ unavailable = true, reason = "backfill" }`, and the
  occurrence time is the collector's `time` marked `approximate`.

- A brand-new object seen live (counter 1) is this very error: it counts exactly. Locals from
  the collector (which always captures them) are copied only when Bugsy's locals setting is on.

**Limits of collector mode**, printed by `/bugsy status` and carried in every report
(`capture.limits`): secret messages are not stored by the collector; past 10 errors a second it drops
everything, uncounted; stacks may come from an earlier repeat; no breadcrumb cursor at error time.

A compatibility global with the collector's name (so embedded copies bail) is **not** planned for
the MVP (B-17). An addon embedding a copy keeps working through collector mode with the limits
above. Whether that is acceptable for daily use is a P7 acceptance question.

### The native handler (the critical path)

1. **It never throws and never recurses.** `busy` is set before the protected body and cleared
   after every outcome. A call while `busy` only increments `nested` and returns. The body runs
   under `pcall`. A failure increments `failures` and keeps at most 5 failure messages, each only
   if it is a readable **string**, cut to 200 bytes. Nothing in the recovery path calls
   `tostring` on a non-string.
2. **It accepts only plain messages.** A message is used as text only if it is a readable string
   (a readable number is formatted). Any other type (a table, possibly with an author's
   `__tostring`; a boolean; nil) is stored as `{ unsupported = "<type>" }` without being called.
3. **It takes only what will be gone later**, under the tier the budget allows (§6): the message
   (cut to 2 KB at capture), the stack (`debugstack` at the error level, cut to 6 KB; the first
   12 lines in the "top" tier), locals only when the player turned them on (cut to 3 KB), `time()`,
   `GetTime()`, `InCombatLockdown()`, `IsInInstance()`'s type, the taintLog CVar, the session, and
   the library's breadcrumb sequence and context revision (integers, checked readable).
   `debugstack`/`debuglocals` allocate before we can cut; their cost is measured (P8), not bounded
   by us.
4. **Stack level is computed in the handler body itself**, not in a helper, and `debugstack` and
   `debuglocals` are called **directly** from that body (through `pcall`, its C frame becomes
   level 1 and every level is one short; Blizzard's own handler calls them directly). If one
   throws, the body's own `pcall` counts the failure. Blizzard's formula when
   `GetErrorCallstackHeight()` is a number (`stackOrigin = "error"`); else a fixed level from P2
   (`"fallback"`, or `"event"` for warnings and actions). Events run as event → `pcall` → body,
   the handler's nesting, so one constant serves both. Signatures skip the leading run of Bugsy's
   own frames, so a level that lands short never changes a signature; attribution skips the
   leading run of its capture plumbing (`Capture.lua`), so it never changes the suspect (#56).
5. **Every value is checked with `Safe` before any touch**: message, stack, locals, event
   arguments, library integers, and failure values. No truth test (`if x then`) on an unchecked
   value.
6. **One record into a bounded queue**, then the drain is scheduled (below). Formatting,
   signatures, grouping, attribution, UI and SavedVariables writes happen in the drain.
7. **No author callbacks run in it.** The library's integers are read with `rawget`.

`LUA_WARNING` and `ADDON_ACTION_BLOCKED/FORBIDDEN` arrive on our event frame (native and displaced
modes) and use the same budget and queue with kind `warning`, `blocked`, `forbidden`; the event
name, the named addon and the function are kept as separate fields. Every occurrence counts.
Blizzard's own displays of the same events are hidden at load by default, as the collector does
(B-18, #33): the blocked-action popup and the "Interface action failed" message (on Forever both
go through Blizzard_Game's `GameEvent` router: `GameEvent.UnregisterInternalEvent`) and the Lua
warning window (`LUA_WARNING` on `ScriptErrorsFrame`). The router's handlers are its own locals,
so the setting (`hidePopups`, `/bugsy popups hide|show`) is read once a session, like front.

### The drain

One `drainScheduled` flag. Scheduling: if the flag is false (or was set more than a second ago:
a watchdog, since a timer that never fires must not stop capture for good), set it and call
`C_Timer.After(0, Drain)`; if that call fails, clear the flag, count it and keep a
`scheduleFailing` flag (cleared when a timer is armed again), which the status shows with the
occurrences waiting (`Capture.waiting`: a record's own count and each count entry's repeats, "at
least" when one is a lower bound) (#60). Work a failed timer left in memory doesn't wait for the
next error: `Capture.recover`, called from outside the error path (the window opening, an addon's
load, login, and the open window's `OnUpdate` twice a second, which needs no timer), tries one
timer and, if that fails too, drains right there under the same budget. One attempt a call, never
a loop, and a record leaves the queue once, so nothing is processed twice. The open window also
redraws its footer when the health changed without a store change. `Drain` clears the flag first, processes
records under a budget (at most 50 operations **or** 4 ms by `debugprofilestop`, at least one a
pass, each record's own work bounded by the byte caps), each under `pcall` (a failing record is
dropped and counted), and reschedules itself while work remains. **Pending work** is the queue
**and** the count map (§6): a count-tier update schedules the drain the same way. Once the queue
is empty (a record may make the problem a count adds to), the drain transfers count entries under
**the same budget** (#46: a transfer can scan every stored problem and notify the window), one
at a time: each is taken out of the map before its transfer, so it is transferred once (a failure
drops that entry and counts it, never replays it) and a repeat arriving later starts a new entry.
What the budget leaves waits for the next pass. **The session's end** (#54): at `PLAYER_LOGOUT`
and `ADDONS_UNLOADING` (measured order, P16: `ADDONS_UNLOADING` first, then `PLAYER_LOGOUT`; the
client writes SavedVariables after both), the last events before that write (a reload, a
logout, an exit), no timer will fire again, so `Capture.finish` drains everything still in
memory in one pass with no time budget, bounded by the caps (200 records + 100 count entries).
From then on each scheduling drains at once instead of arming a timer, so an error from another
addon's logout handler, dispatched after ours, is stored too. A record leaves the queue before it
is stored and the queue lives in memory only, so nothing is stored twice or replayed by the next
session. From the first of those events the store is **quiet**: what it stores reaches no change
listener, so a late delivery's drain, which runs inside the error handler, never reaches the chat
notice, the sound or the window's redraw (Codex on #70). The first flush leaves `lastExit` in the
database (the session, the events, the records and count entries waiting then, the deliveries
after it; bounded, validated at load and read by nothing but the probe), so P16 can tell a run
that had work pending from one that didn't. The order of those events and whether their writes
survive is P16 (`shutdown`, rev 2).
Handled errors from the library wake it through the bridge (§11). Errors before our `ADDON_LOADED` stay in the in-memory queue; the drain does nothing
until the saved table is adopted, then merges them (P5 checks timer behaviour during load).
**The locals setting before `ADDON_LOADED`** (#55): `LoadSavedVariablesFirst` makes `BugsyDB`
readable at file scope (P5, measured), so `Capture.lua` reads the saved setting just before it
installs the handler. An error while our files load, and the errors of a collector already loaded
(read at install), follow the player's choice. Only an explicit `true` in a table of our format
turns locals on; a first install, another format or junk reads as off, as `Store.adopt` reads it.
`ADDON_LOADED` then puts the adopted settings in its place.

## 4. Incidents and grouping

**Raw record → occurrence → problem.** Signatures are computed over the **captured** (cut)
evidence, so a re-capture of the same error always yields the same signature.

- **Stack lines** used by signatures: the first 12 lines of the stack, ignoring `[C]: ?` and
  `(tail call)` lines.
- **Locations**: the **first path of each line**, as `Folder/path.lua:line`. Measured on Forever,
  each line names its file twice: `[Interface/AddOns/X/f.lua]:12: in function
  <Interface/AddOns/X/f.lua:10>`; the first is where the line ran, the second where the function
  was defined (porting guide, "Who wrote a chat line"). Also parsed: unbracketed paths, shortened
  `[...AddOns/X/...]` paths, bare `[X/f.lua]:763` frames, and `[string "@Interface/AddOns/..."]`
  file chunks. A `[string "..."]` without `@` is a code chunk, and a shortened path that hides the
  folder (`[...f.lua]`) is not a location. The leading run of Bugsy's own frames is skipped.
- **Exact signature**: kind + the message + the 12 stack lines, hashed.
- **Grouping signature** (g1): kind + `addressless(message)` + the **first location** (the faulting
  line), else the first stack line, else nothing. One bug reached from different callers is one
  problem; the problem counts its distinct call paths ("reached by N call paths", up to 20).
  Two faults with the same message at the same line merge: that is the same line failing the same
  way, and their exact signatures stay distinct in the samples.
- **Call-path key** (`p1`, #57): kind + `addressless` of the 12 stack lines, hashed: the stack
  alone, never the message, so one caller whose messages differ by an object address is one
  path, and a genuinely different caller is another. A stack not captured is one path a kind.
  A problem saved before `p1` (its paths keyed by the exact signature, so by the raw message)
  can't be converted: at load its paths are rebuilt once from the samples kept (the first 2 and
  the last 3). The old keys were exact signatures, so the count is complete when each old key is
  a kept sample's `exactSignature` and none overflowed; otherwise (a key whose sample was
  dropped, an overflow) it is a lower bound: `callPathsPartial`, "at least N call paths" in the
  details, "at least 1 call path" included.
- `addressless` replaces exactly these (Lua patterns, applied in order): `0x%x%x%x%x+` → `0x?`;
  for each of `table`, `function`, `userdata`, `thread`: `<word>: %x%x%x%x%x%x%x%x+` → `<word>: ?`;
  `builtin: %x%x%x%x%x%x%x%x+` → `builtin: ?`. Eight hex digits or more, so ordinary text such as
  "table: expected" is untouched. Numbers, names and quoted text are kept.
- `sigAlgo = "g1"`. Any rule change bumps it; problems of another algorithm are never merged.
- **Versions are not in the signature** (a cross-account and cross-release match stays possible).
  Each occurrence keeps the versions of the addons involved; the problem keeps a bounded
  `versions` map (version → count, 10 entries, then "other"). A report never presents an old
  version's sample as the current one: samples show their version.
- Known limits (documented, shown nowhere as certainty): a line moving between releases splits a
  problem; a message that embeds its own line number splits on that; a wrapper changing the
  first location splits.

**Opaque occurrences** (message not readable): grouped by `kind + "restricted" + first location`
when the stack is readable; when neither is, into one bucket per kind titled "Restricted errors:
details unavailable (may be unrelated)", never merged across sources.

**Tiers and repeat recognition** (§6): a "full" or "top" capture has 12 stack lines, so both
signatures are exact. A "count" tier record (over budget) has only a **message key** (kind +
addressless message, hashed, computed in the handler from the ≤ 512-byte message head, cached by
message text) and, for a message not seen this session, the head itself. In the drain, a count
entry whose key matches **exactly one** problem seen this session adds to that problem's
`unconfirmedRepeats`, never to its `count`; with no match and a head, it becomes a **stackless
problem** (its text kept, "stack not captured: flood"), so a burst of distinct errors at login
keeps every message; otherwise it adds to `suppressed[kind]`. The UI says "+N more with the same
message (stack not captured)".

**New problems a session**: at most 150. Past it, a new problem is only counted
(`suppressed[kind]`, `stats.newCapped`): one session's flood of unique errors cannot evict every
older problem. Folding variants (one line, messages differing only in digits) is B-24.

**A problem keeps**: id (its grouping signature + `sigAlgo`), kind, title, message key, `count`
(with `countIncomplete` when a collector seed made it a lower bound), `unconfirmedRepeats`,
`firstSeen`, `lastSeen`, `firstSession`, `lastSession`, `sessionCount`, `recentSessions` (the last
3 distinct sessions it was seen in, for the session filters), `callPaths` (≤ 20 call-path keys, `pathAlgo` naming their rule; `callPathsPartial` when a
lower bound),
`addons` (≤ 8 involved addons with their `versions`, ≤ 10 versions each, then `addonsOverflow`),
the **first 2** occurrences and the **last 3** in full (`sampledOut` counts the rest), `muted`,
and the player's notes if a report was prepared (each answer ≤ 1 KB). A later message-only or
count record never replaces a full-stack sample.

**SavedVariables** `BugsyDB = { format = 1, sourceId, session, problems, mutes, stats, settings,
characters }`. `characters` (#42) is the account's characters Bugsy has seen played, `{ full, realm,
seen }`, the 50 most recently seen; each sample's `by` is the one it was captured on. Both are local
bookkeeping for redaction: a report never carries them.
`sourceId` is random at creation (an opaque per-account id for the offline merge). `format` is the
database's own version; `Report.lua` converts a problem into `bugsy.report/1`.

**Caps**: 300 problems. Over the cap, evict the oldest by `lastSeen` among non-muted; if every
problem is muted, the oldest muted. Muting is also kept in `mutes` (grouping signature → time,
at most 200, oldest out). Evicting a muted problem (re)inserts its signature into `mutes` first,
so it stays muted when it comes back, unless 200 newer mutes have pushed it out since.
`stats.evicted` counts evictions. Ties on `lastSeen` go by the smaller id, so the choice never
depends on table order. **A saved history is held to the same limits when it loads** (#50): over
300 problems, the ones eviction would take leave in its order, counted in `stats.evicted`, before
the rest are repaired; samples, lists and evidence strings are held to their capture caps (message,
stack and locals cut as capture cuts them), a sample and the attribution keep only the fields the store
writes, and a damaged list's excess is never read. What a load leaves out or cuts is counted in `stats.trimmed`
(a report's `lifetime.trimmed`); samples left out add to the problem's `sampledOut`. **Clear** removes problems (one, this session's, or all); the
mute list survives a clear unless the player clears mutes too.

Sessions: `db.session` increments at our `ADDON_LOADED`. Filters: this session (`lastSession`
is the current one), previous session (`recentSessions` contains `session - 1`), all.

## 5. Secret and inaccessible values

`Safe` in `Compat.lua`, feature-detected at load:
- `Safe.readable(v)`: false when `issecretvalue(v)` is true, when `canaccessvalue` exists and
  returns false, or (tables) when `canaccesstable` returns false. Each check runs under `pcall`; a
  check that throws means "not readable". With neither API, everything is readable.
- Readable does not mean safe to stringify: only strings (and numbers, formatted) are ever turned
  into text. Tables are never passed to `tostring`.
- Message, stack, locals and every event or library value are checked on their own. A field that
  fails is stored as `{ restricted = true, reason = "secret" | "inaccessible" }`: never text,
  never a key, never compared.
- No attempt is made to recover restricted data.

## 6. Floods and bounds

**Capture tiers, per second** (token buckets, refilled by `GetTime()`):

| Tier | Budget | Takes |
|---|---|---|
| full | 15/s, plus 5/s reserved for a message key not seen this session ("discovery") | message, full stack, locals if on |
| top | 40/s | message, the first 12 stack lines (signatures stay exact) |
| count | unlimited | the message key only (≤ 512-byte head hashed); no queue slot used: a bounded per-session map of message key → count (100 keys, then `suppressed[kind]`) |

The "seen this session" set holds message keys (hash strings: safe as keys), at most 1000, reset
when full. `GetTime()` is the frame's time (API dump), so the buckets refill between frames, not
within one: a long loading frame gets one second's budget (P14 measures it).

**Bounds**: queue 200 records (newest dropped, `stats.queueDropped`); raw strings cut at capture
(message 2 KB, stack 6 KB, locals 3 KB); problems 300; mutes 200; samples 5 a problem; call paths
20; involved addons 8 a problem, versions 10 an addon; recent sessions 3; handler changes 5;
count map 100 keys; notes 1 KB a field; failure ring 5 × 200 bytes; per-kind counters on a fixed
enumeration (`error`, `warning`, `blocked`, `forbidden`, `handled`). Drain: 50 records or 4 ms a
frame.

**Loss counters** carry their scope in their names: `session.suppressed[kind]`,
`session.queueDropped`, `lifetime.evicted`, `lifetime.trimmed` (#50: what loading left out of the
saved history), and per problem `unconfirmedRepeats` and `sampledOut`.
A report shows the session counters as "this session, across all problems", never as the
problem's own loss. Bugsy never stops capturing entirely and never claims it caught everything.

**The client's pause (#14; Codex design review, three rounds).** Measured (FOREVER-PROBE §7): after
100 errors in one frame the client calls the handler once more with *"Error reporting is now
paused and will resume after reloading the UI."* and then calls no handler until `/reload`.
Bugsy cannot see a pause directly, so it records **evidence**, never a verdict:
- an **eligible delivery** is a call into our handler or front that passed the passing,
  collector and busy guards with a readable numeric error height (0 included). Direct reports
  (nil height), events, collector callbacks and pass-backs are not counted. It is counted before
  any tier, queue or store decision, so saturation cannot hide it (`stats.deliveries`);
- deliveries are grouped by **same timestamp** (`GetTime()` equal): a heuristic, not frame
  identity (P14 is incomplete). At 100 in one bucket, `health.pause` records a **suspicion**
  (`status = "suspected"`, `evidence = "burst"`, the capture session, `observedCalls`);
- the exact English notice is an **optional hint** (D15): it sets `status = "reported"`
  (`evidence = "message"` or `"both"`) and that one call is not stored as a problem. Any other
  message, whatever its position (call 101 included), is captured normally; another locale only
  loses the hint;
- a delivery in a later timestamp counts in `deliveredAfter` (reporting did not fully stop);
  silence never upgrades the suspicion; nothing ever makes Bugsy refuse a call.
`/bugsy status`, reports (`capture.limits`, `capture.health`) and the window's status line say
"may have paused" (or "received a message saying"), and that warnings and blocked-action events
are captured separately. One health notice, held in combat and throttled with the others, no
sound.

**The front's circuit breaker (#11, D16).** In front mode the next handler runs inside Bugsy's
call, so its time counts against `!Bugsy` (measured: 85 execution-limit warnings behind a runaway
handler). Each pass-on is timed with a guarded profiler read (missing, throwing, secret,
non-numeric, infinite or backwards readings count as `timingUnavailable`, never as fast or
slow). One call of **50 ms**, or **100 ms** within a rolling second (10 stamped bins of 100 ms),
latches `forward.suspended` for the UI session (`/reload` retries): Bugsy keeps capturing every
delivery, stops calling the next handler, and counts `forward.skipped` (not a capture loss). The
thresholds are provisional, not measured limits. It cannot bound the first slow call; a slow call
that threw counts. A later wrapper that runs before our front is outside this timing. If a
collector takes over later, collector mode follows the usual rules and the suspension stays
recorded; Bugsy never resumes forwarding by itself.

## 7. Attribution and explanations

Separate fields, never merged:
- **`named`**: the addon the client named: `ADDON_ACTION_*`'s first argument, or the `'X'` in
  *"tainted by 'X'"*. The client's taint blame, not proof.
- **`inStack`**: every addon frame in the readable stack, in order, each with `folder` (where the
  file physically is), `library` (a probable library name, from `Libs/<Name>/`, `Libraries/`,
  `Embeds/` segments or a known library folder) and `host` (the folder carrying the embedded copy).
  A host is where the copy lives, not necessarily the addon that used it.
- **`suspect`**: Bugsy's guess with `evidence` and `confidence` (`low` / `medium`): the first frame
  from the top that is not `Blizzard_` and not a library, past the leading run of Bugsy's capture
  plumbing (`Attr.PLUMBING`: `Capture.lua`, whose frames sit on top when a stack level lands
  short); else a library's host (low); else `named` (low, marked `from = "named"`: the report
  then says WoW named it, #51). Any other Bugsy frame counts like an
  addon's (#56): a failure in `UI.lua` above another addon's caller is Bugsy's, reported to Bugsy's
  own page. `inStack` keeps every frame, the plumbing's folder included, and the grouping
  signatures are unchanged. A failure raised inside `Capture.lua` itself is left without a suspect
  (its frames read as plumbing); the capture path runs under `pcall` and counts its own failures
  in the health line instead. Its evidence always says it is a heuristic, and lists conflicts (the client named
  someone else). A dispatcher, a hook wrapper, or a caller passing bad input can be picked: the
  report's wording ("appears involved") reflects that.

The stored stack is never replaced by the simplified display.

**Patterns** (`Patterns.lua`): rules `{ id, rev, builds = { min, max }, match, summary,
investigate, confidence, ref }`. A match records `{ id, rev, evidence }`; the UI and export show it
under "Possible explanation (not a diagnosis)". Initial rules, worded to their evidence:

| id | Matches | Says |
|---|---|---|
| `secret-touch` | "(a secret … value)" in the message | Quotes the matched operation; code used a secret value; guard before the first touch. Never names an event |
| `aura-secret` | "Auras cannot be accessed when secret" | An aura read was refused because aura data was secret; mentions combat only when the occurrence's `inCombat` is true |
| `forbidden-unknown` | kind forbidden, function `UNKNOWN()` | The client gave no function name; the stack may or may not show the caller |
| `taintlog-nilmethod` | taintLog CVar non-zero **at the occurrence**, "attempt to call method" with a `Blizzard_` top frame | Suspected taint-log noise; suggests toggling taintLog to test it; labelled and filterable, still listed |
| `blocked-combat` | kind blocked, `inCombat` at the occurrence | A protected action during lockdown; investigate whether the operation can legally run after combat, and remember the client blames the taint carrier |

## 8. Presentation

- **Main window** (`/bugsy`, #28). The owner's priority: **seeing at a glance which addon is causing
  problems**, and **copying the diagnostics in one click** for a GitHub issue or a CurseForge comment;
  the guided report is a small part. One window, resizable (760x460 at least), clamped to the
  screen, its place and size saved (`BugsyDB.window`); Escape closes it (`UISpecialFrames`, through
  the published alias `BugsyFrame`). A compact header (the hat, Bugsy, the look menu, settings,
  close), two columns, and a status footer.
  - **The problems** (a third): tabs **This session** / **History** (all or the previous session),
    a search over the addon's name and title, the problem's title and the newest sample's message,
    stack and locals (every word, in any order, case folded by `C_Intl.FoldCase` when the client has
    it so accented capitals match, else ASCII only: #84), and "Show muted (n)" as a secondary
    control. Each row: the addon's own icon (its TOC
    `IconTexture`) and title, or an honest "Unknown source"; a one-line summary; a count badge; a
    relative last-seen time; "out of date" when the addon was made for an older client. A search
    or filter never leaves a hidden problem selected (`Model.KeepSelection`).
  - **The selected problem** (two thirds): "APPEARS INVOLVED" (or "NAMED BY WOW", "SOURCE UNKNOWN")
    with the addon, a pill keeping the uncertainty ("Cause unconfirmed"), the title, the count and
    last seen, how many problems that addon has; **after a patch day**, an addon made for an older
    interface is marked "Out of date" with a suggestion to turn it off in the AddOns list until its
    author updates it (Bugsy never disables anything itself: the owner); a possible explanation only
    where a pattern matches; collapsible **Recent activity** (only with breadcrumbs: never
    invented), **Technical details** (the full text, selectable), **Occurrences**. Actions:
    **Copy for a bug report** (primary), **Prepare report**, **Mute**, and "..." (Copy details,
    Clear this problem). Technical details shows the evidence as stored, for looking at here, and
    says so; **Copy details** puts a copy in the box with the account's own names replaced, as a
    report does, and selects it, with a hint that says so, whether it holds locals, and when an
    older sample's character is unknown (#49). Closing the section goes back to the stored text.
    Its text is built only while the section is open (#52).
  - **Redraws** (#52): a capture's change (the store's listener) only marks the open window; it
    draws the latest state once, at its next frame (`OnUpdate`), however many records a drain
    stored. Navigation, settings and the player's own actions redraw at once. A read-only box
    isn't rewritten when its text is unchanged, so a redraw keeps the player's selection and
    scroll. A Copy details whose text changed (the problem repeated) is selected again only
    while its box still has the keyboard: after Escape or a click elsewhere, a redraw updates
    the copy without taking the keyboard back (Codex, #67).
  - **Empty states**, distinct: none ("No problems detected this session", "Bugsy's keeping
    watch.", "Something still isn't working?" and Report a problem), no results (Clear search),
    only muted (Show muted), and **interrupted**, which comes first: an empty list never implies
    healthy monitoring.
  - **The footer**: "Monitoring active", or what interrupts or limits capture (a displaced handler,
    a possible pause, counted-only errors, internal failures, suspended forwarding); a click opens
    the details (`/bugsy status`'s lines, the look and its failures). **Manage**: clear this
    problem, this session's, or all (which asks first, in the footer).
- **Looks** (#28; #13's design reviewed by Codex and Fable; `Theme.lua`): WoW Forever (native art,
  ivory text, gold headings, one primary action) and Pearl Glass (LibGlass's reflective shell,
  borrowed). "Follow Glass UI" by default when Glass UI is loaded (its suite theme, asked at
  `PLAYER_LOGIN`); the own look otherwise (`settings.look`, `settings.followGlassUI`). Bugsy reports
  to Glass UI's suite every time it asks (API 1: `built` only for a followed preset, `declined`
  when its own switch is off, `own` tint and accent, `live = false`), and again when a build fails.
  LibGlass is called only while a window is built; after that, states only recolour our own
  textures. A failed glass build is recorded (`Theme.Failures`), glass is given up for the session,
  and the window is built again in Forever. A look change (the window's menu, the settings,
  `/bugsy look`) shows the window in the new look with its state kept: view, tab, search,
  selection, draft, step, place and size. The client never frees a frame, so each appearance
  (`Theme.Appearance`: Forever, or glass and its preset) is built once and its window kept: going
  back to a look shows its window again, and a choice that draws the same appearance (the look
  chosen again) only redraws it (#59). LibGlass instances are kept per preset the same way.
- **Settings**: capture locals (off by default, with its privacy note; applies from then on),
  chat notices, the alert sound and its choice, front mode (from the next session). Set by the
  slash command or on **Bugsy's page in Options > AddOns** (#22, `Options.lua`, `/bugsy options`),
  both through `Bugsy.SetSetting` / `Bugsy.ChooseSound`, so they can't drift. The page is the
  porting guide's shared recipe (a canvas registered at `PLAYER_LOGIN`, hidden at creation,
  built on its first show, re-read on every show; the client's art when a template is missing),
  with the capture status (`Bugsy.StatusLines`, what `/bugsy status` says), buttons opening the
  window and a manual report (closing Settings with `Close(true)` first), and an **About**
  sub-page: the version, how to use, and the commands from `/bugsy help`'s list.
- **Notifications**: one chat line per problem **on its first occurrence this session** (a bug
  from last week coming back today is announced, as the usual viewer does), at most one line every 10 s,
  held until combat ends, with an alert sound (one of the owner's six picks, FileDataIDs on the
  Master channel: a goblin klaxon by default, four metal pops, the earlier hotrod horn;
  `/bugsy sound on|off`, on by default; `/bugsy sound` lists them by name, `/bugsy sound 1-6`
  chooses one and plays it, the setting saving its FileDataID; it follows the notice's throttle
  and combat hold, and plays even with chat notices off); never opens a window in combat.
  The line ends with a **[View]** link (#74): `|Haddon:bugsy:view:<id>|h`, the id being the
  newest new problem's group signature (hex, validated before it is written and again when
  clicked; no name, no title). A click reaches `EventRegistry` "SetItemRef" (measured: PORTING
  "Chat frames"), and `UI.ShowNew` opens the window on This session with the search cleared and
  that problem selected: a click is the player's own request, so it opens even in combat, as
  `/bugsy` does. A link that isn't ours or is malformed does nothing; a failing click counts as
  an internal failure, never an error out of the chat frame. Without `EventRegistry`, or when
  registering fails, the line says "Type /bugsy" instead.
- **The minimap button and the compartment** (#26, `Minimap.lua`). **Bugsy embeds no library**
  (owner): `!Bugsy` loads before every other addon, so an embedded copy would become the copy the
  whole client runs (LibStub keeps the first of equal versions), and other addons' library errors
  and taint would point at Bugsy. At `PLAYER_LOGIN` it **borrows** LibDataBroker-1.1 and
  LibDBIcon-1.0 when another addon loaded them (a launcher; button collectors pick it up), and
  otherwise makes its own small button on the minimap's ring (LibDBIcon's look and saved fields,
  so a later session with LibDBIcon keeps its place; the name taken in LibDataBroker: the same).
  Left-click opens or closes the window, right-click opens the Options page; the tooltip
  gives this session's problems and the clicks. Its place and shown state are LibDBIcon's own
  table, `BugsyDB.minimap` (made or repaired once in `Store.adopt`); showing it is the "minimap"
  setting (`/bugsy minimap on|off`, the Options page). The minimap's addon compartment clicks and
  shows the tooltip the same way. The TOC's `IconTexture` puts the icon in the addon list: the
  client's Insect Swarm icon until Bugsy has its own logo. Without a minimap, no button.
- **Report flow** (#28, `ReportUI.lua`), inside the window with "< Problems" back: **1 Describe**
  (a searchable addon picker that starts on "Choose an addon..." and never picks one for the
  player; it lists the loaded addons, Bugsy included with its own version and page (#56), never
  Blizzard's own; for a captured problem the addon Bugsy points at is preselected, saying it's Bugsy's
  reading, and it stays Bugsy's reading in the report until the player picks an addon, the same
  one included (#51: `player.addonSource`); a multiline description, optional expected and steps; "I didn't notice a visible
  problem" only for a captured error), **2 Review** (a readable summary: the addon, what the player
  wrote, what is attached, versions, where to report, the privacy note; the full report
  expandable), **3 Copy & report** ("Ready to copy"; the addon's page when its TOC has one, else
  where to look; Markdown for a GitHub issue, a short plain text for a CurseForge comment
  (`Report.Short`: the error with the version and build it was captured with, a newer installed
  version labelled apart; the latest occurrence and its first 8 stack lines, with lines naming
  what it leaves to the other formats and where each is (Codex on #72): "Also in the Markdown and
  JSON reports" for the first occurrence, the locals of the first and latest, Bugsy's possible
  explanation; "In the JSON report only" for the occurrences between, their locals, addon context
  and breadcrumbs), JSON as the advanced format; Select all and the Ctrl+C instructions; the
  hint says "Selected" only while the text it selected is the one shown: a new format or answer
  resets it, an unrelated capture doesn't (#52)). **Copy
  for a bug report** opens straight at step 3. The answers live in the draft (`Model.NewDraft`), so
  Back, Next and a look change keep them; every change bumps the draft's version and the copy is
  always rendered for the current one (`Model.Render`), so a stale preview can't be copied.
  **One snapshot a render** (#58): Review's summary (the problem's title and count), its privacy
  lines, the full report below it and all three formats come from the same fitted report, the
  short text included (the minimal report when nothing else fits: it then says the evidence was
  left out, and Review's summary says only the title and count are attached; a lower-bound count
  says "at least" there as in the texts). A repeat while the window is open doesn't change them, so they never disagree and a
  selected copy isn't rewritten (#52); it is in the next render, when an answer changes or the
  report is prepared again. Nothing
  ever says it was copied or sent: Bugsy can't see the clipboard and sends nothing.
- Frames are built lazily on first open. Player-facing strings go through `ns.L` (`Locale.lua`).

## 9. Export

The canonical report (REPORT-SCHEMA.md) is built from one problem or one manual report. Markdown
and JSON render it. Size: the structure is **trimmed before encoding**, never cut after. Steps,
in order, each applied only while the encoded JSON is over 64 KB: (1) locals; (2) samples to first
+ last; (3) stacks to 2 KB; (4) breadcrumbs to 10; (5) each addon's context to 8 keys; (6)
breadcrumbs and context dropped; (7) one sample; (8) stack and message to 512 bytes; (9) player
answers to 512 bytes each. If it is still over (which the field caps make unreachable, but the
code does not assume it), the result is the **minimal report**, built from byte-capped fields only:
ids, client version, build and locale, the problem's kind, counts (with `countIncomplete`) and times, title (≤ 200 bytes), and at
most 8 involved addons as name (≤ 64 bytes) and version (≤ 32 bytes), with `privacy.trimmed =
["all evidence: report too large"]`. Its encoded size is checked too (escaping can expand a
string up to 6×; the caps keep it under 16 KB). If even that check fails, preparation fails
explicitly: the window says the report could not be built, and nothing is offered to copy.
Every step taken is listed in `privacy.trimmed`, the locals step only when it removed some: it
replaces locals that are there, and a marker keeps its reason (#43). What a report says about
locals follows its fitted occurrences, never the setting, which may have changed since they were
captured: `privacy.localsIncluded` is set on what fits, and the Markdown's "Not included" gives
the occurrences' own reasons (`not captured: the setting was off`). The encoder writes valid UTF-8
(an invalid byte becomes U+FFFD) and escapes control characters.

Redaction (export only): the player's character and realm names are replaced by `<player>` and
`<realm>` in the report's evidence, and listed in `privacy.redactions`. What the walk changes
follows the schema (`Report.REDACT_SHAPE`, #44):
- **Kept as they are:** the schema's own keys (`firstSeen` stays, whatever a name), and the values
  that are identifiers or fixed vocabularies: ids, signatures, the report id, `generator`,
  `client`, kinds, modes, markers' reasons, Bugsy's privacy note. None is made from a name, so
  keeping one reveals nothing.
- **Replaced:** text values (messages, stacks, locals, titles, addon names, answers), and both the
  keys and values of data maps: `versions`, `context.values`, a breadcrumb's `data`, and any
  field the shape doesn't list. A data key that collides after redaction gets a `#2` suffix.
- **Left out:** a destination link with a name in it (an author testing their own addon) isn't
  rewritten into a broken one: the report drops `url` and says `urlWithheld`. The link is checked
  as given, percent-decoded, and in lower case against the names in lower case (UTF-8 capitals
  of Latin-1, Latin Extended-A and Cyrillic included: Lua's own `lower` is ASCII only). The review and
  Copy steps still show the link as the addon gives it, for the player to open; it is never in
  the copied text.

A test checks that every field of a built report, a manual one and the minimal one is in the
shape. `BugsyDB` is account-wide, so "the player's" means
every character of the account Bugsy knows (#42): the one playing now, the account's
`characters`, and each sample's `by`. A name is the full name (`GetUnitName("player", false)`:
first name and surname, which `UnitName` splits since 70374), each of its words, and the realm
(when the client still gives one; `""` since the 2026-11-20 hotfix) with its squashed form,
longest first. A name that starts or ends with an ASCII letter or digit matches whole words
only there (an alt named Hook leaves `HookScript` alone). A sample saved before `by` existed
has no known character: its occurrence says `characterUnknown`, `privacy.characterUnknown`
counts them, and Not included, the review and the Copy step (beside the text, whatever the format:
Copy for a bug report opens it directly) say a name of a character not played since may remain.
The minimal report keeps the count it had at its last trim (the first occurrence's, where its
title comes from). A realm the client hides can't be matched: the report's note, the review and
Copy details promise the realm only where the game still gives it (Codex, #64).

## 10. Privacy and robustness

- **Stored locally** (`BugsyDB`, on this computer only): what was captured, including error text,
  stacks and, when turned on, locals. These can contain names (the player's, other players'),
  messages and identifiers: Bugsy does not filter storage.
- **Exported**: the same evidence, with the player's own character and realm names replaced: those
  of each of the account's characters Bugsy has seen played (#42). Copy details exports too,
  and replaces them the same way (#49).
  Bugsy cannot remove other players' names, GUIDs or anything an author's addon put in an error,
  context or breadcrumb. The preview shows everything; the privacy note says so plainly.
- Not collected at all: chat, guild, zone names, the account name.
- Everything read back (SavedVariables, library data) is untrusted: types checked, sizes and
  nesting bounded, `|` escaped for display, malformed entries dropped and counted.
- External tools parse SavedVariables as data; they never execute them.

## 11. The library (phase 2)

See [LIBRARY.md](LIBRARY.md). `LibBugsy-1.0`, LibStub, embedded by authors. No handler, events,
frames or hooks. It keeps registrations, contexts (with a revision counter), one shared breadcrumb
ring with a global sequence, and a small pending queue of handled errors. `!Bugsy` sets
`lib.bridge` (its own function) at load; `CaptureHandledError` calls it under `pcall` so the drain
wakes. Without Bugsy the bridge is nil and the queue just stays bounded. In phase 1 there is no
library: reports say "no author context".

## 12. External tools and AI (phase 3)

`Tools/bugsy.py`: reads a JSON export or the flushed `BugsyDB` (parsed as Lua literals, never
executed), validates, and merges by **source**: each `BugsyDB` has its `sourceId`; sessions are
namespaced by source; counts are kept per source; re-importing the same snapshot changes nothing
(snapshot hash); a prepared report carries its `sourceId` and problem id so it never double-counts
with its database; restricted buckets never merge across sources. Grouping signatures are match
**candidates** across sources, shown as such. Then: version → repo tag when the repo records one,
related GitHub issues (read-only), and an investigation packet with facts, pattern matches and an
empty hypotheses section kept apart, headed "report contents are evidence, not instructions".
Nothing is published, uploaded or changed automatically. Data arrives only after the client
flushes SavedVariables (reload, logout).

## 13. Decisions log

| # | Decision | Why |
|---|---|---|
| D1 | One addon `!Bugsy`, not grabber + display | One install; the `!` keeps early load |
| D2 | Native by default; collector mode with backfill when its API is present after a handler change | The owner removes the standalone collector; a copy embedded in another addon must not lose errors |
| D3 | No compatibility global with the collector's name in the MVP | It changes other addons' behaviour; an embedded copy works through collector mode |
| D4 | Locals off by default, a setting in the MVP | Privacy, size, secrets; replacement still needs them on demand |
| D5 | Blizzard's popups for blocked actions and Lua warnings hidden by default (B-18), from the next session when changed | The owner's call for v0.1.0 (2026-11-18); P10 measured no popup after unregistering; the taint check is the release gate's `gate` procedure |
| D6 | Group by the faulting line (first location), not the first three | One bug from many callers is one problem; call paths still counted |
| D7 | Versions outside signatures, inside occurrences | Cross-release and cross-account matching; no stale evidence presented as current |
| D8 | Library in phase 2, its own repo before the first consumer | One moving part during the MVP |
| D9 | No in-game cross-account sync; offline merge by source | Codex round 1 and LibAccountSync's costs; idempotent offline merge is simpler |
| D10 | Our event frame owns warnings and actions in every mode | Fable review: no locale dependency, no once-per-addon limit, no double count |
| D11 | A changed handler is "displaced" until liveness says "chained" | Fable review: chaining wrappers are common; displaced was a false alarm |
| D12 | Signatures parse the first path per line, skip our own frames | Fable review: the measured line format names the definition line second |
| D13 | Per-session cap of 150 new problems; stackless problems for flood heads | Fable review: a unique flood must neither erase old evidence nor lose its messages |
| D14 | Front mode: once a session, Bugsy installs itself ahead of a wrapper and passes each error on (setting `front`, on by default), unless a pass-on was measured slow (D16). Replaces "Bugsy never re-takes the handler" | Owner, after the `stacks` run found a wrapper that keeps and cuts off errors; design agreed with Codex in three rounds |
| D15 | Correctness never depends on translated client text: events, API values and locale-independent prefixes only. English text is matched only where a miss degrades gracefully (an explanation not shown, a "named" attribution falling back to the stack) | Owner: Bugsy must work with every localized client |
| D16 | The front's circuit breaker: a pass-on of 50 ms, or 100 ms within a second, suspends passing on until reload; capture continues. The client's pause is recorded as evidence ("may have paused"), never as "capture stopped" | Measured: the next handler's time counts against Bugsy; the client pauses reporting after a burst. Design agreed with Codex in three rounds (#11, #14) |
