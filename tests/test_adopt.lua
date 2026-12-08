-- #50: a saved history is held to the live limits when it is adopted: the problem cap, in
-- eviction's own order; samples, evidence and lists to their capture caps, without cleaning
-- or copying a damaged list's excess; what was left out counted. The repaired history then
-- lists, captures and reports like any other, and loading it again changes nothing.
dofile("tests/wow_stubs.lua")
dofile("tests/harness.lua")

local ns = loadAddon()
local Store, Capture, Report = ns.Store, ns.Capture, ns.Report
local LIMIT = Capture.LIMIT

local function sample(i, extra)
    local s = { at = 1000 + i, session = 1, provider = "native", tier = "full", stackOrigin = "error",
        entry = "handler", exactSignature = ("e%02d"):format(i), count = 1, uptime = 5, observedAt = 1000 + i,
        inCombat = false, instanceType = "none", taintLog = "0", build = "71309",
        message = "Interface/AddOns/A/a.lua:1: boom " .. i,
        stack = "[Interface/AddOns/A/a.lua]:1: in function <Interface/AddOns/A/a.lua:0>",
        locals = { unavailable = true, reason = "off" }, versions = { A = "1.0" } }
    for k, v in pairs(extra or {}) do s[k] = v end
    return s
end

local function problem(id, lastSeen, extra)
    local p = { id = id, kind = "error", count = 3, title = "Interface/AddOns/A/a.lua:1: boom " .. id,
        firstSeen = 1, lastSeen = lastSeen, lastSession = 1, firstSession = 1, sessionCount = 1,
        recentSessions = { 1 }, callPaths = {}, addons = { { name = "A", versions = { ["1.0"] = 3 } } },
        first = { sample(1) }, last = { sample(2) }, sampledOut = 0 }
    for k, v in pairs(extra or {}) do p[k] = v end
    return p
end

-- n valid problems "p001".."pNNN", lastSeen = their number.
local function history(n, extra)
    local t = { format = 1, session = 4, problems = {}, mutes = {}, stats = { evicted = 0, dropped = 0 } }
    for i = 1, n do
        local id = ("p%03d"):format(i)
        t.problems[id] = problem(id, i, extra and extra(i))
    end
    return t
end

local function count(t) local n = 0; for _ in pairs(t) do n = n + 1 end; return n end

-- 301 problems: loaded at the cap ---------------------------------------------------------
local d = Store.adopt(history(301))
eq(d.problemCount, Store.MAX_PROBLEMS, "301 saved problems load as 300")
eq(count(d.problems), Store.MAX_PROBLEMS, "and the table holds 300")
eq(d.problems.p001, nil, "the oldest by lastSeen is the one left out")
check(d.problems.p002 and d.problems.p301, "the others stay")
eq(d.stats.evicted, 1, "counted as an eviction")
eq(d.stats.dropped, 0, "not as damage")

-- the next new problem evicts one and adds one: the store stays at the cap, not above it
Store.MAX_NEW_PER_SESSION = math.huge
Store.record({ kind = "error", tier = "full", provider = "native", stackOrigin = "error", at = 5000,
    message = "Interface/AddOns/B/b.lua:2: new", stack = stackAt("B", "b.lua", 2) })
eq(d.problemCount, Store.MAX_PROBLEMS, "a capture after the load keeps the cap")
eq(count(d.problems), Store.MAX_PROBLEMS, "in the table too")
eq(d.problems.p002, nil, "the live eviction takes the next oldest")

-- far over the cap: the newest 300 are kept, and only they are repaired
local big = history(1000)
local touched = 0
for i = 1, 700 do
    big.problems[("p%03d"):format(i)].first = setmetatable({}, { __index = function() touched = touched + 1 end })
