# Changelog

## v1.1.0 - 2026-12-17

A better search: several words, local variables, and accented letters in any case where the game
folds them.

- **A better search**, in the problem list and the addon picker in "Prepare report". Several
  words each have to be found, in any order, and the problem search now also looks in the local
  variables captured with the error. Case is ignored through the game's own case folding when it
  works, so accented capitals can match a lower-case search; when it doesn't, accented letters
  must match their case, as before.

## v1.0.0 - 2026-12-08

New: a [View] link in the chat line, reports that say who picked the addon, and Bugsy's own
errors reported to Bugsy. Then many fixes, most of them found by a full audit of v0.1.0.

- **A [View] link in the chat line.** When Bugsy catches a new problem, its chat line now ends
  with [View]: click it to open Bugsy's window on that problem, without typing a command. When
  several problems share one line (within 10 seconds), it opens the newest.
- **A report says who picked the addon.** Copying a report straight away no longer calls the addon
  Bugsy points at "the player's choice": the report says it's Bugsy's reading. Picking it yourself
  in Prepare report, even when it was already selected, makes it your choice. If you change it to
  another addon, the report's title now names that addon too, like the short text and where to
  report it. If the error happened again through another addon while you were preparing the
  report, the report names the addon its evidence points at now, unless you picked one yourself.
  A blocked action with no addon in its stack now says the game named the addon, not that it
  appears involved.
- **Bugsy's own errors can be reported to Bugsy.** An error in Bugsy's own code used to be blamed
  on whichever addon called it, or on nobody. It now points at Bugsy, and its report goes to
  Bugsy's page. Bugsy is also in the addon list of "Report a problem", for a Bugsy problem that
  shows no error. Errors from other addons are attributed as before.
- **Changing the window's look no longer builds it again each time.** Choosing the look that's
  already on does nothing, and switching back to a look reuses the window it had. The window keeps
  its place, size, search, selection and the report you were writing.
- **A damaged or oversized history no longer slows Bugsy down.** When Bugsy loads errors saved by
  an older or damaged copy, it keeps them within the history's usual limits: at most 300 problems
  (the oldest unmuted ones go first, as usual), five examples a problem, and error text cut to the
  usual length. The JSON report counts what was left out.
- **Bug reports say truthfully whether they include local variables.** What a report says now
  depends on what it actually holds, not on the setting today. Errors caught while locals were on
  keep them, and the report no longer says they're "off". Errors caught while locals were off say
  so, and so do warnings and blocked actions, which never have local variables. When a report is
  too large and its locals are removed, nothing claims they're still there.
- **Your other characters' names are replaced too.** An error caught on one character and
  reported from another no longer keeps the first one's name or realm, even when one problem was
  caught on several of your characters. Bugsy learns each character when you play it, and
  remembers the last 50. For errors caught before this update, the report says that a name of a
  character you haven't played since may remain, also next to the text you copy. Realm names are replaced only when the game still
  gives them. It hides them now, so the report says a realm name can remain.
- **Copy details replaces your names too**, like a bug report, and says whether the copy includes
  local variables. The technical details still show the error as it was stored, and say that the
  names aren't replaced there.
- Your surname is now replaced as part of your character name. Bugsy used to treat it as your
  realm.
- **An error caught when the game's timer fails is no longer left waiting unseen.** Bugsy's
  window records it when it opens and while it's open, and so do the next addon's load and login.
  Until then the status says how many errors are waiting instead of "Monitoring active".
- **A flood of errors no longer makes the game stutter with Bugsy's window open.** Bugsy records
  repeated errors a few at a time instead of all at once, and its window redraws once a frame
  instead of once per error.
- **Copying a report is no longer interrupted by new errors.** An error that arrives while the
  report is selected for copying no longer clears the selection. The hint says to select again
  only when the text actually changed, for example in another format.
