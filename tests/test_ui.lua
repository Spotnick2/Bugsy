-- The windows and notices (DESIGN §8), and every widget method they call checked
-- against the pinned build (Kit.checkMethods).
dofile("tests/wow_stubs.lua")
dofile("tests/harness.lua")

local ns = loadAddon()
local UI, ReportUI, Store = ns.UI, ns.ReportUI, ns.Store

-- Notices: one line for a new problem, held in combat, throttled.
WoW.combat = true
WoW.raise("an error in combat")
drain()
check(not chatHas("caught a new problem"), "no chat line during combat")
check(not (UI.frame() and UI.frame():IsShown()), "and no window opens")
WoW.combat = false
WoW.fire("PLAYER_REGEN_ENABLED")
check(chatHas("caught a new problem"), "the notice comes after combat")

-- The alert sound: with the notice, the owner's FileDataID on Master, held in combat,
-- throttled with the notice, its own setting.
eq(#WoW.sounds, 1, "one sound with the notice, after combat (none during)")
eq(WoW.sounds[1] and WoW.sounds[1][1], 597938, "the default sound (#19)")
eq(WoW.sounds[1] and WoW.sounds[1][2], "Master", "on the Master channel")
WoW.raise("another new problem, within the throttle")
drain()
eq(#WoW.sounds, 1, "no second sound inside the 10 s throttle")
ns.Bugsy.Slash("sound off")
eq(BugsyDB.settings.sound, false, "the setting is saved")
WoW.sounds = {}
WoW.advance(11)
WoW.raise("a third new problem")
drain()
eq(#WoW.sounds, 0, "no sound when off")
ns.Bugsy.Slash("sound on")
eq(#WoW.sounds, 1, "turning it on plays it once, as a sample")
ns.Bugsy.Slash("notices off")
WoW.sounds, WoW.lines = {}, {}
WoW.advance(11)
WoW.raise("a fourth new problem")
drain()
eq(#WoW.sounds, 1, "the sound plays with chat notices off")
check(not chatHas("caught"), "and no chat line")
ns.Bugsy.Slash("notices on")

-- A choice of sounds (#19): the owner's six, in order; a number picks one, saves its
-- FileDataID, turns the sound on and plays it as a sample.
local ids = {}
for i, s in ipairs(ns.Bugsy.SOUNDS) do ids[i] = s.id end
eq(table.concat(ids, ","), "597938,1859972,1859973,1859974,1859975,550736", "the six sounds, the default first")
ns.Bugsy.Slash("sound off")
WoW.sounds = {}
ns.Bugsy.Slash("sound 6")
eq(BugsyDB.settings.soundId, 550736, "the choice is saved as its FileDataID")
eq(BugsyDB.settings.sound, true, "choosing a sound turns it on")
eq(WoW.sounds[1] and WoW.sounds[1][1], 550736, "and plays it")
check(chatHas("is 6. Hotrod horn"), "and names it")
WoW.sounds = {}
WoW.advance(11)
WoW.raise("a fifth new problem")
drain()
eq(WoW.sounds[1] and WoW.sounds[1][1], 550736, "the alert uses the choice")
WoW.sounds = {}
ns.Bugsy.Slash("sound 7")
ns.Bugsy.Slash("sound 0")
ns.Bugsy.Slash("sound loud")
eq(#WoW.sounds, 0, "an unknown choice plays nothing")
eq(BugsyDB.settings.soundId, 550736, "and changes nothing")
check(chatHas("a number from 1 to 6"), "it says what is accepted")
WoW.lines = {}
ns.Bugsy.Slash("sound")
check(chatHas("1. Goblin klaxon"), "/bugsy sound lists the sounds by name")
check(chatHas("5. Metal pops 4"), "all of them")
check(chatHas("6%. Hotrod horn %(current%)"), "and marks the current one")
check(not chatHas("Goblin klaxon %(current%)"), "only that one")
eq(#WoW.sounds, 0, "without playing it")
BugsyDB.settings.soundId = 12345           -- a saved id no longer in the list
ns.Bugsy.Slash("sound on")
eq(WoW.sounds[1] and WoW.sounds[1][1], 597938, "an unknown saved sound falls back to the default")
ns.Bugsy.Slash("sound 1")

-- A known problem's first occurrence in a new session is announced again.
WoW.reset()
local saved
local ns1 = loadAddon()
WoW.raise("a recurring bug")
drain()
saved = BugsyDB
WoW.reset()
local ns2 = loadAddon({ db = saved })
WoW.lines = {}
WoW.raise("a recurring bug")
drain()
check(chatHas("caught a new problem"), "a problem coming back in a new session gets its notice")
WoW.lines = {}
WoW.now = (WoW.now or 0) + 30
WoW.raise("a recurring bug")
drain()
check(not chatHas("caught"), "but not again in the same session")

-- The window (#28): which addon, at a glance; the selected problem; search, tabs, muted;
-- empty states that never imply healthy monitoring when it isn't; Manage.
UI, ReportUI, Store = ns2.UI, ns2.ReportUI, ns2.Store
local M = ns2.Model
local function fire(btn) btn:GetScript("OnClick")(btn, "LeftButton") end
local function typeIn(field, text)
    field.edit:SetText(text)
    field.edit:GetScript("OnTextChanged")(field.edit, true)
end
local function visibleRows(f)
    local out = {}
    for _, row in ipairs(f.rows) do if row:IsShown() then out[#out + 1] = row end end
    return out
end

WoW.raise("a | pipe |cffff0000not colour|r")
drain()
UI.Toggle()
local f = UI.frame()
check(f:IsShown(), "the window opens")
eq(BugsyFrame, f, "published as BugsyFrame")
eq(UISpecialFrames[#UISpecialFrames], "BugsyFrame", "and Escape closes it, as Blizzard's panels")
eq(UI.state.view, "problems", "on the problems")
local rows = visibleRows(f)
eq(#rows, 2, "this session's two problems listed")
check(rows[1].addon:GetText():find("Test Addon", 1, true), "each row leads with the addon's own title")
local pipeRow
for _, row in ipairs(rows) do if row.summary:GetText():find("pipe", 1, true) then pipeRow = row end end
check(pipeRow and pipeRow.summary:GetText():find("||cffff0000", 1, true), "a | in a title is escaped for display")
check(pipeRow.badge.text:GetText() == "1", "a count badge")
check(pipeRow.time:GetText() ~= "", "a relative last-seen time")
fire(pipeRow)
eq(UI.state.selected, pipeRow.id, "a click selects it")
local d = f.detail
eq(d.involvedLabel:GetText(), "APPEARS INVOLVED", "the attribution's heading keeps its uncertainty")
eq(d.addon:GetText(), "Test Addon", "the addon involved")
eq(d.confidence.text:GetText(), "Cause unconfirmed", "never more certain than the evidence")
check(d.title:GetText():find("||cffff0000", 1, true), "the title escaped")
eq(d.tech.edit._text, nil, "collapsed: the technical text isn't built (#52)")
fire(d.sections.tech.header)                       -- opened: built now
check(d.tech.edit._text:find("||cffff0000", 1, true), "and the technical details")
fire(d.sections.tech.header)                       -- closed again, as the rest expects
check(not d.sections.activity:IsShown(), "no breadcrumbs: no Recent activity (nothing invented)")
check(d.sections.tech:IsShown() and d.sections.occurrences:IsShown(), "Technical details and Occurrences sections")
check(not d.note:IsShown(), "an up-to-date addon: no out-of-date note")

-- A wrapped title pushes the meta line down, also when the column gets its width after
-- the layout: after a look change the scroll child is still 10 px wide when the title is
-- measured (#36). In game it then measures as one line, unwrapped.
d:SetWidth(10)
d.title.GetStringHeight = function(s)
    local w = d:GetWidth()
    if w <= 10 then return 18 end             -- the placeholder width: not laid out yet
    return 18 * math.min(3, math.ceil(#(s._text or "") * 9 / w))
end
UI.Refresh()
local function gap()
    local ty = select(5, d.title:GetPoint(1))
    local my = select(5, d.meta:GetPoint(1))
    return ty - my
end
eq(gap(), 18 + 6, "measured before the column has a width: one line")
f.detailScroll:GetScript("OnSizeChanged")(f.detailScroll, 300, 400)
eq(d:GetWidth(), 300, "the column gets the scroll frame's width")
check(d.title:GetStringHeight() > 18, "(the title wraps at that width)")
eq(gap(), d.title:GetStringHeight() + 6, "laid out again: the meta line sits under the wrapped title")
d.title.GetStringHeight = nil

-- Copy details: the technical details opened and selected for Ctrl+C.
UI.CopyDetails()
check(d.sections.tech.open, "Copy details opens the technical details")
check(d.tech.edit._highlighted, "selected")
check(d.copyHint:GetText():find("Ctrl+C", 1, true), "with the Ctrl+C hint")

-- Mute: kept, hidden by default, and the selection moves off it.
local pipeId = pipeRow.id           -- rows are reused after a refresh: keep the id
fire(f.muteBtn)
eq(Store.Get(pipeId).muted, true, "Mute mutes, keeping the evidence")
check(UI.state.selected ~= pipeId, "a hidden muted problem never stays selected")
eq(#visibleRows(f), 1, "muted problems are hidden")
check(f.mutedBtn:IsShown() and f.mutedBtn.label:GetText():find("1", 1, true), "Show muted (1), a secondary control")
fire(f.mutedBtn)
eq(#visibleRows(f), 2, "Show muted lists it again")
fire(f.mutedBtn)

-- Search: by addon, title or the error's text; the selection follows what's visible.
local other = UI.state.selected
typeIn(f.search, "nothing matches this")
eq(#visibleRows(f), 0, "no result")
eq(UI.state.selected, nil, "and nothing selected")
eq(UI.state.emptyKind, "noResults", "the no-results state")
check(f.empty:IsShown() and not f.actions:IsShown(), "the empty state replaces the detail and its actions")
eq(f.empty.title:GetText(), "No problems match your search", "says so")
fire(f.empty.action)
eq(UI.state.query, "", "Clear search")
eq(UI.state.selected, other, "the first visible problem selected again")
typeIn(f.search, "core.lua")
eq(#visibleRows(f), 1, "the error's text is searchable (the stack's file)")
typeIn(f.search, "test addon")
eq(#visibleRows(f), 1, "and the addon's title")
typeIn(f.search, "")

-- Only muted problems.
for _, p in ipairs(Store.List("session", true)) do Store.SetMuted(p.id, true) end
UI.Refresh()
eq(UI.state.emptyKind, "onlyMuted", "only muted problems: its own empty state")
fire(f.empty.action)
eq(UI.state.showMuted, true, "which offers to show them")
for _, p in ipairs(Store.List("all", true)) do Store.SetMuted(p.id, false) end
UI.state.showMuted = false

-- History: previous or all sessions.
fire(f.tabs.buttons[2])
eq(UI.state.tab, "history", "the History tab")
check(f.scopeBtn:IsShown(), "with its scope")
fire(f.scopeBtn)
eq(UI.state.scope, "previous", "previous session")
fire(f.scopeBtn)
fire(f.tabs.buttons[1])

-- Manage: clearing everything asks first.
local menu = UI.ManageMenu(f.manage)
local clearAll
for _, it in ipairs(menu.items) do if it and it.text == "Clear all problems..." then clearAll = it end end
clearAll.onClick()
check(f.confirm:IsShown(), "Clear all asks first")
eq(#Store.List("all", true) > 0, true, "nothing cleared yet")
fire(f.confirm.no)
check(not f.confirm:IsShown(), "Cancel keeps everything")
clearAll.onClick()
fire(f.confirm.yes)
eq(#Store.List("all", true), 0, "then clears")

-- The empty state: deliberate, and honest about monitoring.
eq(UI.state.emptyKind, "none", "no problems: the empty state")
eq(f.empty.title:GetText(), "No problems detected this session", "says so")
eq(f.empty.line:GetText(), "Bugsy's keeping watch.", "with a friendly line")
eq(f.empty.question:GetText(), "Something still isn't working?", "and the way to report anyway")
eq(f.statusText:GetText(), "Monitoring active", "the footer: monitoring active")
ns2.Capture.state.mode = "displaced"
UI.Refresh()
eq(UI.state.emptyKind, "interrupted", "an empty list never implies healthy monitoring")
check(f.empty.title:GetText():find("may not be catching", 1, true), "it says Bugsy may not be catching errors")
check(f.statusText:GetText():find("interrupted", 1, true), "and so does the footer")
fire(f.statusBtn)
check(f.statusPanel:IsShown(), "the details (capture mode, limits) behind the status")
fire(f.statusBtn)
ns2.Capture.state.mode = "native"

-- After a patch day: an out-of-date addon is marked, and a suggestion (never an action).
WoW.interfaces.TestAddon = 11507
WoW.raise("old addon error")
drain()
UI.Refresh()
rows = visibleRows(f)
check(rows[1].addon:GetText():find("out of date", 1, true), "the row says out of date")
eq(d.stale.text:GetText(), "Out of date", "the detail marks it")
check(d.note:IsShown() and d.note:GetText():find("turn it off in the AddOns list", 1, true), "and suggests turning it off until it's updated")
eq(#WoW.disabledAddOns, 0, "Bugsy never disables an addon itself")
WoW.interfaces.TestAddon = nil

-- One click to copy: straight to Copy & report.
local pid = UI.state.selected
fire(f.copyBtn)
eq(UI.state.view, "report", "Copy for a bug report opens the flow in the window")
local dr = UI.state.draft
eq(dr.step, 3, "at Copy & report")
local v = ReportUI.view()
check(v.pages[3]:IsShown() and not v.pages[1]:IsShown(), "that step's page")
check(not v.left:IsShown(), "no second '< Problems' in the bottom bar: the top one goes back (#31)")
eq(UI.frame():GetFrameStrata(), "DIALOG", "the window is over unit frames and bars (#31)")
check(v.copyText.edit._text:find("## Bugsy report", 1, true), "the Markdown report, for a GitHub issue")
check(v.destBox:IsShown() and v.destBox.edit:GetText() == "https://example.org/testaddon", "the addon's own page, from its TOC")
fire(v.formats.buttons[2])
check(v.copyText.edit._text:find("Bug report from Bugsy", 1, true), "the short version, for a CurseForge comment")
check(not v.copyText.edit._text:find("## ", 1, true), "plain text, no Markdown headings")
fire(v.formats.buttons[3])
check(v.copyText.edit._text:find('"schema"', 1, true), "JSON as the advanced format")
fire(v.right)
check(v.copyText.edit._highlighted, "Select all selects it")
check(v.copyHint:GetText():find("Ctrl+C", 1, true), "and says to press Ctrl+C")
check(not ReportUI.TEXT.copyHint:find("Nothing is sent", 1, true), "the hint doesn't repeat the bottom bar's 'Nothing is sent' (#31)")
for _, s in ipairs({ v.copyHint:GetText(), ReportUI.TEXT.copyHint, ReportUI.TEXT.selected }) do
    check(not s:lower():find("copied", 1, true) and not s:lower():find("submitted", 1, true), "never claims it was copied or sent: " .. s)
end
-- #52: an unrelated error arrives while the copy is selected: the window draws it at its next
-- frame, without rewriting the unchanged copy, so the selection and its hint stay.
local copyWrites = v.copyText.edit._writes
local beforeUnrelated = #Store.List("all", true)
for _, b in pairs(ns.Capture.buckets) do b.tokens = b.rate end
WoW.raise("an unrelated error while copying")
drain(); WoW.tick(0)
eq(#Store.List("all", true), beforeUnrelated + 1, "the unrelated error is recorded")
eq(v.copyText.edit._writes, copyWrites, "the unchanged copy isn't written again")
check(v.copyText.edit._highlighted, "the selection is kept")
eq(v.copyHint:GetText(), ReportUI.TEXT.selected, "and the hint still says it's selected")
-- another format: a new text, unselected, and the hint says to select it
fire(v.formats.buttons[1])
check(not v.copyText.edit._highlighted, "a new format: the new text isn't selected")
eq(v.copyHint:GetText(), ReportUI.TEXT.copyHint, "and the hint says to select it, not that it's selected")
fire(v.right)
eq(v.copyHint:GetText(), ReportUI.TEXT.selected, "Select all again: selected")
fire(v.left)
eq(UI.state.view, "problems", "< Problems goes back")

-- #52: a burst of captures is drawn once, at the window's next frame; navigation at once.
local rendersBefore = UI.renders
for i = 1, 30 do
    for _, b in pairs(ns.Capture.buckets) do b.tokens = b.rate end
    WoW.raise("a burst error " .. string.char(96 + (i - 1) % 26 + 1) .. string.char(96 + math.floor((i - 1) / 26) + 1))
end
drain()                                            -- the timer's drain: 30 records, one pass
eq(UI.renders, rendersBefore, "no redraw while the records are stored")
WoW.tick(0)
eq(UI.renders, rendersBefore + 1, "one redraw at the next frame, for all 30")
check(visibleRows(f)[1].summary:GetText():find("a burst error", 1, true), "showing the latest state")
WoW.tick(0)
eq(UI.renders, rendersBefore + 1, "nothing new: no more redraws")
UI.ShowView("problems")
eq(UI.renders, rendersBefore + 2, "navigation redraws at once")
for _, b in pairs(ns.Capture.buckets) do b.tokens = b.rate end
WoW.raise("one more")
drain()
UI.Toggle(); UI.Toggle()                           -- closed and opened: drawn by OnShow
local afterReopen = UI.renders
WoW.tick(0)
eq(UI.renders, afterReopen, "a redraw on show absorbs the pending one")

-- The guided flow from a captured problem: the suspect preselected, uncertainty kept.
ReportUI.OpenFor(pid)
dr = UI.state.draft
eq(dr.step, 1, "Prepare report starts at Describe")
eq(dr.addon, "TestAddon", "the addon Bugsy points at is preselected")
check(v.guess:GetText():find("cause unconfirmed", 1, true), "saying it's Bugsy's reading")
check(v.noVisible:IsShown(), "'I didn't notice a visible problem' for a captured error")
-- Tab through the three answers, Shift+Tab back, around (#24).
local function tab(field) field.edit:GetScript("OnTabPressed")(field.edit) end
for _, fl in ipairs({ v.describe, v.expected, v.steps }) do fl.edit:ClearFocus() end
v.more:setOpen(true)
UI.Refresh()
-- With the details open, Describe is taller than the smallest window's page: it scrolls (Codex, #30).
check(v.describe:GetParent() == v.describeChild and v.describeChild:GetParent() == v.describeScroll,
    "Describe's fields are in a scroll frame")
check(v.describeChild:GetHeight() > 460 - 48 - 30 - 92 - 46, "its content is measured taller than the page at 760x460")
-- A section always has its own height, open or closed (#31: without one, anchored by
-- TOPLEFT and RIGHT, the client placed it over Describe's other controls).
eq(v.more:GetHeight(), v.more:height(), "the open section's frame is as tall as its header and body")
check(v.more:GetHeight() > 26, "taller than its header when open")
v.more:setOpen(false)
eq(v.more:GetHeight(), 26, "the closed section: its header's height")
v.more:setOpen(true)
local stepNum = { v.stepBtns[1].num:GetTextColor() }
local onAccent = ns.Theme.C.onAccent
check(stepNum[1] == onAccent[1] and stepNum[2] == onAccent[2] and stepNum[3] == onAccent[3],
    "the current step's number is dark on its accent circle (#31)")
check(v.left:IsShown(), "the bottom bar's left button is back in the guided flow")
tab(v.describe)
eq(v.expected.edit._focus, true, "Tab: the next answer")
v.expected.edit:ClearFocus()
WoW.shift = true
tab(v.describe)
eq(v.steps.edit._focus, true, "Shift+Tab: around to the last")
v.steps.edit:ClearFocus()
WoW.shift = false
typeIn(v.describe, "I opened the bags")
typeIn(v.expected, "The bags open")
eq(dr.description, "I opened the bags", "answers are kept in the draft")
fire(v.right)
eq(dr.step, 2, "Review report")
check(v.review.description.body:GetText():find("I opened the bags", 1, true), "the review shows the answers")
check(v.reviewText.edit._text:find("Description: I opened the bags", 1, true), "and the full report has them")
-- The page measured again when it gets its width (#36), and a hidden page isn't.
local refreshes, realRefresh = 0, ReportUI.Refresh
ReportUI.Refresh = function(...) refreshes = refreshes + 1; return realRefresh(...) end
v.reviewScroll:GetScript("OnSizeChanged")(v.reviewScroll, v.reviewChild:GetWidth() + 50, 300)
eq(refreshes, 1, "Review laid out again at its new width")
v.reviewScroll:GetScript("OnSizeChanged")(v.reviewScroll, v.reviewChild:GetWidth(), 360)
eq(refreshes, 1, "not for a height change alone")
v.describeScroll:GetScript("OnSizeChanged")(v.describeScroll, v.describeChild:GetWidth() + 50, 300)
eq(refreshes, 1, "nor for the hidden Describe page")
ReportUI.Refresh = realRefresh
-- #58: one snapshot. A repeat while Review is open: the summary keeps the count the text
-- below it and the three formats were rendered with; an answer's change renders them all
-- again, together.
local p58 = ns2.Store.Get(pid)
local n58 = p58.count
local function attachedSays(n)
    return v.review.attached.body:GetText():find("(" .. n .. " occurrence", 1, true) ~= nil
end
local function formatsSay(n)
    local out = M.Render(dr)
    return out.markdown:find(" · " .. n .. " time", 1, true) ~= nil, out.json:find('"count":' .. n .. ',"firstSeen"', 1, true) ~= nil,
        out.short:find("Seen " .. n .. " time", 1, true) ~= nil
end
check(attachedSays(n58), "#58: the summary says the rendered count (" .. n58 .. ")")
for _, b in pairs(ns2.Capture.buckets) do b.tokens = b.rate end
WoW.raise(p58.title)
drain()
eq(ns2.Store.Get(pid).count, n58 + 1, "#58: the problem repeated while Review is open")
UI.Refresh()
check(attachedSays(n58), "#58: the summary keeps the rendered count")
local md58, json58, short58 = formatsSay(n58)
check(md58 and json58 and short58, "#58: and so do the Markdown, the JSON and the short text")
check(v.reviewText.edit._text:find(" · " .. n58 .. " time", 1, true), "#58: and the full report shown below it")
M.SetDraft(dr, "description", "I opened the bags, twice")
UI.Refresh()
check(attachedSays(n58 + 1), "#58: an answer's change: the summary has the repeat")
md58, json58, short58 = formatsSay(n58 + 1)
check(md58 and json58 and short58, "#58: and all three formats, together")
check(v.reviewText.edit._text:find(" · " .. (n58 + 1) .. " time", 1, true), "#58: and the full report shown below it")
-- What the summary says is attached follows the fitted report (Codex on #72).
local function attached58() return v.review.attached.body:GetText() end
check(attached58():find("occurrences): its message, stack and Bugsy's reading.", 1, true), "#58: the evidence attached, said")
ns2.Store.Get(pid).countIncomplete = true
M.SetDraft(dr, "description", "I opened the bags, three times")
UI.Refresh()
check(attached58():find("(at least " .. (n58 + 1) .. " occurrences)", 1, true), "#58: a lower-bound count says at least")
check(M.Render(dr).short:find("Seen at least " .. (n58 + 1) .. " time", 1, true), "#58: as the copied text does")
local realMax = ns2.Report.MAX_BYTES
ns2.Report.MAX_BYTES = 300
M.SetDraft(dr, "description", "I opened the bags, four times")
UI.Refresh()
ns2.Report.MAX_BYTES = realMax
check(M.Render(dr).json:find('"all evidence: report too large"', 1, true), "#58: the minimal fallback")
check(attached58():find("its title and count only: the report is too large to include its message, stack or Bugsy's reading.", 1, true),
    "#58: the summary says the evidence isn't attached")
check(not attached58():find("its message, stack and Bugsy's reading.", 1, true), "#58: and doesn't promise it")
check(attached58():find("(at least " .. (n58 + 1) .. " occurrences)", 1, true), "#58: the minimal report keeps the lower bound")
check(M.Render(dr).json:find('"countIncomplete":true', 1, true), "#58: and so does its JSON")
ns2.Store.Get(pid).countIncomplete = nil
M.SetDraft(dr, "description", "I opened the bags")
UI.Refresh()
fire(v.left)
eq(dr.step, 1, "Back")
eq(v.describe.edit:GetText(), "I opened the bags", "the answers survive Back")
fire(v.right); fire(v.right)
eq(dr.step, 3, "Next twice: Copy & report")
check(v.copyText.edit._text:find("I opened the bags", 1, true), "the copy has the answers")
-- A change after the copy was shown: the copy can never be stale.
local shown = v.copyText.version
M.SetDraft(dr, "description", "I opened the bank")
check(v.copyText.version ~= dr.version, "the shown copy is now out of date")
ReportUI.SelectAll()
check(v.copyText.edit._text:find("I opened the bank", 1, true) and not v.copyText.edit._text:find("I opened the bags", 1, true),
    "Select all re-renders before selecting: never the stale text")
check(v.copyText.version ~= shown, "a new render")
-- Correcting the addon changes where to report.
M.SetDraft(dr, "addon", "OtherAddon")
UI.Refresh()
check(not v.destBox:IsShown(), "OtherAddon has no website: the unknown-destination text")
check(v.dest:GetText():find("doesn't know", 1, true), "explains where to look")
fire(v.done)
eq(UI.state.view, "problems", "Done goes back to the problems")
eq(UI.state.draft, nil, "and the draft is dropped")

-- #51: the Review step says who picked the addon. Left as preselected, it is Bugsy's
-- reading; picked in the picker, even the same addon, it is the player's choice.
ReportUI.OpenFor(pid)
dr = UI.state.draft
fire(v.right)
eq(dr.step, 2, "#51: on the Review step")
check(v.review.addon.body:GetText():find("Bugsy's reading", 1, true), "#51: the preselected addon is Bugsy's reading")
fire(v.left)
fire(v.picker)
typeIn(v.pickerSearch, "test")
eq(v.pickerChoices[1].name, "TestAddon", "#51: the preselected addon in the picker")
fire(v.pickerRows[1])
eq(dr.addon, "TestAddon", "#51: picked again")
eq(dr.guess, false, "#51: now the player's choice")
fire(v.right)
check(v.review.addon.body:GetText():find("your choice", 1, true), "#51: the Review step says so")
check(not v.review.addon.body:GetText():find("Bugsy's reading", 1, true), "#51: no longer Bugsy's reading")
ReportUI.Back()

-- A manual report: the player chooses; nothing is picked for them.
ReportUI.OpenManual()
dr = UI.state.draft
eq(dr.addon, nil, "no addon chosen for the player")
eq(v.picker.label:GetText(), "Choose an addon...", "the picker says to choose")
eq(v.right:IsEnabled(), false, "Review report waits for a choice")
check(not v.noVisible:IsShown(), "no 'visible problem' box for a manual report")
fire(v.picker)
check(v.pickerPanel:IsShown(), "the searchable picker opens")
typeIn(v.pickerSearch, "other")
eq(#v.pickerChoices, 1, "search narrows it")
eq(v.pickerChoices[1].name, "OtherAddon", "by name or title")
fire(v.pickerRows[1])
eq(dr.addon, "OtherAddon", "chosen explicitly")
check(not v.pickerPanel:IsShown(), "the picker closes")
eq(v.right:IsEnabled(), true, "Review report can go on")
typeIn(v.describe, "The tab is empty")
fire(v.right); fire(v.right)
check(v.copyText.edit._text:find("The tab is empty", 1, true), "the manual report has the answer")
ReportUI.Back()

-- The compartment entry and the slash help.
Bugsy_OnAddonCompartmentClick()
SlashCmdList.BUGSY("help")
check(chatHas("/bugsy report"), "help lists the commands")
check(chatHas("/bugsy sound"), "including the sound setting")
check(chatHas("/bugsy look"), "and the look")

local recorded = Kit.checkMethods({})
check(recorded >= 60, "the exercise reached the window (" .. recorded .. " recorded)")

-- Copy details' sharing boundary (#49): the box shows the evidence as stored, for looking at
-- here; Copy details selects a copy with the account's own names replaced, and says so,
-- whether it has locals, and what may remain. A synthetic character, a name in the message
-- and in the locals.
WoW.reset()
WoW.playerName, WoW.surname, WoW.realm = "Vexa", "Thornby", "Realm Nine"
local ns3 = loadAddon()
UI, Store = ns3.UI, ns3.Store
check(ns3.Bugsy.SetSetting("locals", true), "locals on")
WoW.locals = 'owner = "Vexa Thornby"\nhome = "Realm Nine"'
WoW.stack = stackAt("TestAddon", "Core.lua", 12)
WoW.raise("Interface/AddOns/TestAddon/Core.lua:12: Vexa Thornby's bag on Realm Nine is nil")
drain()
UI.Toggle()
local f3 = UI.frame()
local d3 = f3.detail
local vexaId = Store.List("all", true)[1].id
UI.state.selected = vexaId
UI.state.open.tech = true
UI.Refresh()
check(d3.tech.edit._text:find("Vexa Thornby's bag on Realm Nine", 1, true), "the box shows the error as stored")
check(d3.tech.edit._text:find('owner = "Vexa Thornby"', 1, true), "its locals too")
eq(d3.copyHint:GetText(), UI.TEXT.asStored, "and says the names aren't replaced there")
check(d3.copyHint:IsShown(), "the note is shown with the details")
UI.CopyDetails()
local copied = d3.tech.edit._text
check(d3.tech.edit._highlighted, "Copy details selects")
for _, w in ipairs({ "Vexa", "Thornby", "Realm Nine", "RealmNine" }) do
    check(not copied:find(w, 1, true), "the selected copy has no '" .. w .. "'")
end
check(copied:find("<player>'s bag on <realm> is nil", 1, true), "the message's names replaced")
check(copied:find('owner = "<player>"', 1, true), "and the locals'")
local hint = d3.copyHint:GetText()
check(hint:find("names replaced", 1, true), "the hint says the names are replaced")
check(hint:find("It includes local variables.", 1, true), "and that it includes locals")
check(hint:find("Ctrl+C", 1, true), "and to press Ctrl+C")
check(not hint:find(UI.TEXT.characterUnknown, 1, true), "every sample's character known: no 'may remain'")
check(hint:find("a realm name can remain", 1, true), "the realm is promised only where the game gives it (Codex, #64)")
-- Copy for a bug report opens the Copy step directly: every character known, no warning there.
local RUI = ns3.ReportUI
RUI.OpenCopy(vexaId)
local rv = RUI.view()
eq(UI.state.draft.step, 3, "Copy for a bug report: straight to Copy")
check(not rv.copyNote:IsShown(), "every character known: no warning on the Copy step")
RUI.Back()
UI.Refresh()
eq(d3.tech.edit._text, copied, "a refresh keeps the copy in the box while copying")
-- #52: an unrelated capture keeps the selected copy as it is; a repeat of this problem
-- changes the copy, which is selected again (the hint says to press Ctrl+C).
UI.CopyDetails()
local techWrites = d3.tech.edit._writes
for _, b in pairs(ns3.Capture.buckets) do b.tokens = b.rate end
WoW.stack = stackAt("OtherAddon", "Other.lua", 3)
WoW.raise("unrelated while copying details")
drain(); WoW.tick(0)
eq(d3.tech.edit._writes, techWrites, "an unrelated capture: the copy isn't written again")
check(d3.tech.edit._highlighted, "the selection is kept")
WoW.stack = stackAt("TestAddon", "Core.lua", 12)
for _, b in pairs(ns3.Capture.buckets) do b.tokens = b.rate end
WoW.raise("Interface/AddOns/TestAddon/Core.lua:12: Vexa Thornby's bag on Realm Nine is nil")
drain(); WoW.tick(0)
check(d3.tech.edit._writes > techWrites, "a repeat of this problem: its copy is rewritten")
check(d3.tech.edit._highlighted, "and selected again, as the hint says")
-- ...but only while the box has the keyboard: after Escape, a repeat doesn't take it back (Codex, #67).
d3.tech.edit:GetScript("OnEscapePressed")(d3.tech.edit)
techWrites = d3.tech.edit._writes
for _, b in pairs(ns3.Capture.buckets) do b.tokens = b.rate end
WoW.raise("Interface/AddOns/TestAddon/Core.lua:12: Vexa Thornby's bag on Realm Nine is nil")
drain(); WoW.tick(0)
check(d3.tech.edit._writes > techWrites, "after Escape, a repeat still updates the copy")
check(not d3.tech.edit._focus, "but doesn't take the keyboard back")
check(not d3.tech.edit._highlighted, "nor select it")
UI.CopyDetails()
check(d3.tech.edit._focus and d3.tech.edit._highlighted, "Copy details still gives it the keyboard, selected")
copied = d3.tech.edit._text
fire(d3.sections.tech.header)                  -- closed: back to the evidence as stored
fire(d3.sections.tech.header)
check(d3.tech.edit._text:find("Vexa Thornby", 1, true), "closing and opening again shows it as stored")
eq(d3.copyHint:GetText(), UI.TEXT.asStored, "with its note")
-- An older sample (its character not noted): the copy says what may remain.
Store.Get(vexaId).first[1].by = nil
UI.CopyDetails()
check(d3.copyHint:GetText():find(UI.TEXT.characterUnknown, 1, true), "an older sample: the hint says a name may remain")
-- ...and the Copy step says it beside the text, for each format (Codex, #64).
RUI.OpenCopy(vexaId)
for i, fmt in ipairs(RUI.FORMATS) do
    fire(rv.formats.buttons[i])
    check(rv.copyNote:IsShown(), fmt.key .. ": the older-history warning is beside the copy")
    eq(rv.copyNote:GetText(), RUI.TEXT.characterUnknown, fmt.key .. ": its text")
end
RUI.Back()
UI.state.view = "problems"; UI.Refresh()
-- Without locals, the hint doesn't claim any.
for _, s in ipairs(Store.Get(vexaId).first) do s.locals = { unavailable = true, reason = "off" } end
for _, s in ipairs(Store.Get(vexaId).last) do s.locals = { unavailable = true, reason = "off" } end   -- the repeat above (#52)
UI.CopyDetails()
check(not d3.copyHint:GetText():find("local variables", 1, true), "no locals: not said")

check(Kit.checkMethods({}) > 0, "the copy flow's calls are methods of the real widgets")
done("test_ui")
