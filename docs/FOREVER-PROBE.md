# What Bugsy relies on: verified, measured, and still open

Bugsy is built on how the Forever client hands errors to addons. Every claim here is one of three
kinds, and is labelled:

- **[source]** read in code: Blizzard's UI source (`C:\Projects\WoW\wow-ui-source`, branch `forever`,
  build **70938**), the API dump (`References\Forever\api\forever-api-1.60.1.70959.md`, the newest), or
  the reference addons (other error collectors and viewers, read for their behaviour only; no code
  copied).
- **[game]** measured in game, with the build.
- **[open]** an assumption that needs a probe (BugsyProbe, `/fp bugsy`) before anything depends on it.

The UI source clone is 70938 and the newest dump is 70959. The dump lines for the functions and
events below (`GetErrorCallstackHeight`, `GetCallstackHeight`, `debugstack`, `debuglocals`,
`seterrorhandler`, `issecretvalue`, `canaccessvalue`, `LUA_WARNING`, `ADDON_ACTION_BLOCKED`) are
identical in 70938 and 70959. That is checked again when the probe runs.

## 1. Blizzard's own handler

- **[source]** `Blizzard_ScriptErrors.lua` calls `seterrorhandler(HandleLuaError)` at its load. The
  handler gets the stack with `debugstack(GetCallstackHeight() - (GetErrorCallstackHeight() - 1))`,
  and locals with `debuglocals(level, true)` (functions and userdata skipped).
- **[source]** `AddLuaErrorHandler(fn)` asserts `issecure()`. Addons cannot join Blizzard's list of
  handlers. Blizzard's frame (`ScriptErrorsFrame`) registers through it. An addon that wants errors
  replaces the handler with `seterrorhandler`, as the common error collector does. This is a constraint on *how* to
  capture, not by itself an argument for replacing the handler: the provider decision (DESIGN §3)
  rests on the coexistence facts below too.
- **[source]** Blizzard logs the formatted message only when `canaccessvalue(formattedMessage)`.
  Tainted code can throw a message that is a secret value.
- **[source]** `ScriptErrorsFrameMixin:DisplayMessageInternal` turns off duplicate matching when
  the message key `issecretvalue`. Their comment: a secret key either throws in tainted code, or,
  from untainted code, leaves the `seen` table forbidden so no tainted code can report an error
  through it again. **Any table keyed by error text must check the key first.**
- **[source]** The secret API in the dump: `issecretvalue`, `issecrettable`, `canaccessvalue`,
  `canaccesstable`, `canaccessallvalues`, `canaccesssecrets`, `scrub`, `scrubsecretvalues`,
  `secretwrap`. All `[FrameScript]`. Also `C_StringUtil.EscapeDecimalNonPrintables`,
  `GetErrorCallstackHeight() -> optional number`, `GetCallstackHeight()`.
- **[source]** `ScriptErrorsFrame` registers `LUA_WARNING` itself.
- **[open]** Whether `issecretvalue` alone is the right test for "can I read this", or
  `canaccessvalue` is needed (they differ: a value can be non-secret yet inaccessible?). Probe P1.

## 2. The common error collector (what it does on Forever)

"The collector" below is the most widely used error-collecting addon; "its viewer" is the addon
that displays what it collects. Bugsy reads the collector's public API in collector mode
(`Capture.COLLECTOR`: its global and its per-error event).

- **[source]** TOC Interface includes `16001`; `LoadSavedVariablesFirst: 1`. Owner has run it on
  Forever since beta day one **[game, owner]**.
- **[source]** Secret handling exists: a secret message (after `tostring`) is **printed to chat and
  not stored**; a secret stack is replaced by `"debugstack() returned secrets."`, secret locals by
  `"debuglocals() returned secrets."`. Checks use `issecretvalue` only.
- **[source]** Stack depth: Blizzard's formula, and `debugstack(3)` when `GetErrorCallstackHeight()`
  is nil.
- **[source]** Grouping: exact message string, found by a linear scan from the newest of up to
  500 entries. Stack and locals of a repeat are refreshed only on a new
  session or after 120 s.
- **[source]** Flood: a token bucket of `10` errors a second. Past it, **every** error is dropped
  until the bucket refills, with a chat warning every 10 s. Nothing counts what was dropped.
- **[source]** Locals: `debuglocals(level)` (functions and userdata *included*), always captured,
  no size cap.