- **Reading from another error collector starts only once Bugsy is connected to it.** If
  connecting fails, the status says so, Bugsy tries again on its own, then picks up the errors
  that collector stored meanwhile. Before, it could say it was reading from the collector while
  it received nothing.
- **The status recovers when another addon hands error catching back to Bugsy.** An addon can
  take over the game's error handler for a while, then give it back. Bugsy then said, until
  `/reload`, that monitoring was interrupted or went through that addon, even though it was
  catching errors itself again. Now the status and new reports say so once it's back. If that
  addon takes over again, Bugsy waits for an error to come through it before saying it still
  receives them.
- **Errors caught while the game loads respect your local variables setting.** With local
  variables turned on, errors caught before Bugsy finished loading, and those read from another
  error collector at startup, still came without them. Now they follow your setting from the start.
- **Replacing your names no longer changes a report's own fields.** A character named like a word
  Bugsy writes itself, such as "Bugsy", had that word replaced too, in the report's header and its
  privacy note. Now only the evidence is replaced: messages, stacks, addon names, your answers.
  When the addon's web page has your name in it, the report leaves the link out instead of a
  broken one. Bugsy's window still shows it, for you to open.
- **"Reached by N call paths" counts callers, not message variants.** An error whose message
  names an object's address counted a new call path for each address, even from the same caller,
  and could show "more than 20 call paths" for one. Now only a different stack is a different
  path. Errors saved before this update are counted again from the occurrences Bugsy kept, and
  say "at least" when some of their history can't be recovered.
- **Errors caught just before a reload or logout are no longer lost.** Bugsy stored errors a
  moment after catching them, so a reload or a logout right after a burst lost the last few, and
  an error from another addon while the game was closing was never stored. Now Bugsy stores
  everything it caught before the game saves its data.
- **A report's summary and its texts always agree.** If the error happened again while you
  reviewed a report, the summary counted it but the report text didn't. Now both show the report
  as prepared, and change together when you edit your answers. When a report is too large to
  include the error itself, the short text for CurseForge says so instead of including it anyway.
  It also says what it leaves out, and whether the Markdown report has it or only the JSON one.
- **Another addon's broken error-handler replacement can't break Bugsy's catching.** If the
  check of which handler is installed fails, Bugsy counts it as an internal failure and still
  records the error and passes it on.

## v0.1.0

The first release: Bugsy replaces your error collector and its viewer.

- **Catches** Lua errors, warnings and blocked actions from the moment it loads, quietly: one chat
  line and a short sound when a new problem shows up (at most one every 10 s, held during combat).
  It never opens a window by itself.
- **Groups** them into problems: how many times, first and last seen, the versions involved, the
  different call paths that reached the same line.
- **Shows which addon appears involved**, with its icon, and how sure Bugsy is ("cause
  unconfirmed"), keeping what WoW named, the addons in the stack and Bugsy's own reading apart.
- **After a patch day**, an addon made for an older version of the game is marked out of date,
  with a suggestion to turn it off in the AddOns list until it's updated. Bugsy never turns
  anything off itself.
- **Copy for a bug report**: the diagnostics ready to paste, in Markdown for a GitHub issue, as a
  short text for a CurseForge comment, or as JSON. Your character and realm names are replaced.
  Nothing is ever sent anywhere.
- **Prepare report** and **Report a problem** (one that showed no error): a guided report in three
  steps, Describe, Review and Copy, with a searchable addon picker.
- **Search**, This session and History, mute and clear; a "monitoring" status that says when
  capture is interrupted or limited.
- Blizzard's popup for a blocked action, its "Interface action failed" message and its Lua
  warning window are hidden: Bugsy records them instead (`/bugsy popups show` brings them back).
- **Works alongside** another error handler: Bugsy catches errors first and passes them on, or
  reads them from the usual error collector if it's still enabled, and says what that costs.
- Two looks, **WoW Forever** and **Pearl Glass** (with a Glass addon loaded; it follows Glass UI's
  look); a minimap button; Bugsy's page in Options > AddOns; six alert sounds.