end
d = Store.adopt(big)
eq(d.problemCount, 300, "1000 saved problems load as 300")
check(d.problems.p701 ~= nil and d.problems.p1000 ~= nil, "the newest are kept")
eq(d.problems.p700, nil, "the 700 oldest left out")
eq(d.stats.evicted, 700, "each one counted")
eq(touched, 0, "the problems left out are never repaired")

-- ties on lastSeen: the smaller id goes first, whatever the table's order
for _ = 1, 5 do
    local t = history(299)
    t.problems.zzz = problem("zzz", 0)
    t.problems.aaa = problem("aaa", 0)
    d = Store.adopt(t)
    check(d.problems.aaa == nil and d.problems.zzz ~= nil, "a tie: the smaller id leaves, every time")
end

-- muted problems: the oldest non-muted goes first, as live eviction does
local t = history(301)
t.problems.p001.muted = true
d = Store.adopt(t)
check(d.problems.p001 ~= nil, "a muted problem outlasts a newer non-muted one")
eq(d.problems.p002, nil, "the oldest non-muted leaves instead")
eq(d.problems.p001.muted, true, "still muted")

-- every one muted: the oldest muted goes, and its mute is kept for when it comes back
t = history(301, function() return { muted = true } end)
d = Store.adopt(t)
eq(d.problems.p001, nil, "all muted: the oldest leaves")
check(d.mutes.p001 ~= nil, "its signature stays in the mute list")
eq(d.muteCount, 1, "counted there")

-- damaged problems are dropped first; the cap applies to the valid ones
t = history(302)
t.problems.bad1 = { id = "bad1" }
t.problems.bad2 = "nope"
d = Store.adopt(t)
eq(d.stats.dropped, 2, "two damaged problems dropped")
eq(d.stats.evicted, 2, "two valid ones over the cap evicted")
eq(d.problemCount, 300, "300 kept")

-- the live eviction's tie: the smaller id too
d = Store.adopt(history(298))
d.problems.zz1 = problem("zz1", 0); d.problems.aa1 = problem("aa1", 0)
d.problemCount = 300
for k, p in pairs(d.problems) do Store._repair(p) end
Store.record({ kind = "error", tier = "full", provider = "native", stackOrigin = "error", at = 6000,
    message = "Interface/AddOns/C/c.lua:3: tie", stack = stackAt("C", "c.lua", 3) })
check(d.problems.aa1 == nil and d.problems.zz1 ~= nil, "live eviction on a tie: the smaller id leaves")

-- Samples and evidence: held to capture's limits ------------------------------------------
local firsts, lasts = {}, {}
for i = 1, 5 do firsts[i] = sample(i) end
for i = 1, 7 do lasts[i] = sample(10 + i) end
local before = 0
t = history(1)
local p = t.problems.p001
p.first, p.last, p.sampledOut = firsts, lasts, 4
p.title = string.rep("t", 500)
p.first[1].message = string.rep("m", 5000)
p.first[1].stack = string.rep("s", 10000)
p.first[1].locals = string.rep("l", 4000)
p.first[2].message = { text = string.rep("c", 9000), truncated = true, originalLength = 12000, junk = string.rep("j", 9999) }
p.first[2].stack = { restricted = true, reason = "secret", extra = { deep = { deeper = true } } }
p.first[2].locals = { unsupported = "table", payload = string.rep("x", 9999) }
p.first[2].junk = string.rep("j", 100000)
p.first[2].event = { name = "ADDON_ACTION_BLOCKED", addon = "A", func = "f", extra = string.rep("e", 9999) }
p.first[2].handled = { reporter = "A", operation = "op", blob = string.rep("b", 9999) }
p.first[2].taintLog = string.rep("9", 500)
p.first[2].instanceType = { unavailable = true, reason = "backfill", junk = string.rep("q", 999) }
local versions = {}
for i = 1, 40 do versions["Addon" .. i] = "1." .. i end
p.first[2].versions = versions
d = Store.adopt(t)
p = d.problems.p001

