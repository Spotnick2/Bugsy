# Bugsy

**A bug catcher for WoW: Forever.** It shows you which addon is causing problems, and gives you
the diagnostics ready to paste into a bug report. It replaces your error collector and its viewer.

![Bugsy's window](https://media.forgecdn.net/attachments/2231/15/window-png.png)

## Quiet until you need it

Bugsy catches Lua errors, warnings and blocked actions from the moment it loads. A new problem
gets one chat line and a short sound, never a window; problems within 10 seconds share one line.
Click **[View]** on that line to open Bugsy on the newest problem it announces.

## Which addon, and how sure

Each problem shows the addon that appears involved, with its icon, how often it happened and
when. Bugsy says how sure it is ("cause unconfirmed"): a reading, not proof. After a patch day it
marks addons made for an older version of the game, and suggests turning them off until they're
updated. It never turns anything off itself.

## A bug report in one click

**Copy for a bug report** gives the diagnostics ready to paste: Markdown for a GitHub issue, or a
short text for a comment like this page's. The names of the characters Bugsy knows are replaced,
and the report shows you everything before you copy it, so you can check it for any other name.
Bugsy never sends anything anywhere.

![Report a problem, in the WoW Forever look](https://media.forgecdn.net/attachments/2231/14/report-png.png)

**Report a problem** covers the ones that show no error at all, such as an empty tab or a failed
sync: three guided steps, a searchable addon picker, and your game and addon versions added.

## Two looks

**WoW Forever**, and **Pearl Glass** with a Glass addon loaded. With Glass UI, Bugsy follows its
look.

## New in 1.0.0

- **[View]** in the chat line opens Bugsy on the newest problem it announces.
- A report says whether the addon is Bugsy's reading or your own choice, and names the same addon
  everywhere.
- Bugsy's own errors are reported to Bugsy, and Bugsy is in Report a problem's addon list.
- Errors caught just before a reload or logout are kept.
- Reports replace the names of your other characters too, not only the one you're playing: the
  last 50 you've played with Bugsy, and the ones that caught the report's errors.
- Switching looks keeps the window's place, size, search and your report.
- Many fixes: the full list is in the changelog.

## Getting started

Install it, then disable your other error collector and its viewer. `/bugsy` or the minimap button
opens the window; `/bugsy help` lists the commands.

**The full guide** (every command and setting, the limits, privacy) is on
[GitHub](https://github.com/Spotnick2/Bugsy#readme). Bug reports: in a comment here, or on
[GitHub](https://github.com/Spotnick2/Bugsy/issues).
