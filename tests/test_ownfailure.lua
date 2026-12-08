-- #56: Bugsy's own failures are Bugsy's to report. A failure in a Bugsy file is attributed
-- to Bugsy, even above another addon's caller; Bugsy's capture plumbing above someone else's
-- failure changes nothing; and the player can choose Bugsy in the manual form, with its own
-- version and destination.
dofile("tests/wow_stubs.lua")
dofile("tests/harness.lua")

local BUGSY_URL = "https://github.com/Spotnick2/Bugsy"
local function bugsyEntry()
    for _, a in ipairs(WoW.addons) do if a.name == "!Bugsy" then return a end end
end
bugsyEntry().meta["X-Website"] = BUGSY_URL      -- as the real TOC has it
WoW.addons[#WoW.addons + 1] = { name = "Blizzard_Thing", title = "Blizzard Thing", loaded = true, meta = {} }

local ns = loadAddon()
local Attr, Sig, Store, M, Report, UI, ReportUI =
    ns.Attribution, ns.Signature, ns.Store, ns.Model, ns.Report, ns.UI, ns.ReportUI

local function at(addon, file, ln)
    return ("[Interface/AddOns/%s/%s]:%d: in function <Interface/AddOns/%s/%s:%d>"):format(addon, file, ln, addon, file, ln - 1)
end
local function attribute(stack, message)
    return Attr.attribute({ kind = "error", message = message or "m", stack = stack })
end

------------------------------------------------------------
-- Fixture 1: a genuine Bugsy failure above another addon's caller
------------------------------------------------------------
local OWN_MSG = "Interface/AddOns/!Bugsy/UI.lua:120: attempt to index field 'rows' (a nil value)"
local genuine = at("!Bugsy", "UI.lua", 120) .. "\n" .. at("!Bugsy", "Widgets.lua", 40) .. "\n"
    .. at("OtherAddon", "Core.lua", 33) .. "\n[C]: ?"
local a = attribute(genuine, OWN_MSG)
eq(a.suspect and a.suspect.addon, "!Bugsy", "a failure in UI.lua is Bugsy's, not its caller's")
eq(a.suspect and a.suspect.confidence, "medium", "with the usual confidence: the first addon frame")
eq(a.suspect and a.suspect.evidence[1], "heuristic: first addon frame from the top of the stack", "and the usual evidence")
eq(#a.inStack, 2, "both addons in the stack")
eq(a.inStack[1].folder, "!Bugsy", "Bugsy first")
eq(a.inStack[2].folder, "OtherAddon", "then the caller, kept as evidence")

-- Bugsy's own code calling into Blizzard's, which raised: Bugsy is the first addon frame.
local intoBlizzard = at("Blizzard_Thing", "Thing.lua", 8) .. "\n" .. at("!Bugsy", "Report.lua", 400) .. "\n[C]: ?"
eq(attribute(intoBlizzard).suspect.addon, "!Bugsy", "a bad call from Report.lua into Blizzard's code: Bugsy")

-- The plumbing run, then a genuine Bugsy frame: the frame below the plumbing is Bugsy's.
local plumbThenOwn = at("!Bugsy", "Capture.lua", 344) .. "\n[C]: in function 'pcall'\n" .. genuine
eq(attribute(plumbThenOwn).suspect.addon, "!Bugsy", "past the plumbing, a Bugsy file counts")

-- Capture.lua is plumbing only at the top: lower down it is Bugsy taking part.
local captureBelow = at("Blizzard_Thing", "Thing.lua", 8) .. "\n" .. at("!Bugsy", "Capture.lua", 600) .. "\n"
    .. at("OtherAddon", "Core.lua", 33) .. "\n[C]: ?"
eq(attribute(captureBelow).suspect.addon, "!Bugsy", "Capture.lua below a Blizzard frame is not plumbing")

------------------------------------------------------------
-- Fixture 2: Bugsy's capture plumbing above another addon's failure
------------------------------------------------------------
local external = at("X", "f.lua", 12) .. "\n" .. at("Caller", "c.lua", 20) .. "\n[C]: ?"
-- a level that lands short: the handler's body, its pcall, the handler, the error call
local plumbed = at("!Bugsy", "Capture.lua", 344) .. "\n[C]: in function 'pcall'\n"
    .. at("!Bugsy", "Capture.lua", 466) .. "\n[C]: in function 'error'\n" .. external
local b, bare = attribute(plumbed), attribute(external)
eq(b.suspect and b.suspect.addon, "X", "the plumbing is skipped: the failing addon is the suspect")
eq(b.suspect.confidence, bare.suspect.confidence, "the same confidence as without the plumbing")
eq(b.suspect.evidence[1], bare.suspect.evidence[1], "the same evidence")
eq(#b.suspect.evidence, #bare.suspect.evidence, "nothing added")
-- inStack is as it was before #56: every frame, the plumbing's folder included
eq(#b.inStack, 3, "inStack keeps every addon frame")
eq(b.inStack[1].folder, "!Bugsy", "the plumbing's folder, as before")
eq(b.inStack[2].folder, "X", "then the failing addon")
-- the grouping identifiers don't move
local e1, g1 = Sig.compute("error", "m", plumbed)
local e2, g2 = Sig.compute("error", "m", external)
eq(e1, e2, "the exact signature is the bare stack's")
eq(g1, g2, "and the group")
-- only plumbing, then Blizzard: nobody (as before #56)
local onlyPlumbing = at("!Bugsy", "Capture.lua", 344) .. "\n[C]: in function 'pcall'\n" .. at("Blizzard_Thing", "Thing.lua", 8)
eq(attribute(onlyPlumbing).suspect, nil, "plumbing above Blizzard's code: no suspect")
-- the event path: the plumbing and a named addon
local ev = Attr.attribute({ kind = "blocked", stack = onlyPlumbing, actionAddon = "TestAddon" })
eq(ev.suspect and ev.suspect.addon, "TestAddon", "an action blocked: the named addon, never Bugsy")

------------------------------------------------------------
-- Through capture: the problem, its draft and its report
------------------------------------------------------------
local function problemTitled(prefix)
    for _, p in ipairs(problems(ns)) do if p.title:sub(1, #prefix) == prefix then return p end end
end

WoW.stack = genuine
WoW.raise(OWN_MSG)
drain()
local p = problemTitled("Interface/AddOns/!Bugsy/UI.lua:120")
check(p ~= nil, "Bugsy's own failure is in the list")
eq(M.AddonOf(p), "!Bugsy", "attributed to Bugsy")
eq(M.AddonLabel(p), "Bugsy", "shown by its title")
local d = M.NewDraft("problem", p.id)
eq(d.addon, "!Bugsy", "the draft starts on Bugsy")
local r = Report.ForProblem(p, { addon = d.addon })
eq(r.destination.known, true, "the report knows where to go")
eq(r.destination.url, BUGSY_URL, "Bugsy's own page, from its TOC")
eq(r.addons[1] and r.addons[1].name, "!Bugsy", "the report's addon is Bugsy")
eq(r.addons[1] and r.addons[1].version, "dev", "with its version")

WoW.stack = plumbed
WoW.raise("Interface/AddOns/X/f.lua:12: an external failure")
drain()
local q = problemTitled("Interface/AddOns/X/f.lua:12")
check(q ~= nil, "the external failure is in the list")
eq(M.AddonOf(q), "X", "and stays the failing addon's")

------------------------------------------------------------
-- The manual form: Bugsy is a choice
------------------------------------------------------------
local choices = M.AddonChoices()
local bugsy, blizzard
for _, c in ipairs(choices) do
    if c.name == "!Bugsy" then bugsy = c end
    if c.name == "Blizzard_Thing" then blizzard = c end
end
check(bugsy ~= nil, "Bugsy is in the picker")
eq(bugsy and bugsy.title, "Bugsy", "under its title")
eq(bugsy and bugsy.version, "dev", "with its own version")
eq(blizzard, nil, "Blizzard's own addons still aren't")
local inc = M.AddonChoices("!Bugsy")
local n = 0
for _, c in ipairs(inc) do if c.name == "!Bugsy" then n = n + 1 end end
eq(n, 1, "included once when it is also the problem's addon")

local function fire(btn) btn:GetScript("OnClick")(btn, "LeftButton") end
local function typeIn(field, text)
    field.edit:SetText(text)
    field.edit:GetScript("OnTextChanged")(field.edit, true)
end
UI.Toggle()
ReportUI.OpenManual()
local v = ReportUI.view()
local dr = UI.state.draft
fire(v.picker)
typeIn(v.pickerSearch, "bugsy")
eq(#v.pickerChoices, 1, "searching 'bugsy' finds it")
eq(v.pickerChoices[1] and v.pickerChoices[1].name, "!Bugsy", "Bugsy itself")
fire(v.pickerRows[1])
eq(dr.addon, "!Bugsy", "chosen explicitly")
typeIn(v.describe, "The list stays empty after a reload")
fire(v.right); fire(v.right)
local out = M.Render(dr)
eq(out.destination.url, BUGSY_URL, "the manual report goes to Bugsy's page")
check(v.destBox:IsShown() and v.destBox.edit:GetText() == BUGSY_URL, "and the window shows it")
check(out.markdown and out.markdown:find("The list stays empty after a reload", 1, true), "with the player's answer")
check(out.json and out.json:find('"name":"!Bugsy"', 1, true), "the JSON names Bugsy")

done("test_ownfailure")