eq(#p.first, Store.FIRST, "the first two samples kept")
eq(p.first[1].at, 1001, "the earliest ones")
eq(#p.last, Store.LAST, "the last three kept")
eq(p.last[1].at, 1015, "the latest ones, in order")
eq(p.last[3].at, 1017, "the newest last")
eq(p.sampledOut, 4 + 3 + 4, "the samples left out are occurrences counted but not kept")
eq(#p.title, Store.TITLE_MAX, "the title cut to the cap")

local m = p.first[1].message
eq(type(m), "table", "a message longer than capture keeps is cut")
eq(#m.text, LIMIT.message, "to the message limit")
eq(m.truncated, true, "marked cut")
eq(m.originalLength, 5000, "with its length")
eq(#p.first[1].stack.text, LIMIT.stack, "the stack to its limit")
eq(#p.first[1].locals.text, LIMIT.locals, "the locals to theirs")
local c = p.first[2].message
eq(#c.text, LIMIT.message, "a cut form's text cut again")
eq(c.originalLength, 12000, "keeping the larger original length")
eq(c.junk, nil, "and only its known fields")
local mk = p.first[2].stack
check(mk.restricted == true and mk.reason == "secret" and mk.extra == nil, "a marker rebuilt from its fields")
local un = p.first[2].locals
check(un.unsupported == "table" and un.payload == nil, "an unsupported marker too")
eq(p.first[2].junk, nil, "a field nothing writes is not kept")
eq(p.first[2].event.extra, nil, "an event keeps its three fields")
eq(p.first[2].event.name, "ADDON_ACTION_BLOCKED", "and they are kept")
eq(p.first[2].handled.blob, nil, "a handled error keeps its two fields")
eq(p.first[2].handled.operation, "op", "and they are kept")
eq(p.first[2].taintLog, nil, "an overlong taintLog is not")
check(p.first[2].instanceType.unavailable == true and p.first[2].instanceType.junk == nil, "a backfill marker rebuilt")
eq(count(p.first[2].versions), Store.SAMPLE_VERSIONS, "a sample's versions held to their cap")
eq(p.first[1].inCombat, false, "a plain fact survives")
eq(p.last[1].message, "Interface/AddOns/A/a.lua:1: boom 15", "short evidence is untouched")

-- what was left out: 3 + 4 samples, 1 title, 3 long strings, 1 cut form, 16 versions
eq(d.stats.trimmed, 7 + 1 + 3 + 1 + 16, "everything left out or cut is counted in stats.trimmed")

-- A long list is never cleaned past its cap: only the entries kept are read.
local reads = {}
local function proxy(i)
    return setmetatable({}, { __index = function(_, k)
        reads[i] = true
        return sample(i)[k]
    end })
end
t = history(1)
p = t.problems.p001
p.first, p.last = {}, {}
for i = 1, 5000 do p.first[i] = proxy(i); p.last[i] = proxy(10000 + i) end
d = Store.adopt(t)
p = d.problems.p001
local readCount = 0
for _ in pairs(reads) do readCount = readCount + 1 end
eq(readCount, Store.FIRST + Store.LAST, "of 10000 saved samples only the five kept are read")
check(reads[1] and reads[2] and reads[15000] and reads[14998] and not reads[3] and not reads[14997],
    "the first two and the last three")
eq(p.sampledOut, 9995, "the rest counted as occurrences not kept")

-- mutes over their cap are counted too
t = history(1)
for i = 1, Store.MAX_MUTES + 5 do t.mutes[("m%03d"):format(i)] = i end
d = Store.adopt(t)
eq(d.muteCount, Store.MAX_MUTES, "mutes held to their cap")
eq(d.stats.trimmed, 5, "the extra mutes counted")

-- Attribution rebuilt from Attr.attribute's fields (Codex on #80): a report copies it whole,
-- so a saved extra on it, on named, on suspect or on a frame would reach the export.
WoW.reset()
local big, wide = string.rep("B", 70000), {}
for i = 1, 5000 do wide[i] = "w" .. i end
t = history(1)
local frames = {}
for i = 1, 30 do frames[i] = { folder = "F" .. i, host = i == 2 and "F1" or nil, library = i == 2 and "LibX" or nil, junk = big } end
local evidence = { "heuristic: first addon frame from the top of the stack", big }
for i = 1, 14 do evidence[#evidence + 1] = "e" .. i end
t.problems.p001.attribution = { extra = big, wide = wide, inStack = frames,
    named = { addon = "A", source = "ADDON_ACTION", blob = big },
    suspect = { addon = "A", confidence = "medium", evidence = evidence, wide = wide, nested = { deep = big }, from = big } }
local nsA = loadAddon({ db = t })
local a = nsA.Store.Get("p001").attribution
eq(a.extra, nil, "an extra key on the attribution is not kept")
eq(a.wide, nil, "nor a wide table")
eq(a.named.blob, nil, "named keeps addon and source only")
check(a.named.addon == "A" and a.named.source == "ADDON_ACTION", "and keeps them")
check(a.suspect.wide == nil and a.suspect.nested == nil, "suspect keeps its own fields only")
eq(a.suspect.from, nil, "a `from` other than \"named\" is not kept (#51's one value)")
check(a.suspect.addon == "A" and a.suspect.confidence == "medium", "and keeps them")
eq(#a.suspect.evidence, 10, "its evidence to ten lines")
eq(a.suspect.evidence[2], "e1", "an overlong evidence line dropped")
eq(#a.inStack, 20, "the stack's frames to twenty")
eq(a.inStack[1].junk, nil, "a frame keeps folder, library and host only")
check(a.inStack[2].host == "F1" and a.inStack[2].library == "LibX", "and keeps them")
r = nsA.Report.ForProblem(nsA.Store.Get("p001"))
local json, fitted = nsA.Report.Fit(r)
check(json and #json < 20000, "the report stays small: " .. tostring(json and #json))
check(not nsA.Report.EvidenceLeftOut(fitted), "its real evidence kept, not the minimal fallback")
check(not json:find("BBBB", 1, true), "none of the saved extras reach the JSON")
eq(fitted.attribution.suspect.addon, "A", "the attribution is reported")
local bad = history(1)
bad.problems.p001.attribution = { named = { addon = { "not a string" }, source = "x" }, inStack = {} }
eq(nsA.Store.adopt(bad).problems.p001.attribution, nil, "a damaged named drops the attribution, as before")

-- #79's provenance survives the rebuild (Codex on #80): a stackless blocked action named by
-- WoW (suspect.from = "named") and an error whose suspect Bugsy inferred from the stack read
-- and render the same after a reload.
WoW.reset()
local nsP = loadAddon()
nsP.Store.MAX_NEW_PER_SESSION = math.huge
WoW.stack = "[C]: in function 'Hide'\n[C]: ?"
WoW.fire("ADDON_ACTION_BLOCKED", "OtherAddon", "Hide()")
WoW.stack = nil
nsP.Store.record({ kind = "error", tier = "full", provider = "native", stackOrigin = "error", at = WoW.clock,
    message = "Interface/AddOns/TestAddon/Core.lua:9: inferred", stack = stackAt("TestAddon", "Core.lua", 9) })
WoW.advance(0)
local namedId, inferredId
for _, q in ipairs(nsP.Store.List("all", true)) do
    if q.kind == "blocked" then namedId = q.id elseif q.title:find("inferred", 1, true) then inferredId = q.id end
end
check(namedId and inferredId, "#79 on reload: a named and an inferred problem")
eq(nsP.Store.Get(namedId).attribution.suspect.from, "named", "#79 on reload: the stackless one is named by WoW")
eq(nsP.Store.Get(inferredId).attribution.suspect.from, nil, "#79 on reload: the inferred one is Bugsy's reading")
-- what a player and an author see: the window's reading, the short text, the Markdown's
-- addon line and the JSON's attribution and addonSource (ids and times masked)
local function seen(nsX, id)
    local q = nsX.Store.Get(id)
    local name, how = nsX.Model.AddonOf(q)
    local out = nsX.Model.Render(nsX.Model.NewDraft("problem", id))
    local r = nsX.Report.ForProblem(q)
    local function mask(s) return (tostring(s):gsub("BGY%-[%x%-]+", "BGY"):gsub("%d%d%d%d%-%d%d%-%d%d %d%d:%d%d UTC", "T")) end
    return { reading = tostring(name) .. "/" .. tostring(how), short = mask(out.short),
        subject = table.concat({ nsX.Report.Subject(r) }, "/"),
        attribution = nsX.Json.encode(r.attribution), source = out.json:match('"addonSource":"(%a+)"') }
end
local before = { named = seen(nsP, namedId), inferred = seen(nsP, inferredId) }
eq(before.named.reading, "OtherAddon/named", "#79 on reload: before, the window says WoW named it")
check(before.named.short:find("(named by WoW)", 1, true), "#79 on reload: before, so does the short text")
eq(before.inferred.reading, "TestAddon/suspect", "#79 on reload: before, the inferred one appears involved")
eq(before.named.source, "named", "#79 on reload: before, the JSON's addonSource is named")
eq(before.inferred.source, "suspect", "#79 on reload: and suspect for the inferred one")
local savedP = BugsyDB
WoW.reset()
local nsQ = loadAddon({ db = savedP })
for _, which in ipairs({ "named", "inferred" }) do
    local after = seen(nsQ, which == "named" and namedId or inferredId)
    for _, k in ipairs({ "reading", "subject", "attribution", "source", "short" }) do
        eq(after[k], before[which][k], "#79 on reload: the " .. which .. " problem's " .. k .. " is unchanged")
    end
end
eq(nsQ.Store.Get(namedId).attribution.suspect.from, "named", "#79 on reload: from = named kept")

-- The repaired history after a reload ------------------------------------------------------
WoW.reset()
t = history(301)
t.problems.p300.first[1].message = string.rep("z", 3000)
t.problems.p300.last = { sample(1), sample(2), sample(3), sample(4) }
local ns2 = loadAddon({ db = t })
local S2 = ns2.Store
d = S2.db()
eq(d.problemCount, 300, "after a reload the history is at the cap")
eq(#S2.List("all", true), 300, "and lists 300")
local trimmedOnce = d.stats.trimmed
check(trimmedOnce >= 2, "the reload counted what it left out")
local r = ns2.Report.ForProblem(S2.Get("p300"))
eq(#r.occurrences[1].message.text, LIMIT.message, "a report holds the cut evidence")
eq(r.capture.lifetime.trimmed, trimmedOnce, "and says how much loading left out (lifetime.trimmed)")
eq(r.capture.lifetime.evicted, 1, "beside the evictions")
check(ns2.Report.Markdown(r):find("boom", 1, true), "the Markdown report renders")
check(#ns2.Report.Fit(r) > 0, "and the JSON fits")
S2.MAX_NEW_PER_SESSION = math.huge
S2.record({ kind = "error", tier = "full", provider = "native", stackOrigin = "error", at = 7000,
    message = "Interface/AddOns/D/d.lua:4: after", stack = stackAt("D", "d.lua", 4) })
eq(d.problemCount, 300, "a capture after the reload keeps the cap")

-- loading it again leaves nothing more out
WoW.reset()
local ns3 = loadAddon({ db = d })
local d3 = ns3.Store.db()
eq(d3.stats.trimmed, trimmedOnce, "a second load of a repaired history trims nothing")
eq(d3.problemCount, 300, "and keeps the 300")
eq(d3.problems.p300.first[1].message.originalLength, 3000, "the cut form survives a second load")

done("test_adopt")
