-- Signatures and the store (DESIGN §4): grouping, samples, caps, mutes, sessions.
dofile("tests/wow_stubs.lua")
dofile("tests/harness.lua")

local ns = loadAddon()
local Sig, Store, C = ns.Signature, ns.Store, ns.Capture
Store.MAX_NEW_PER_SESSION = math.huge   -- the cap has its own test at the end

local function rec(message, stack, extra)
    local r = { kind = "error", tier = "full", provider = "native", stackOrigin = "error",
        message = message, stack = stack or stackAt("TestAddon", "Core.lua", 10), at = WoW.clock,
        key = message and Sig.messageKey("error", message) }
    for k, v in pairs(extra or {}) do r[k] = v end
    Store.record(r)
end
local function byTitle(t)
    for _, p in ipairs(Store.List("all", true)) do if p.title == t then return p end end
end

-- Signatures ---------------------------------------------------------------------
local _, g1 = Sig.compute("error", "attempt to index field 'x' (a nil value) at 3", "A/a.lua:1: x")
local _, g2 = Sig.compute("error", "attempt to index field 'x' (a nil value) at 4", "A/a.lua:1: x")
check(g1 ~= g2, "messages differing only in a number stay distinct")
local _, a1 = Sig.compute("error", "bad table: 0000021A3F2B0C10", stackAt("A", "a.lua", 1))
local _, a2 = Sig.compute("error", "bad table: 00000F00BA4D1234", stackAt("A", "a.lua", 1))
eq(a1, a2, "the same error at two table addresses merges")
eq(Sig.addressless("table: expected"), "table: expected", "ordinary text is not normalised")
eq(Sig.addressless("at 0x7ffd1234abcd"), "at 0x?", "a 0x address is")
local full = stackAt("A", "a.lua", 1, "Interface/AddOns/A/b.lua:20: in function x")
local top = {}
for line in full:gmatch("[^\n]+") do top[#top + 1] = line end
local e1, s1 = Sig.compute("error", "m", full)
local e2, s2 = Sig.compute("error", "m", table.concat(top, "\n", 1, math.min(#top, 12)))
eq(e1, e2, "a top capture and a full one give the same exact signature")
eq(s1, s2, "and the same group")
eq(Sig.location('[string "@Interface/AddOns/A/x.lua"]:7: in main chunk'), "A/x.lua:7", "a file chunk is a location")
eq(Sig.location('[string "return 1 +"]:1: unexpected symbol'), nil, "a code chunk is not")
eq(Sig.location("[C]: in function 'error'"), nil, "a C frame is not")
eq(#Sig.lines("[C]: ?\n(tail call): ?\nA/a.lua:1: x"), 1, "C and tail-call lines are skipped")

-- One bug from three callers is one problem with three call paths.
for i = 1, 3 do
    rec("Interface/AddOns/TestAddon/Util.lua:5: boom",
        stackAt("TestAddon", "Util.lua", 5, ("Interface/AddOns/Caller%d/c.lua:%d: in function f"):format(i, i)))
end
local p = byTitle("Interface/AddOns/TestAddon/Util.lua:5: boom")
eq(p.count, 3, "three occurrences, one problem")
eq(#p.callPaths, 3, "three call paths")

-- Past 20 call paths: the report gives the distinct paths kept and says there are
-- more, never the occurrences on the unkept ones (Codex, PR #2).
local boom = "Interface/AddOns/TestAddon/Util.lua:5: boom"
for i = 4, 21 do rec(boom, stackAt("TestAddon", "Util.lua", 5, ("Interface/AddOns/Caller%d/c.lua:%d: in function f"):format(i, i))) end
for _ = 1, 50 do rec(boom, stackAt("TestAddon", "Util.lua", 5, "Interface/AddOns/Caller21/c.lua:21: in function f")) end
p = byTitle(boom)
eq(#p.callPaths, 20, "twenty call paths kept")
local rp = ns.Report.ForProblem(p).problem
eq(rp.callPaths, 20, "the report counts distinct paths kept, not occurrences")
eq(rp.callPathsMore, true, "and says more were seen")
check(ns.UI.Details(p):find("more than 20 call paths", 1, true), "the details say so too")

-- #57: call paths follow the stack, not the raw message. Two object addresses through one
-- stack, then the same fault through a genuinely different caller: one problem, two paths.
local addrStackA = stackAt("TestAddon", "Grid.lua", 7, "Interface/AddOns/CallerA/a.lua:3: in function f")
local addrStackB = stackAt("TestAddon", "Grid.lua", 7, "Interface/AddOns/CallerB/b.lua:9: in function g")
local addr1 = "Interface/AddOns/TestAddon/Grid.lua:7: bad cell table: 0000021A3F2B0C10"
local addr2 = "Interface/AddOns/TestAddon/Grid.lua:7: bad cell table: 00000F00BA4D1234"
local addr3 = "Interface/AddOns/TestAddon/Grid.lua:7: bad cell table: 000001234ABCDEF0"
rec(addr1, addrStackA)
rec(addr2, addrStackA)
local grid = byTitle(addr1)
eq(#grid.callPaths, 1, "#57: two addresses through one stack: one call path")
rec(addr3, addrStackB)
local groups = 0
for _, q in ipairs(Store.List("all", true)) do if q.title:find("bad cell table", 1, true) then groups = groups + 1 end end
eq(groups, 1, "#57: one problem after the three")
eq(grid.count, 3, "#57: three occurrences")
eq(#grid.callPaths, 2, "#57: two call paths: the second caller is the only new one")
local _, wantGroup = Sig.compute("error", addr1, addrStackA)
eq(grid.id, wantGroup, "#57: the group (and mute) id is unchanged")
local e1 = Sig.compute("error", addr1, addrStackA)
eq(grid.first[1].exactSignature, e1, "#57: a sample keeps its exact signature")
eq(grid.first[2].message, addr2, "#57: and its raw message, address included")
check(grid.first[1].exactSignature ~= grid.first[2].exactSignature, "#57: the two samples' exact signatures still differ")
eq(grid.pathAlgo, Sig.PATH_ALGO, "#57: a new problem says how its paths are keyed")
-- Many addresses from one caller never reach "more than 20".
for i = 1, 25 do rec(("Interface/AddOns/TestAddon/Grid.lua:7: bad cell table: %016X"):format(0x10000000 + i), addrStackA) end
eq(#grid.callPaths, 2, "#57: 25 more addresses, the same two paths")
eq(grid.callPathsOverflow, nil, "#57: and no overflow")
check(not ns.UI.Details(grid):find("more than", 1, true), "#57: the details don't say more than 20")
local withAddr = stackAt("TestAddon", "Grid.lua", 7, "Interface/AddOns/CallerA/a.lua:3: in function <table: 0000021A3F2B0C10>")
local otherAddr = stackAt("TestAddon", "Grid.lua", 7, "Interface/AddOns/CallerA/a.lua:3: in function <table: 00000F00BA4D1234>")
eq(Sig.path("error", withAddr), Sig.path("error", otherAddr), "#57: the path ignores an address in a stack line")
check(Sig.path("error", addrStackA) ~= Sig.path("error", addrStackB), "#57: and tells two callers apart")
check(Sig.path("error", nil) == Sig.path("error", nil) and Sig.path("error", nil) ~= Sig.path("warning", nil),
    "#57: no stack is one path a kind")

-- Samples: first 2 kept, last 3 a ring, the rest counted.
Store.Clear("all")
for i = 1, 9 do WoW.clock = WoW.clock + 1; rec("sampled", nil, { uptime = i }) end
p = byTitle("sampled")
eq(#p.first, 2, "two first samples")
eq(#p.last, 3, "three last samples")
eq(p.first[1].uptime, 1, "the first is the first")
eq(p.last[3].uptime, 9, "the last is the latest")
eq(p.sampledOut, 4, "four counted, not kept")

-- Cap and eviction: 10 000 unique errors keep 300, evictions counted.
Store.Clear("all")
local db = Store.db()
db.stats.evicted = 0
for i = 1, 10000 do WoW.clock = WoW.clock + 1; rec("unique " .. i) end
eq(db.problemCount, 300, "the store stays at its cap")
eq(db.stats.evicted, 9700, "every eviction is counted")
check(byTitle("unique 10000") and not byTitle("unique 9700"), "the oldest went first")

-- All muted: the oldest muted goes, its mute is kept, and it comes back muted.
Store.Clear("all", true)
for i = 1, 300 do WoW.clock = WoW.clock + 1; rec("muted " .. i) end
-- mute oldest first, each a second later: "muted 1" holds the oldest mute, so 299 newer ones
-- push it out of the 200-entry list and only the eviction can put it back
for i = 1, 300 do WoW.clock = WoW.clock + 1; Store.SetMuted(byTitle("muted " .. i).id, true) end
check(not db.mutes[byTitle("muted 1").id], "muted 1 has left the mute list before the eviction")
local oldestId = byTitle("muted 1").id
WoW.clock = WoW.clock + 1
rec("newcomer")
check(not byTitle("muted 1"), "the oldest muted problem was evicted")
check(db.mutes[oldestId], "its signature is still in the mute list")
check(db.muteCount <= Store.MAX_MUTES, "the mute list stays bounded")
WoW.clock = WoW.clock + 1
rec("muted 1")
eq(byTitle("muted 1").muted, true, "it comes back muted")

-- Sessions: {1,2,4} and {1,3,4}; in session 4 only the second was in the previous one.
Store.Clear("all", true)
local function inSessions(title, sessions)
    for _, s in ipairs(sessions) do db.session = s; rec(title) end
end
inSessions("A", { 1, 2, 4 })
inSessions("B", { 1, 3, 4 })
db.session = 4
local prev = Store.List("previous", true)
eq(#prev, 1, "one problem in the previous session")
eq(prev[1].title, "B", "the one seen in session 3")
eq(#Store.List("session", true), 2, "both in this session")
eq(byTitle("A").sessionCount, 3, "sessions counted")
check(#byTitle("A").recentSessions <= 3, "recent sessions bounded")

-- Count-tier: one match this session gets unconfirmed repeats; none or two go to suppressed.
Store.Clear("all", true)
rec("counted")
Store.count("error", Sig.messageKey("error", "counted"), 5)
eq(byTitle("counted").unconfirmedRepeats, 5, "unconfirmed repeats on the one match")
eq(byTitle("counted").count, 1, "never added to the count")
local before = C.state.stats.suppressed.error
Store.count("error", Sig.messageKey("error", "nothing like it"), 3)
eq(C.state.stats.suppressed.error, before + 3, "no match: suppressed")

-- Clearing.
eq(Store.Clear(byTitle("counted").id), 1, "one problem cleared")
eq(#Store.List("all", true), 0, "nothing left")

-- A malformed saved table loads; the bad parts are dropped and counted.
WoW.reset()
local bad = {
    format = 1, session = 7, sourceId = "zz", settings = "nope",
    problems = { good = nil, ["x"] = { id = "x" }, [5] = {}, y = "string" },
    mutes = { a = "no", b = 5 },
}
local ns2 = loadAddon({ db = bad })
local d2 = ns2.Store.db()
eq(d2.session, 8, "the session moves on")
eq(d2.stats.dropped, 3, "three malformed problems dropped")
eq(d2.problemCount, 0, "none kept")
check(#d2.sourceId == 16, "a bad source id is replaced")
eq(d2.settings.locals, false, "settings rebuilt")
eq(d2.muteCount, 1, "one valid mute kept")
WoW.reset()
local ns3 = loadAddon({ db = "garbage" })
eq(ns3.Store.db().format, 1, "a non-table saved value starts fresh")

-- A kept problem with damaged nested fields is rebuilt, so the window, a repeat
-- and a report all still work (Codex, PR #2).
local damagedMsg = "Interface/AddOns/TestAddon/Core.lua:9: damaged later"
local function damagedRec(S)
    S.record({ kind = "error", tier = "full", provider = "native", stackOrigin = "error", message = damagedMsg,
        stack = stackAt("TestAddon", "Core.lua", 9), at = WoW.clock, key = ns3.Signature.messageKey("error", damagedMsg) })
end
damagedRec(ns3.Store)
local saved = BugsyDB
local did = next(saved.problems)
local dp = saved.problems[did]
dp.callPaths = nil
dp.recentSessions = "x"
dp.addons = { { name = 5 }, { name = "TestAddon", versions = { ["1.2.3"] = "many", ["1.2.4"] = 2 } } }
dp.first = { 42, dp.first[1] }
dp.first[2].provider = {}
dp.first[2].message = { text = {} }
dp.first[2].versions = { TestAddon = {} }
dp.last = "nope"
dp.attribution = { suspect = { addon = {} } }
dp.sessionCount = -1
dp.callPathsPartial = "yes"
WoW.reset()
local ns5 = loadAddon({ db = saved })
local q = ns5.Store.Get(did)
check(q, "a problem with damaged nested fields is kept")
eq(#q.callPaths, 0, "missing call paths rebuilt empty")
eq(#q.recentSessions, 0, "a non-table session list rebuilt")
eq(#q.addons, 1, "an addon entry without a name dropped")
eq(q.addons[1].versions["1.2.3"], nil, "a version with a non-number count dropped")
eq(q.addons[1].versionCount, 1, "the version count recomputed")
eq(#q.first, 1, "a sample that is not a table dropped")
eq(q.first[1].provider, nil, "a non-string provider dropped")
eq(q.first[1].message.reason, "damaged", "a damaged message becomes a marker")
eq(next(q.first[1].versions), nil, "a non-string captured version dropped")
eq(#q.last, 0, "a non-table ring rebuilt")
eq(q.attribution, nil, "a damaged attribution dropped (the next occurrence reads it again)")
eq(q.sessionCount, 1, "a bad session count reset")
eq(q.callPathsPartial, nil, "#57: a junk lower-bound flag dropped")
local okD, details = pcall(ns5.UI.Details, q)
check(okD, "the window shows it: " .. tostring(not okD and details or ""))
damagedRec(ns5.Store)
eq(q.count, 2, "a repeat records")
eq(#q.callPaths, 1, "with its call path")
check(q.attribution and q.attribution.suspect, "and a fresh attribution")
local okR, md = pcall(ns5.Report.Render, ns5.Report.ForProblem(q))
check(okR and md, "and a report renders: " .. tostring(not okR and md or ""))

-- #51 (Codex on #79): a suspect's `from` has one value, "named"; anything else is dropped at
-- load and the suspect stays Bugsy's reading.
local function fromRec(S, msg)
    S.record({ kind = "error", tier = "full", provider = "native", stackOrigin = "error", message = msg,
        stack = stackAt("TestAddon", "Core.lua", 7), at = WoW.clock, key = ns5.Signature.messageKey("error", msg) })
end
fromRec(ns5.Store, "Interface/AddOns/TestAddon/Core.lua:7: from kept")
fromRec(ns5.Store, "Interface/AddOns/TestAddon/Core.lua:7: from junk")
local savedFrom, idKept, idJunk = BugsyDB
for id, sp in pairs(savedFrom.problems) do
    if sp.title and sp.title:find("from kept", 1, true) then idKept = id; sp.attribution.suspect.from = "named" end
    if sp.title and sp.title:find("from junk", 1, true) then idJunk = id; sp.attribution.suspect.from = "maybe" end
end
check(idKept and idJunk, "#51: two saved suspects")
WoW.reset()
local ns6 = loadAddon({ db = savedFrom })
eq(ns6.Store.Get(idKept).attribution.suspect.from, "named", "#51: `from = named` is kept at load")
eq(ns6.Store.Get(idJunk).attribution.suspect.from, nil, "#51: any other `from` is dropped")
check(ns6.Store.Get(idJunk).attribution.suspect.addon == "TestAddon", "#51: the suspect itself stays")

-- #57: problems saved before paths followed the stack. Their old keys held the raw message and
-- can't be converted: rebuilt from the kept samples, a lower bound when the old record held
-- more than that rebuilds, once.
WoW.reset()
local nsOld = loadAddon()
nsOld.Store.MAX_NEW_PER_SESSION = math.huge
local function oldRec(S, message, stack)
    S.record({ kind = "error", tier = "full", provider = "native", stackOrigin = "error", message = message,
        stack = stack, at = WoW.clock, key = nsOld.Signature.messageKey("error", message) })
end
local oldA = stackAt("TestAddon", "Old.lua", 4, "Interface/AddOns/CallerA/a.lua:3: in function f")
local oldB = stackAt("TestAddon", "Old.lua", 4, "Interface/AddOns/CallerB/b.lua:9: in function g")
local oldC = stackAt("TestAddon", "Old.lua", 4, "Interface/AddOns/CallerC/c.lua:5: in function h")
oldRec(nsOld.Store, "Interface/AddOns/TestAddon/Old.lua:4: old two paths table: 0000021A3F2B0C10", oldA)
oldRec(nsOld.Store, "Interface/AddOns/TestAddon/Old.lua:4: old two paths table: 00000F00BA4D1234", oldA)
oldRec(nsOld.Store, "Interface/AddOns/TestAddon/Old.lua:4: old two paths table: 000001234ABCDEF0", oldB)
oldRec(nsOld.Store, "Interface/AddOns/TestAddon/Old.lua:4: old one path table: 0000021A3F2B0C10", oldA)
oldRec(nsOld.Store, "Interface/AddOns/TestAddon/Old.lua:4: old one path table: 00000F00BA4D1234", oldA)
oldRec(nsOld.Store, "Interface/AddOns/TestAddon/Old.lua:4: old lost path table: 0000021A3F2B0C10", oldA)
oldRec(nsOld.Store, "Interface/AddOns/TestAddon/Old.lua:4: old lost path table: 00000F00BA4D1234", oldB)
oldRec(nsOld.Store, "Interface/AddOns/TestAddon/Old.lua:4: old overflow", oldA)
oldRec(nsOld.Store, "Interface/AddOns/TestAddon/Old.lua:4: already keyed", oldA)
local oldDB = BugsyDB
local function oldNamed(S, t)
    for id, q in pairs(S.db and S.db().problems or oldDB.problems) do if q.title:find(t, 1, true) then return q, id end end
end
-- the old keys: each kept sample's exact signature, as the old rule stored them
local function oldKeys(q)
    local keys, seen = {}, {}
    for _, list in ipairs({ q.first, q.last }) do
        for _, s in ipairs(list) do
            if not seen[s.exactSignature] then seen[s.exactSignature] = true; keys[#keys + 1] = s.exactSignature end
        end
    end
    return keys
end
local two, twoId = oldNamed(nsOld.Store, "old two paths")
two.pathAlgo, two.callPaths = nil, oldKeys(two)                    -- three exact keys: one per address
eq(#two.callPaths, 3, "#57: the old rule counted three paths for two callers")
local one, oneId = oldNamed(nsOld.Store, "old one path")
one.pathAlgo, one.callPaths = nil, oldKeys(one)                    -- two addresses, one caller
local lost, lostId = oldNamed(nsOld.Store, "old lost path")
lost.pathAlgo, lost.callPaths = nil, oldKeys(lost)
lost.callPaths[#lost.callPaths + 1] = "an old key no kept sample has"   -- its sample since dropped
local over, overId = oldNamed(nsOld.Store, "old overflow")
over.pathAlgo, over.callPaths, over.callPathsOverflow = nil, oldKeys(over), 4
local keyed, keyedId = oldNamed(nsOld.Store, "already keyed")
keyed.callPaths = { "kept as it is" }
WoW.reset()
local nsNew = loadAddon({ db = oldDB })
local P = nsNew.Signature
local two2 = nsNew.Store.Get(twoId)
eq(#two2.callPaths, 2, "#57: an old problem's paths rebuilt from its samples: two")
eq(two2.callPaths[1], P.path("error", oldA), "#57: keyed by the stack")
eq(two2.callPaths[2], P.path("error", oldB), "#57: the second caller")
eq(two2.callPathsPartial, nil, "#57: every old key has its sample kept: complete, not a lower bound")
eq(two2.pathAlgo, P.PATH_ALGO, "#57: and it says how its paths are keyed now")
check(nsNew.UI.Details(two2):find("Reached by 2 call paths", 1, true), "#57: the details say 2")
eq(nsNew.Report.ForProblem(two2).problem.callPathsPartial, nil, "#57: and the report no lower bound")
local one2 = nsNew.Store.Get(oneId)
eq(#one2.callPaths, 1, "#57: two old keys from two addresses through one caller: one path")
eq(one2.callPathsPartial, nil, "#57: both samples kept: not a lower bound (Codex on #73)")
check(not nsNew.UI.Details(one2):find("call path", 1, true), "#57: one known path: no line")
local lost2 = nsNew.Store.Get(lostId)
eq(#lost2.callPaths, 2, "#57: an old key without its sample: the kept ones rebuilt")
eq(lost2.callPathsPartial, true, "#57: and a lower bound")
eq(nsNew.Report.ForProblem(lost2).problem.callPathsPartial, true, "#57: the report says it")
check(nsNew.UI.Details(lost2):find("Reached by at least 2 call paths", 1, true), "#57: the details say at least")
local over2 = nsNew.Store.Get(overId)
eq(over2.callPathsOverflow, nil, "#57: an old overflow is dropped")
eq(over2.callPathsPartial, true, "#57: and makes it a lower bound")
local overText = nsNew.UI.Details(over2)
check(overText:find("Reached by at least 1 call path", 1, true) and not overText:find("1 call paths", 1, true),
    "#57: one recovered path: at least 1 (Codex on #73)")
eq(nsNew.Store.Get(keyedId).callPaths[1], "kept as it is", "#57: a problem keyed by this rule is left alone")
oldRec(nsNew.Store, "Interface/AddOns/TestAddon/Old.lua:4: old two paths table: 0000000000ABCDEF", oldA)
eq(#two2.callPaths, 2, "#57: a later repeat through a known caller adds no path")
oldRec(nsNew.Store, "Interface/AddOns/TestAddon/Old.lua:4: old two paths table: 0000000000ABCDE0", oldC)
eq(#two2.callPaths, 3, "#57: a new caller adds one")
local saved2 = BugsyDB
WoW.reset()
local nsAgain = loadAddon({ db = saved2 })
eq(#nsAgain.Store.Get(twoId).callPaths, 3, "#57: rebuilt once: the next load keeps the paths")

-- Frame lines in the shapes measured on Forever (Fable review, finding 1) -----------------
local P = ns3.Signature
local function loc(line) return P.location(line) end
eq(loc("[Interface/AddOns/X/f.lua]:12: in function <Interface/AddOns/X/f.lua:10>"), "X/f.lua:12",
    "the first path: where the line ran, not where the function was defined")
eq(loc("[Interface/AddOns/X/f.lua]:12: in function 'DoThing'"), "X/f.lua:12", "a named function")
eq(loc("[Priestly/Libs/LibGroupBuffs-1.0/UI.lua]:172: in function <...UI.lua:170>"),
    "Priestly/Libs/LibGroupBuffs-1.0/UI.lua:172", "a path without Interface/AddOns, a shortened second path")
eq(loc("[Priestly/Libs/LibGroupBuffs-1.0/UI.lua]:763"), "Priestly/Libs/LibGroupBuffs-1.0/UI.lua:763", "a bare frame")
eq(loc("Interface/AddOns/X/f.lua:12: in function <Interface/AddOns/X/f.lua:10>"), "X/f.lua:12", "unbracketed")
eq(loc("[...ce/AddOns/X/f.lua]:5: in function x"), "X/f.lua:5", "a shortened path that still shows AddOns/")
eq(loc("[...f.lua]:5: in function x"), nil, "a shortened path that hides the folder is not a location")
eq(loc('[string "@Interface/AddOns/A/x.lua"]:7: in main chunk'), "A/x.lua:7", "a file chunk")
eq(loc('[string "return 1 +"]:1: in main chunk'), nil, "a code chunk is not")

-- One bug in a named function reached from three callers: ONE problem.
local S4 = ns3.Store
S4.MAX_NEW_PER_SESSION = math.huge
for i = 1, 3 do
    S4.record({ kind = "error", tier = "full", provider = "native", stackOrigin = "error", at = WoW.clock,
        message = "Interface/AddOns/X/f.lua:12: attempt to call a nil value",
        stack = "[Interface/AddOns/X/f.lua]:12: in function 'DoThing'\n"
            .. ("[Interface/AddOns/Caller%d/c.lua]:%d: in function <Interface/AddOns/Caller%d/c.lua:%d>"):format(i, 20 + i, i, 10 + i) })
end
local three = 0
for _, q in ipairs(S4.List("all", true)) do if q.title:find("attempt to call a nil value", 1, true) then three = three + 1 end end
eq(three, 1, "three callers, one problem")

-- Our own leading frames never change a signature.
local plain = "[Interface/AddOns/X/f.lua]:12: in function 'DoThing'\n[C]: ?"
local withOwn = "[Interface/AddOns/!Bugsy/Capture.lua]:250: in function <Interface/AddOns/!Bugsy/Capture.lua:240>\n"
    .. "[C]: in function 'pcall'\n" .. plain
local ea, ga = P.compute("error", "m", plain)
local eb, gb = P.compute("error", "m", withOwn)
eq(ea, eb, "a leading run of Bugsy frames is skipped (exact)")
eq(ga, gb, "and the group")
local suspect = ns3.Attribution.attribute({ kind = "error", message = "m", stack = withOwn }).suspect
eq(suspect.addon, "X", "attribution skips Bugsy too")

-- The per-session cap on new problems.
S4.Clear("all", true)
S4.MAX_NEW_PER_SESSION = 5
S4.sessionNew = 0
for i = 1, 8 do S4.record({ kind = "error", tier = "full", message = "capped " .. i, stack = plain, at = WoW.clock }) end
eq(#S4.List("all", true), 5, "at most 5 new problems this session")
eq(S4.db().stats.newCapped, 3, "the rest counted as capped")
S4.record({ kind = "error", tier = "full", message = "capped 1", stack = plain, at = WoW.clock })
-- Exactly +1 (the pause probe's marker relies on it, Codex PR #17): a repeat past the cap
-- is counted on its problem, not refused as a new one.
local function countOf(msg)
    for _, p in ipairs(S4.List("all", true)) do if p.title == msg then return p.count + 0 end end
end
eq(countOf("capped 1"), 2, "an existing problem still counts past the cap")
eq(S4.db().stats.newCapped, 3, "and the repeat is not counted as capped")

-- The account's characters (#42): local bookkeeping, bounded, repaired from disk.
S4.NoteCharacter({ full = "Alia Brightwood", realm = "" })
eq(S4.character.full, "Alia Brightwood", "the character playing now")
eq(S4.character.realm, nil, "an empty realm (hidden since the hotfix) is no realm")
local before = #S4.db().characters
S4.NoteCharacter({ full = "Alia Brightwood" })
eq(#S4.db().characters, before, "seen again: not listed twice")
S4.NoteCharacter(nil); S4.NoteCharacter({ full = 42 }); S4.NoteCharacter({ full = "" })
eq(S4.character.full, "Alia Brightwood", "junk identities are ignored")
for i = 1, S4.MAX_CHARACTERS + 5 do WoW.clock = WoW.clock + 1; S4.NoteCharacter({ full = "Alt " .. i }) end
eq(#S4.db().characters, S4.MAX_CHARACTERS, "the list is bounded")
local names = {}
for _, c in ipairs(S4.db().characters) do names[c.full] = true end
check(names["Alt " .. (S4.MAX_CHARACTERS + 5)] and not names["Alt 1"], "the least recently seen leave first")
S4.MAX_NEW_PER_SESSION = math.huge
S4.record({ kind = "error", tier = "full", message = "stamped", stack = plain, at = WoW.clock })
local stamped
for _, p in ipairs(S4.List("all", true)) do if p.title == "stamped" then stamped = p end end
eq(stamped.first[1].by.full, "Alt " .. (S4.MAX_CHARACTERS + 5), "a sample is stamped with the character playing")
local junk = S4.db()
junk.characters = { { full = "Ok Name", realm = "R" }, { full = string.rep("x", 65) }, "nope", { realm = "R" } }
stamped.first[1].by = { full = { "not a string" } }
local repaired = S4.adopt(junk)
eq(#repaired.characters, 1, "junk characters dropped on load")
local again
for _, p in pairs(repaired.problems) do if p.title == "stamped" then again = p end end
eq(again.first[1].by, nil, "a damaged 'by' is dropped: the sample's character unknown")

done("test_store")