- **[source]** `ADDON_ACTION_BLOCKED` / `ADDON_ACTION_FORBIDDEN`: recorded **once per addon name per
  session** (later ones, other functions included, are dropped). It unregisters them from
  `UIParent` and `GameEvent` (Blizzard's "interface action failed" popup), and `LUA_WARNING` from
  `ScriptErrorsFrame`. `LUA_WARNING` is stored as a "simple" error, without a stack. Its copies of
  warnings and actions start with `LUA_WARNING: ` and `[ADDON_ACTION_` in every locale.
- **[source]** It then calls the real `seterrorhandler` with its own handler and replaces the global
  `seterrorhandler` with a no-op. **After the collector loads, nobody else can install a handler.**
- **[source]** Embedding: other addons may embed a copy of the collector. The copy runs unless the
  standalone collector is enabled, and bails if the collector's global exists (a read-only proxy).
  **At least one popular Forever addon embeds it**, so removing the standalone collector can leave
  that addon's copy taking the handler, later in the load than a `!`-named addon.
- **[source]** Public surface others use: a per-error `EventRegistry` event (`tableID`) and a
  display-registered one; `GetErrorByID`, `GetDB`, `GetSessionId`, `IsPaused`, `StoreError`,
  `Reset`, `GetChatLink`; a TOC metadata field for displays. Several addons among the references
  consume it.
- **[source]** Error object: `{ message, stack, locals, session, time, counter }`; `counter` grows
  across sessions.

## 3. Its viewer

- **[source]** A display only: everything comes from the collector. Shows one error at a time with
  Next/Previous, session tabs, a text filter, sound and an optional chat line. It escapes
  non-printables (`C_StringUtil.EscapeDecimalNonPrintables`) and colours the stack.
- **[source]** No grouping beyond the collector's, no attribution, no context, no report flow. It can
  send bugs to another player over addon comms (Bugsy does not: privacy, and not a support
  channel).

## 4. Other handlers in the wild

- **[source]** Ace3 (and many libraries) report errors they caught with `geterrorhandler()(err)`:
  AceAddon, AceGUI, AceConfigDialog, AceBucket, CallbackHandler. These reach the global handler
  **without a real Lua error in progress**, so `GetErrorCallstackHeight()` is likely nil there
  **[open, P2]**.
- **[source]** Some UI suites and large addons wrap the previous handler and call it after their
  own (Bugsy's "chained" mode); one has its own error handling and listens to the collector when
  present.

## 5. Facts from the porting guide that shape attribution and explanations

- **[game, 69913]** `ADDON_ACTION_BLOCKED` is blamed on whichever addon's taint the call path
  carries; the addon at fault may appear only in the stack.
- **[game, 69977]** `ADDON_ACTION_FORBIDDEN` from `TargetUnit(name, true)` arrives as
  `(addonName, "UNKNOWN()")`.
- **[game, 70450]** With `/console taintLog 1`, Blizzard code calls nil methods on methods addons
  hooked. Those errors come from the logging. Bugsy labels them as suspected noise; it never hides
  them.
- **[game]** Secret values throw when compared or truth-tested, with messages such as
  *"attempt to perform boolean test on field 'x' (a secret boolean value)"* and
  *"attempt to perform arithmetic on a secret number value (execution tainted by 'X')"*.
- **[game]** `C_UnitAuras.GetAuraDataByIndex` in combat raises *"Auras cannot be accessed when
  secret while tainted by '<addon>'"*.

## 6. Open questions for BugsyProbe

Each becomes a `Probe:Steps` procedure or command. None of Bugsy's behaviour that depends on one
ships as "verified" until it is measured.

| # | Question | Why it matters |
|---|---|---|
| P1 | For an error from tainted code that touched a secret: are the message, `debugstack()` and `debuglocals()` each accessible, secret, or inaccessible? Do `issecretvalue` and `canaccessvalue` agree? | Which fields Bugsy can keep; the opaque bucket |
| P2 | `GetErrorCallstackHeight()` for: a plain `error()`, a runtime error, `geterrorhandler()(msg)` called directly, an error inside `pcall`/`xpcall` with our handler, an error in a `C_Timer` callback and an `OnEvent` script | The stack level formula and its fallback |
| P3 | `LUA_WARNING` payloads and frequency over a normal session | Whether to keep them in the main list |
| P4 | `ADDON_ACTION_BLOCKED` / `FORBIDDEN` payloads for common calls (a protected frame `Hide` in combat, `TargetUnit`, `SetRaidTarget`); does `function` ever carry more than `UNKNOWN()`? | Attribution of blocked actions |
| P5 | Errors before our `ADDON_LOADED`: from an addon loaded before `!Bugsy`, from our own files, from a later addon's file scope. Is `LoadSavedVariablesFirst` honoured on Forever (our SV readable at file scope)? | Early capture |
| P6 | Combat lockdown: does running our handler, writing our tables and scheduling `C_Timer.After(0)` from it raise any blocked action or taint line? | The critical path must be clean |
| P7 | Coexistence: the standalone collector loaded; only an embedded copy; neither. Which handler wins, when, and does the collector's per-error event reach us in each case? | Provider switching |
| P8 | Flood: 1 000 identical errors in one frame, and 1 000 unique ones. Frame time, memory, what survives | Budgets |
| P9 | An error inside our own handler (forced): does the client recurse, swallow, or fall back to Blizzard? | The recursion guard |
| P10 | Does unregistering `ADDON_ACTION_*` from `UIParent`/`GameEvent` and `LUA_WARNING` from `ScriptErrorsFrame` taint anything on Forever? | Whether Bugsy suppresses Blizzard's popups as the collector does |
| P11 | `geterrorhandler()` identity: after we install, does it return our function, and can we tell when someone replaced it? | Detecting a takeover |
| P12 | Clipboard and EditBox: does Ctrl+C from a read-only multi-line EditBox give back `\|` sequences, tabs, UTF-8 and a 60 KB text exactly as set? How long does `SetText` take for 64 KB? | Export fidelity |
| P15 | Localization: on a non-English client, are the client-generated texts Bugsy matches translated? `(a secret ... value, while execution tainted by 'X')`, `tainted by 'X'`, `Auras cannot be accessed when secret`, `UNKNOWN ERROR`. Lua core messages and stack lines are expected to stay English. | Only explanations and the "named" attribution depend on them (D15); correctness must not |
| P16 | The session's end (#54): in what order do `PLAYER_LOGOUT`, `ADDONS_UNLOADING` and `PLAYER_LEAVING_WORLD` fire on a `/reload` and on a full exit, and does each one's write to SavedVariables survive? Are errors raised in the last frame, and from another addon's logout handler, kept? | Whether Bugsy's final drain runs late enough, and nothing queued at the end is lost. `shutdown` rev 2: PASS needs Bugsy's `lastExit` from this run with records or counts waiting at its first flush, and `PLAYER_LOGOUT` delivered to the probe; else INCONCLUSIVE. Stop, Back or Skip disarm the errors. **Answered** (71309, 2026-12-08, `shutdown` rev 2, PASS twice): `PLAYER_LEAVING_WORLD`, then `ADDONS_UNLOADING`, then `PLAYER_LOGOUT`, on a reload and on an exit; every write survived, see below |
| P17 | Look changes (#59): choosing the active look again, and alternating Forever and Pearl, in the client: does Bugsy create no frame after each look's first window, and does each look still draw fully? | The tests count `CreateFrame` against stubs; the client's own widgets (templates, scroll bars, LibGlass) are only seen in game. `looks` (rev 2) counts every `CreateFrame` while it changes the look itself through `/bugsy look` (10 same-look choices, 10 round trips), checks two windows in all, screenshots both looks and restores the player's look. **Answered** (71309, 2026-12-08, `looks` rev 2, PASS): no frame after each look's first window, both looks draw fully, see below |
| P18 | Search (#84): on a German or French client, does `C_Intl.FoldCase` fold accented capitals ("Ä", "É", "Ö") to their lower case, and ASCII as `:lower()` does? What does it do with invalid UTF-8, and how long does it take on 300 problems' text? | Bugsy calls it when present and falls back to `:lower()` when it throws or returns no string; the tests use a fake. Unmeasured: in the 71427 dump (`C_Intl.FoldCase(text:cstring) -> result:string`), behaviour not checked in game |

Added after Codex round 1:
- **P2** also measures the real structure: the handler body inside `pcall`, the level computed in
  the body, stack and locals checked separately; a library-style report site (`debugstack(2)` after
  a `pcall`); and the stack of an `ADDON_ACTION_*` / `LUA_WARNING` event handler.
- **P5/P6**: a `C_Timer.After(0)` scheduled during file loading: when does it run relative to
  `ADDON_LOADED`, is our saved table there yet, and what happens while records remain.
- **P7**: errors raised between an embedded copy's takeover and our next `ADDON_LOADED` (the
  backfill window), repeats while the collector's counter changes, duplicate warnings/actions during
  the switch. Each variant in a fresh `/reload`: the collector's no-op `seterrorhandler` makes
  restoring a handler in the same session impossible for code that did not keep the original
  setter (the probe). Bugsy never uses a cached setter: front mode (D14) calls the current one,
  so a collector's no-op setter simply makes the front attempt fail.
- **P8**: sustained floods across many frames, very large message strings, and (with Bugsy
  loaded) all-muted capacity and the quality of the first-2/last-3 samples.
- **P9**: a failure in the scheduling call and in the recovery path; `busy` resets and the next
  error is still captured.
- **P1**: also event arguments and library values, not only the diagnostic strings.

Added after the Fable review (2026-11-17):
- **P2** also raises an error through a chaining wrapper (`geterrorhandler()` captured, a wrapper
  installed that calls it) and inside an `OnEvent` script. The probe calls `debugstack` and
  `debuglocals` **directly**, as Bugsy does: through `pcall` every level would be one short.
- **P13**: the probe saves the first 12 lines of real stacks (`records[i].fixture`). They become
  the parser's test fixtures before g1 is frozen: a later `sigAlgo` bump orphans problems and mutes.
- **P14**: `GetTime()` inside one frame and during loading (each record's `time`): the token
  buckets refill by it.
- **P7** also covers a chaining wrapper, a handler replaced after login (seen at the next drain),
  and the standalone collector loading before `!Bugsy`. A non-English client is not measurable
  here; the design no longer depends on the collector's localised text.
- **Assumption made explicit**: a scheduled `C_Timer.After(0)` fires. Bugsy re-arms a flag older
  than a second anyway (watchdog), so a lost timer delays the drain, never stops it. A timer
  call that fails is not measured either (#60): its handling (the status line, the drain when the
  window opens) is covered by `test_health` only.
- **Not measured**: the collector's `EventRegistry` registration failing (#61). The retry and its
  status are covered by `test_collector` only.
- **Measured: `drainload`** (#46; rev 3, run #950, 1.60.1.71309, 2026-12-07, front mode, ~145 fps).
  With 120 problems stored and the History window open, 400 repeats in 5 bursts of 80 (under the
  client's pause at 100) fill the count map. The seed and the flood raise from one line, so the
  flood repeats the seeded problems (Codex, #67). Result:
  - `absorbed` true: still 120 problems, their occurrences grew by exactly 400, 292 of them
    through the count map (`viaCountMap`, credited to `unconfirmedRepeats`); none lost, no
    internal failure.
  - The longest frame was **19.6 ms** over 603 frames; at most 80 records waited, and none after
    135 frames (about a second). The owner saw no stutter or freeze.
  - A run with `absorbed` false, or `viaCountMap` 0, isn't an acceptance result.
- **`copyhold`** (#52). Rev 3 of `drainload` also asked about a report's copy while
  10 unrelated errors arrive, and was **inconclusive**: at 14 s the screenshot showed the Copy
  step's hint unselected, and Ctrl+C reached no text box, but the owner's last click was on the
  probe's panel, which had the keyboard. `copyhold` (its own procedure now) asks for Run first,
  then Select all in Bugsy as the last click, and the Ctrl+C test before any other click.
  - **`copyhold` rev 1 (run #952): inconclusive too.** No keyboard focus on a Bugsy box was
    logged at all from Run to 14 s, the hint was unselected at 14 s and Ctrl+C copied nothing.
    That can't tell "Select all wasn't clicked after Run" from "the probe didn't recognise the
    box". Bugsy itself logged nothing wrong, and no probe error.
  - **Rev 2 (run #955):** it found the copy and its hint, and its log settles rev 1: from Run to
    14 s there was no keyboard focus on the copy, no hint change and no rewrite. Select all
    wasn't clicked in that window, so nothing was selected to keep. A procedure that needs the
    owner to time a click there doesn't work.
  - **Rev 3** clicks Bugsy's own Select all itself (its `OnClick`, as a player's click) at 2 s,
    then raises the 10 errors from 4 s to 9 s, and records the state at 10 s, before its panel
    moves on (which takes the keyboard, P12), with a screenshot. Besides focus, rewrites and the
    hint, it logs every `SetCursorPosition`, `HighlightText`, `SetText` and `ClearFocus` on the
    copy, so anything that ends the selection shows. Checked against Bugsy's window in the test
    harness. Ctrl+C itself isn't asked again: a focused, highlighted box copies (P12).
- **Measured: `copyhold` rev 3** (#52; run #957, 1.60.1.71309, 2026-12-07). **Passes.** The
  probe's click on Select all at 2 s gave the copy the keyboard, highlighted it and set the hint
  to "Selected". The 10 errors from 4.5 s to 9 s were all stored (10 new problems), and none of
  them caused a rewrite, a `SetCursorPosition`, a `HighlightText`, a `ClearFocus` or a hint
  change. At 10 s the copy still had the keyboard and the "Selected" hint, and the screenshot
  shows it highlighted (the owner saw it too). The keyboard left at 15.2 s, after the
  measurement, when the procedure moved on.
- **Measured: `copyhold` rev 4** (#52, Codex on #67; run #959, 1.60.1.71309, 2026-12-07).
  **Passes.** The same run as rev 3, then the player's own Ctrl+C from the Copy step and a
  paste. After the probe's Select all at 2 s and the 10 errors (4.5 s to 9 s), the copy kept the
  keyboard and the "Selected" hint, with no rewrite or selection call. The owner's Ctrl+C at
  14.9 s reached the copy's `OnKeyDown` with the copy focused and the hint "Selected". Pasted
  into the probe's note, it gave `## Bugsy report BGY-8ef9e55d-a8f5`, the report's first line
  as recorded at the Ctrl+C, followed by the whole report (its line breaks lost only because the
  note box is single-line). The screenshot at 10 s shows the report highlighted.

Limits of what can be measured:
- A native handler cannot capture an error raised **before it was installed**. P5's
  earlier-addon case establishes that boundary; it cannot show retroactive capture.
- **P3** needs an observation period (a play session with the passive listener on); no warnings
  seen is inconclusive, not "never".

## 7. Measured

Results go here with the build, and addon-agnostic ones in
`References\Docs\PORTING-TBC-TO-FOREVER.md`.

### `stacks` (P2, P11, P13; P14 in part): build 70959, 2026-11-17

The probe's measuring handler, installed alone, calls `debugstack` directly, so level 1 is the
handler. `callH` = `GetCallstackHeight()`, `errH` = `GetErrorCallstackHeight()`, both read in the
handler; "site" = the level where the error's own line is.

| Raise path | callH | errH | Formula `callH - (errH - 1)` | Site | |
|---|---|---|---|---|---|
| `error()` in a function | 5 | 2 | 4 | 4 | exact |
| runtime error | 4 | 2 | 3 | 3 | exact |
| in `OnUpdate` | 3 | 1 | 3 | 3 | exact |
| through `securecallfunction` | 7 | 4 | 4 | 4 | exact |
| in `OnEvent` (fired from a key binding) | 6 | 3 | 4 | 4 | exact |
| through a chaining wrapper that **tail-calls** the next handler | 4 | 1 | 4 | 5 | one short: level 4 is `[C]: in function 'error'` |
| `geterrorhandler()(msg)` called directly | 3 | nil | — | 2 (the caller) | fallback |
| the handler as `xpcall`'s message handler | 6 | nil | — | 3 (2 is `[C]: in function 'error'`) | fallback |
| an error inside `pcall` | — | — | — | — | the handler is never called |

- **[game, 70959]** **P2: the formula holds** wherever `GetErrorCallstackHeight()` is a number.
  It is nil for a direct `geterrorhandler()(msg)` call (the library-report case) and for `xpcall`.
  `GetCallstackHeight` and `debugstack` both count C frames (`[C]: ?`, `[C]: in function 'error'`).
- **[game, 70959]** A tail-calling wrapper leaves a `[tail call]: ?` frame that `debugstack` counts
  and `GetCallstackHeight` does not, so the formula lands one level short, on the `'error'` C frame.
  Harmless for Bugsy: leading C frames are skipped before the signature, so the problem is the same
  as without the wrapper (test_fixtures). The spelling is `[tail call]`, not Lua 5.1's `(tail call)`.
- **`FALLBACK_LEVEL = 4` is confirmed.** Bugsy calls `debugstack` from its body, which runs as
  handler → `pcall` → body: two levels deeper than the probe's handler (the body, and `pcall`'s C
  frame). A direct call's caller is probe level 2, so Bugsy level 4. For `xpcall`, Bugsy level 4 is
  the `'error'` C frame and 5 the site; the C frame is skipped. The formula path shifts by the
  same two levels on both sides (`GetCallstackHeight` is read in the body too).
- **[game, 70959]** **P11:** a handler set with `seterrorhandler` is returned by
  `geterrorhandler()` and compares equal (`settable=true`), and restoring the previous one gives it
  back (`sameAfterRestore=true`). Bugsy's change detection by identity works.
- **[game, 70959]** **P13:** the frame lines are the measured shape
  (`[Interface/AddOns/X/f.lua]:158: in function <Interface/AddOns/X/f.lua:158>`), joined by `\n`.
  A key binding's chunk appears as `[CAMERAORSELECTORMOVE]:4: in function <[string
  "CAMERAORSELECTORMOVE"]:1>`, which is not a location. The six stacks are fixtures in
  `tests/test_fixtures.lua`.
- **P14, in part:** the ten experiments ran 0.1 s apart, so `GetTime()` advanced between records
  (37489.857 → 37490.669), as expected. Its behaviour *within* one frame (the token buckets'
  question) needs the `floods` procedure.
- No Blizzard error window or chat line appeared (owner).

**Found in the owner's setup:** at the start of the run Bugsy was already **displaced** with no
collector present. An installed addon wraps the error handler after Bugsy loads when no standalone
collector is running, then passes other errors on by a tail call. Read in its source, the wrapper
also: converts the message with `tostring` before passing it on; **keeps its own errors** (those
naming it, outside its libraries) and does not pass them on; and **stops passing anything on**
after about 1 000 errors that are not its own, more than 10 s after startup. So in this setup
Bugsy runs in chained mode, cannot see that addon's own errors, and goes blind after a flood. The
`floods` procedure would trigger that limit: run it with that addon disabled, or as a deliberate
measurement of the limit. **Owner decision (2026-11-17):** Bugsy puts itself in front of such a
wrapper and passes each error on (front mode, DESIGN §3, D14). Its in-game checks are the `front`
and `frontown` procedures (P7, P6).

### `secrets` (P1): build 70959, 2026-11-17

Three errors raised by tainted code (the probe) in combat, inside a player `UNIT_AURA` handler,
each reaching the probe's measuring handler alone. Blizzard showed nothing (owner).

| Experiment | Message | Stack | Locals |
|---|---|---|---|
| truth test on a field of the `UNIT_AURA` payload | readable: `...:233: attempt to perform boolean test on local 'x' (a secret boolean value, while execution tainted by 'BugsyProbe')` | readable | readable (828 bytes) |
| `error(payload)`, a table from the payload as the message | readable: the string `UNKNOWN ERROR` | readable | readable |
| `C_UnitAuras.GetAuraDataByIndex("player", 1)` | readable: `GetAuraDataByIndex(): Auras cannot be accessed when secret while tainted by 'BugsyProbe'` then a second line `Lua Taint: BugsyProbe` | readable | readable |

- **[game, 70959]** In all three, `issecretvalue` was false and `canaccessvalue` true for the
  message, the stack and the locals: they agree. **No secret message, stack or locals reached the
  handler** in these cases. The payload table itself was neither secret nor inaccessible; its
  field was a secret boolean.
- **[game, 70959]** The secret-boolean message has a new wording, `(a secret boolean value, while
  execution tainted by 'X')`. The `secret-touch` pattern and the "tainted by" attribution match it
  (test_fixtures).
- **[game, 70959]** An error whose value is a (payload) table arrives as the string `UNKNOWN
  ERROR`, not as the table: such errors group by their first location, one problem per place.
  Whether a plain, non-secret table also becomes `UNKNOWN ERROR` is not measured.
- **[game, 70959]** The aura error's second line, `Lua Taint: <addon>`, stays out of the title
  (the first line).
- **Still open (P1):** an error whose message *is* a secret (Blizzard's source guards for it)
  was not produced; Bugsy's markers for it remain defensive and unmeasured. Locals of code that
  touched combat data were readable here; whether `debuglocals` prints secret values inside them
  (and how) is not visible from the saved head.

### `combat` (P6): build 70959, 2026-11-17

- **[game, 70959]** An error raised by a timer in combat reached the probe's measuring handler
  (`InCombatLockdown()` true). The handler wrote its tables and scheduled a `C_Timer.After` from
  inside itself; that timer ran (1 of 1). No `ADDON_ACTION_BLOCKED` appeared afterwards (owner).
  So writing tables and scheduling the drain from the handler in combat is clean.
- **Not covered:** `taintLog` was off, so taint lines from the handler were not looked for. The
  front design's `frontown` procedure runs with `taintLog` on and covers that (and installing a
  handler in combat).

### Front mode: what the procedures check (P7, P6)

- `front` (the wrapper addon enabled, no collector, fresh reload): Bugsy is in front at the
  start; an ordinary error, one matching the wrapper's own-error filter (the word typed with
  `/fp bugsy keyword`), one with locals, and a direct report are each recorded, with the raise
  site as the first location; 1 100 errors past the wrapper's cutoff, then a marker still
  recorded (its tier noted).
- `frontown` (the wrapper addon disabled, `taintLog 1`, fresh reload): in combat, the probe
  installs its own chaining wrapper and Bugsy installs itself in front of it **in combat**; a
  real error and a direct report, with the probe's wrapper recording the error height, call
  height and stack it sees downstream (offsets documented from the result); a distinct report
  made by that wrapper while handling one is dropped (`passSuppressed` +1; the wrapper's
  normal pass-back counts as `passReturned`); a throwing wrapper is counted (`forwardFailed`) and the next error is
  still recorded; a later wrapper saving the front gets no second front and the error is recorded
  once. Afterwards the taint log (`Logs\taint.log`) is read for lines naming Bugsy or the probe.

### `front` and `frontown` (P7, P6): build 70959, 2026-11-17

Run on the front-mode branch before the `passReturned` split (`passSuppressed` then also counted
the wrapper's pass-backs). Both procedures: all checks passed.

**`front`** (the wrapper addon enabled, no collector, fresh reload):
- **[game, 70959]** Bugsy was in front at the start (`mode=front`, installed after the wrapper
  addon's load). An ordinary error, an error matching the wrapper's own-error filter, an error
  with locals (kept) and a direct report were each recorded once, `entry=front`, full tier, with
  the raise site as the first location (the direct report: its caller).
- **[game, 70959]** 1 100 identical errors over about 2 s: the wrapper passed **1 000** back
  (`passSuppressed` = 1 000 at the end, all pass-backs then) and stopped: its cutoff, measured.
  Bugsy kept capturing: 173 occurrences sampled at full or top tier, the rest counted, and a
  marker raised afterwards was recorded at full tier. That addon showed nothing (owner).

**`frontown`** (the wrapper addon disabled, `taintLog 1`, fresh reload, in combat):
- **[game, 70959]** Bugsy installed its front ahead of the probe's wrapper **in combat**, from
  the drain's check, within a second of the first error. No blocked action or "interface action
  failed" message (owner), and nothing was written to `Logs\taint.log` while `taintLog` was 1
  (Bugsy recorded the CVar as `"1"` with these errors; the file's last write predates the run).
- **[game, 70959]** **Downstream stack levels hold for real errors:** the probe's wrapper, called
  through the front, computed its level with Blizzard's formula and landed on the raise site
  (`callH` 6, `errH` 1, level 6; 4 before the front existed). The front and its `pcall` add two
  levels to both sides. For a **direct report** (no error height) a handler using a fixed level
  sees Bugsy's frames: `debugstack(2)` starts `[C]: ?`, then `!Bugsy/Capture.lua` (the front),
  then the caller: the documented offset.
- **[game, 70959]** A distinct report made by the wrapper while handling an error was not
  recorded and was counted. A wrapper that threw was counted (`forwardFailed` 1) and the next
  error was still recorded. A later wrapper saving the front: the error was recorded once,
  through the later wrapper, the front and the first wrapper; no second front; mode chained.
  Behind that later tail-calling wrapper the downstream stack started with `[C]: in function
  'error'` (the measured one-level shift).

### The `early` run hung the client (2026-11-17): a probe bug, and what it showed about front mode

- **Probe bug (fixed):** a record stored before `ADDON_LOADED` lives in the saved table already
  (`LoadSavedVariablesFirst`), and the probe's boot then appended that table to itself while
  iterating it: an endless loop (the client grew to about 7 GB and stopped responding). The
  arming flag was never saved as cleared, so every reload hung again.
- **[game, 70959] Front mode charges the next handler's time to Bugsy.** During that session Bugsy
  recorded **85** `LUA_WARNING`s `insecure scripts exceeded execution limit for addon !Bugsy`
  (location `!Bugsy/Capture.lua:-1`), and several `script ran too long` errors. The slow code was
  downstream: the wrapper addon passed each error to the probe's measuring handler, whose
  `table.remove(list, 1)` on the runaway table took seconds. Because the front calls the next
  handler from inside its own call, the client counted that time against `!Bugsy`. Open: what the
  client does to an addon past that limit (only a warning, or its scripts stop), and whether Bugsy
  should bound or stop passing on to a next handler that keeps exceeding it.

### `early` (P5): build 70959, 2026-11-17 (after the probe fix)

- **[game, 70959]** `LoadSavedVariablesFirst` is honoured: the addon's saved table is a table at
  file scope.
- **[game, 70959]** A handler installed at file scope is called for an error raised later in the
  same addon's file load.
- **[game, 70959]** A `C_Timer.After(0)` scheduled during file load runs **after** that addon's
  `ADDON_LOADED`. So Bugsy's drain, scheduled by an error before our `ADDON_LOADED`, finds the
  store attached.
- **[game, 70959]** **An error in a file's main chunk has `GetErrorCallstackHeight() == 0`**
  (`callH` 4): Blizzard's formula gives level 5, past the stack, and an **empty** stack. The
  chunk's line (`[...FileScope.lua]:19: in main chunk`) is at level 4, which height 1 gives.
  **Fixed in Bugsy:** a height below 1 counts as 1 (test_capture, a fixture in test_fixtures).
  Blizzard's own handler has the same formula, so its window likely shows an empty stack there.
- Not measured here: an error from an addon loading **before** `!Bugsy` (P5's boundary: such an
  error cannot be captured by a handler not yet installed).

### `throw`, `popups`, `copy`, `floods`, `coexist`: build 70959, 2026-11-17 (first runs)

- **[game, 70959] P9: a handler that throws** is neither re-entered nor silently swallowed: the
  client shows its error in Blizzard's own **Lua Warning** window (with Reload UI) and fires
  `LUA_WARNING`, which Bugsy's event frame recorded as a warning problem. The next error was
  captured normally. Bugsy's own handler never throws (everything under `pcall`), so this is the
  fallback that would show a Bugsy defect, not a path Bugsy relies on.
- **[game, 70959] P4, in part:** `TargetUnit(name, true)` from an addon raised
  `ADDON_ACTION_FORBIDDEN` with the function **named** (`TargetUnit()`), not `UNKNOWN()` as the
  porting guide recorded for 69977, and Blizzard's popup *"<addon> has been blocked from an
  action only available to the Blizzard UI"* with Disable / Ignore. The second half (does the popup
  come back once Blizzard's listeners are unregistered, P10) is inconclusive: the first popup was
  still open. The procedure (rev 2) now says to press Ignore first.
- **[game, 70959] P12, in part:** 64 575 bytes set in an edit box read back identical, in 0.8 ms.
  The Ctrl+C half failed for a reason in the probe, not the client: the box lost keyboard focus
  when the probe's step panel advanced, so Ctrl+C reached the game's key binding (the character
  window opened). The owner's GlassChat copy window (SetFocus + HighlightText on show, nothing
  stealing focus after) copies fine, and Bugsy's Copy details and report preview do the same.
  Rev 2 has a Select button clicked right before Ctrl+C, a paste box compared byte for byte, and
  a check of Bugsy's own Copy details.
- **P8, inconclusive:** the first procedure sent its floods to the probe's measuring handler, not
  Bugsy. Of 1 000 errors raised from timers in **one frame**, 101 reached that handler, and 0 of
  the next 1 000; the game did not freeze (owner). By contrast, the `front` run's 1 100 errors
  spread over 2 s all reached Bugsy (173 sampled, 927 counted). So the client may cap how many
  errors from one frame reach a handler. Rev 2 sends floods to Bugsy and compares one frame with
  spread, recording the longest frame. Lua memory was about 440 MB in that session (all addons):
  noted, not yet explained.
- **P7: not run.** Neither the standalone collector nor the addon that embeds a copy was enabled
  (the owner had disabled them), so Bugsy ran natively both times. Rev 3 checks the collector is
  loaded before it goes on.

### Reruns: `floods` rev 2, `coexist` rev 3, `popups` rev 2, `copy` rev 2: build 70959, 2026-11-17

- **[game, 70959] The client pauses error reporting after a burst.** 1 000 identical errors raised
  from timers in one frame: Bugsy received **100** (55 sampled, 45 counted), then the client called
  the handler once more with the message *"Error reporting is now paused and will resume after
  reloading the UI."* (a plain error message, with the 101st error's stack) and stopped calling
  any error handler. The next two floods (1 000 different errors in one frame, then 1 000 spread
  over 2 s) delivered **nothing**, until `/reload`. In the `front` run, 1 100 errors spread over
  2 s from a quiet start were all delivered: the pause is triggered by a burst (100 in one frame
  measured; the exact window is not). Consequences:
  - after such a burst Bugsy, like every other collector, is blind until a reload, and the only
    sign is that notice. Whether its text is translated is unknown (not in Blizzard's UI source:
    it comes from the client). P15.
  - Bugsy's per-burst budgets (15 full, 40 top) sit below the client's 100.
  - no freeze (owner); longest frame 27 ms during the first burst.
  Rev 3 reloads after each burst and records Bugsy's own memory. Lua memory for all addons stayed
  about 0.4-0.5 GB; Bugsy's own share is what rev 3 measures.
- **[game, 70959] P7 with the collector:** with the standalone collector, its viewer and the
  addon that embeds a copy all enabled, Bugsy started in **collector** mode (the collector's no-op
  setter: `settable=false`); an error was recorded through the collector (`entry=collector`, full
  tier, raise site as the location).
- **[game, 70959] P7, standalone collector disabled, the embedding addon enabled:** its embedded
  copy did **not** become a collector; that addon installed its own wrapper instead, and Bugsy went
  **front** (`entry=front`). So on this setup the "embedded copy" case is the wrapper case.
- **[game, 70959] P10:** after unregistering `ADDON_ACTION_FORBIDDEN`/`BLOCKED` from `UIParent`
  and `GameEvent`, a second forbidden call raised **no popup**. Taint from doing so: not observed
  (taintLog off in this run); B-18 still needs that check.
- **[game, 70959] P12, Bugsy's side:** Copy details then Ctrl+C copied Bugsy's text (pasted into
  the probe's note intact, line breaks aside: that note box is single-line). The probe's own
  byte comparison failed again for a probe reason (the step finished on Run, before the paste);
  rev 3 waits for the owner.

### `floods` rev 3 and `copy` rev 3: build 70959, 2026-11-17

**P8** (Bugsy in front of the wrapper addon; a reload before each burst):

| Flood | Bugsy received | Client pause | Longest frame | `!Bugsy` memory |
|---|---|---|---|---|
| 1 000 identical, one frame | 100 | yes, after 100 | 33 ms | 493 → 901 KB |
| 1 000 different, one frame | 100 | yes, after 100 | 38 ms | 512 → 1 157 KB |
| 1 000 different, over 4 s | 150 new problems, 850 counted | no | 40 ms | 1 069 → 5 809 KB |

- **[game, 70959]** The pause after 100 errors in one frame is repeatable; 1 000 errors over 4 s
  (about 250 a second) did not trigger it.
- **[game, 70959]** A spread unique flood is bounded by Bugsy's per-session cap (150 new problems,
  D13): the rest are counted, nothing older is evicted. No freeze in any run (owner).
- `GetAddOnMemoryUsage` includes garbage not yet collected, so these are upper bounds. Bugsy's
  share of the session's 0.4-0.5 GB of addon memory is small.

**P12** (the owner pasted into the step's note; it escapes `|` as `||` when shown):
- **[game, 70959]** The line with every `|` doubled (as Bugsy displays text) copies back to the
  **original** text exactly: `|` sequences, the colour code and UTF-8 (`é漢字`) intact.
- **[game, 70959]** The raw line copies what is **rendered**: the colour code became plain text
  "red" and `||` became `|`. So the doubling Bugsy does for display is required for a faithful copy.
- A tab came back as four spaces in the note; whether the clipboard or the note box converted it
  is not known.

### `pause` and `frontslow` (#14, #11): build 70959, 2026-11-17

**The pause** (each burst raised in one frame, a marker error 1 s later; Bugsy natively):

| Burst | Delivered to Bugsy | Marker | Bugsy's observation |
|---|---|---|---|
| 99 | 99 + marker | delivered | none |
| 99 again, 5 s later, same session | 99 + marker | delivered (rev 3: received; the first run's marker was dropped by the 150 new-problem cap, a probe flaw since fixed) | none |
| 100 (fresh reload) | 100 | **not delivered** | suspected, burst, 100 calls |
| 101 (fresh reload) | 100 (the 101st not delivered) | **not delivered** | suspected, burst, 100 calls |

- **[game, 70959]** The client pauses reporting **at the 100th error in one frame**: nothing after
  it is delivered, the next frame's marker included. Two bursts of 99 a few seconds apart do not
  trigger it: the count is per burst, not cumulative.
- **[game, 70959]** The notice *"Error reporting is now paused..."* was **not** sent with 100 or
  101 errors; it came with 1 000 (`floods`). So it cannot be relied on; the burst count is the
  signal, and Bugsy's `BURST_LIMIT = 100` matches the client's exactly.
- **[game, 70959]** A forbidden call after the pause was still recorded (events are separate).
- **[game, 70959]** Rerun with `pause` rev 3 (both markers raised from one line, the default cap
  on): the same results in every row, and the `99again` marker now received. Each 99 run
  delivered 100 (the burst + its marker).

**The breaker** (the wrapper addon disabled, a probe wrapper behind Bugsy with a fixed cost):
- **[game, 70959]** Three 20 ms pass-ons 0.5 s apart: not suspended.
- **[game, 70959]** One 60 ms pass-on: suspended at once (`reason = "call"`, 60.0 ms measured); the
  next error captured, not passed on (`skipped = 1`).
- **[game, 70959]** In combat, 15 ms pass-ons 0.05 s apart: suspended on the 7th (`reason =
  "window"`, 105 ms in the window), the 3 after captured and skipped. No hitch, no blocked action
  (owner).

### The alert sounds (#19): build 70959, 2026-11-17

- **[game, 70959]** All six alert sounds play with `PlaySoundFile(id, "Master")`, chosen through
  `/bugsy sound 1-6` (owner, by ear): 597938, 1859972, 1859973, 1859974, 1859975 and 550736.

### The owner's decisions on the v0.1.0 gate: 2026-11-18

- **P7, collector mode's limits: accepted** for v0.1.0. With the standalone collector loaded, Bugsy
  reads errors through it and inherits its limits (no secret messages stored, everything past
  10 errors a second dropped uncounted, a stack possibly from an earlier repeat); Bugsy states them
  in `/bugsy status` and in reports. On the owner's setup the addon that embeds a copy installs its
  own wrapper instead, and Bugsy goes in front of it without these limits (measured above).
- **Blizzard's popups: B-18 first** (#33). Bugsy hides the blocked-action popup and message and the
  Lua warning window by default. Its taint check (P10's remaining half) and the full-exit
  persistence check are the probe's `gate` procedure (`/fp steps bugsy gate`): **passed**, below.

### `gate` rev 1: build 70959, 2026-11-18

The v0.1.0 release gate's last two checks, Bugsy with B-18 (#34) and the popups hidden by default.
- **[game, 70959] B-18 hides what it should, and only that:** at load Bugsy unregistered
  `GameEvent:ADDON_ACTION_FORBIDDEN`, `GameEvent:ADDON_ACTION_BLOCKED` and
  `ScriptErrorsFrame:LUA_WARNING`, and nothing on `UIParent` (it doesn't register them on Forever).
  A forbidden `TargetUnit()` raised **no popup** (owner; the probe's screenshot), and Bugsy still
  recorded it (its count up by one, in each of the three runs).
- **[game, 70959] P10, taint: none from Bugsy.** With `taintLog 1` from a reload before Bugsy's
  load, through two forbidden calls and a minute of normal play (bags, character pane, spellbook,
  world map, game menu, targeting), `Logs\taint.log` held only the two blocked actions the probe
  itself caused (`An action was blocked because of taint from BugsyProbe - TargetUnit()`). No line
  names `!Bugsy`. Level 1 logs blocked actions only: an action Bugsy's taint blocked would be there.
- **[game, 70959] Persistence across a full client exit: passed.** The session went 68 -> 69; the
  kept problem's count was the same after (1 -> 1) and it showed in the previous-session filter;
  the muted one was still muted; the cleared one stayed gone.
- **[game, 70959] The client, for the procedure:** a full exit resets `taintLog` to 0 (it read 0
  after the relaunch, 1 before), and the relaunched client starts a new `taint.log`, so the first
  run's log was lost. A reload keeps it: lines from before a reload were still there after it. Rev
  2 of `gate` runs the persistence part first and ends the taint part with a reload.

### `shutdown` rev 2 (P16, #54): build 71309, 2026-12-08

Runs #968 to #971, Bugsy from the #54 branch (1351185), with the probe raising 2 errors every
frame until the session ended, and 5 more at its own `ADDONS_UNLOADING` and `PLAYER_LOGOUT`.
- **[game, 71309] The order, the same on a `/reload` and a full exit:** `PLAYER_LEAVING_WORLD`,
  then `ADDONS_UNLOADING`, then `PLAYER_LOGOUT`. `ADDONS_UNLOADING` comes first of the two, so
  Bugsy's first flush runs there (`lastExit.events[1]`), and `PLAYER_LOGOUT` is a second, later
  flush. At `PLAYER_LEAVING_WORLD` Bugsy still had 2 deliveries waiting.
- **[game, 71309] Work was pending at the flush:** 1 record and 1 count entry each time
  (`lastExit`, matched to the session armed: 653 for the reload, 654 for the exit). Their drain
  timer never fired. The pass shows the final flush stored them, not a timer.
- **[game, 71309] Everything was kept, both times.** On the reload, the frame errors were raised
  610 and kept 610, 5/5 at `ADDONS_UNLOADING` and 5/5 at `PLAYER_LOGOUT`. On the exit, 1116 of
  1116, 5/5 and 5/5. Bugsy counted 10 deliveries after its first flush (`lastExit.late`), the
  probe's 10: stored at once.
- **[game, 71309] SavedVariables are written after `PLAYER_LOGOUT`**, on a reload as on an exit.
  What was stored during it, the last event, survived.
- **[game, 71309] The probe's own waiting counts read 0** at both events, even before its
  raise: Bugsy loads first, so its handler had already run. That is why the pass reads Bugsy's
  `lastExit` and not the probe's count (Codex on #70).
- No Bugsy error in those sessions (`bugsy.ps1 -Addon !Bugsy`).

### `looks` rev 2 (P17, #59): build 71309, 2026-12-08

Run #998, Bugsy from the #59 branch (3bcb8b4) with a Glass addon loaded, so both appearances
were offered.
- **[game, 71309] Choosing the active look again creates nothing.** Forever chosen 10 times:
  0 frames, the same window each time. Pearl chosen 10 times after its first window: 0 frames.
- **[game, 71309] Each look builds its window once.** The first Pearl window took 138 frames
  (its root, rows, report controls and LibGlass's widgets). The 10 Forever-Pearl round trips
  that followed created 0 frames, with 2 windows in all.
- **[game, 71309] The player's look was put back** (own look, then Follow).
- **[game, 71309] Both looks draw fully.** The screenshots `looks-forever` and `looks-pearl`
  show the header, the look button naming the look, the tabs, the search box, the list, the
  details pane with its empty state and the footer, with nothing doubled or missing. Pearl's
  glass is translucent, so the world shows faintly through it. The owner switched looks by hand
  afterwards and answered that each draws fully.
- Each change wrote its "the window's look is ..." chat line, as the step said it would.
- No Bugsy error in that session (`bugsy.ps1 -Addon !Bugsy`).
