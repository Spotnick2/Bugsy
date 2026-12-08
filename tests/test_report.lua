-- Reports (DESIGN §9, REPORT-SCHEMA.md): JSON validity, escaping, redaction,
-- trimming that terminates, the wording rule, and docs/examples.
-- BUGSY_WRITE_EXAMPLES=1 rewrites docs/examples instead of comparing them.
dofile("tests/wow_stubs.lua")
dofile("tests/harness.lua")

-- A strict JSON parser (RFC 8259), for checking only.
local function parseJson(s)
    local i = 1
    local function ws() i = s:find("[^ \t\r\n]", i) or #s + 1 end
    local function fail(why) error(("json: %s at byte %d"):format(why, i), 0) end
    local value
    local function str()
        i = i + 1
        local out = {}
        while true do
            local c = s:sub(i, i)
            if c == "" then fail("unterminated string") end
            if c == '"' then i = i + 1; return table.concat(out) end
            if c:byte() < 0x20 then fail("raw control character") end
            if c == "\\" then
                local e = s:sub(i + 1, i + 1)
                local map = { ['"'] = '"', ["\\"] = "\\", ["/"] = "/", b = "\b", f = "\f", n = "\n", r = "\r", t = "\t" }
                if map[e] then out[#out + 1] = map[e]; i = i + 2
                elseif e == "u" then
                    local hex = s:sub(i + 2, i + 5)
                    if not hex:match("^%x%x%x%x$") then fail("bad \\u") end
                    out[#out + 1] = "\\u" .. hex; i = i + 6
                else fail("bad escape") end
            else
                out[#out + 1] = c; i = i + 1
            end
        end
    end
    function value()
        ws()
        local c = s:sub(i, i)
        if c == "{" then
            i = i + 1; ws()
            local t = {}
            if s:sub(i, i) == "}" then i = i + 1; return t end
            while true do
                ws()
                if s:sub(i, i) ~= '"' then fail("key expected") end
                local k = str(); ws()
                if s:sub(i, i) ~= ":" then fail("colon expected") end
                i = i + 1
                t[k] = value(); ws()
                local d = s:sub(i, i); i = i + 1
                if d == "}" then return t elseif d ~= "," then fail("comma expected") end
            end
        elseif c == "[" then
            i = i + 1; ws()
            local t = {}
            if s:sub(i, i) == "]" then i = i + 1; return t end
            while true do
                t[#t + 1] = value(); ws()
                local d = s:sub(i, i); i = i + 1
                if d == "]" then return t elseif d ~= "," then fail("comma expected") end
            end
        elseif c == '"' then return str()
        elseif s:sub(i, i + 3) == "true" then i = i + 4; return true
        elseif s:sub(i, i + 4) == "false" then i = i + 5; return false
        elseif s:sub(i, i + 3) == "null" then i = i + 4; return nil
        else
            local num = s:match("^-?%d+%.?%d*[eE]?[-+]?%d*", i)
            if not num or num == "" then fail("value expected") end
            i = i + #num
            return tonumber(num)
        end
    end
    local v = value(); ws()
    if i <= #s then fail("trailing data") end
    return v
end

local function validUtf8(s)
    local i = 1
    while i <= #s do
        local c = s:byte(i)
        local n = c < 0x80 and 0 or (c >= 0xc2 and c <= 0xdf) and 1 or (c >= 0xe0 and c <= 0xef) and 2
            or (c >= 0xf0 and c <= 0xf4) and 3 or nil
        if not n then return false end
        for k = 1, n do local d = s:byte(i + k); if not d or d < 0x80 or d > 0xbf then return false end end
        i = i + n + 1
    end
    return true
end

math.randomseed(42)
local ns = loadAddon()
local Json, Report, Store = ns.Json, ns.Report, ns.Store

-- The encoder: escaping and UTF-8.
local tricky = "quote\" back\\ nl\n tab\t bell\7 del\127 pipe| é 漢 bad\255byte trunc\226\130"
local out = Json.encode({ s = tricky, n = 1.5, i = 3, b = false, list = { 1, 2 }, nan = 0 / 0 })
local back = parseJson(out)
check(back, "the encoder's output parses strictly")
check(validUtf8(out), "and is valid UTF-8")
check(out:find("\\u0007", 1, true) and out:find("\\u007f", 1, true), "control characters escaped")
check(out:find("\\ufffd", 1, true), "an invalid byte becomes U+FFFD")
check(out:find("é", 1, true) and out:find("漢", 1, true), "valid UTF-8 is kept")
eq(back.n, 1.5, "numbers round-trip")
check(out:find('"nan":null', 1, true), "a NaN becomes null")
eq(Json.encode({ b = 1, a = 2 }), '{"a":2,"b":1}', "keys are sorted")

-- A real problem through the whole path.
WoW.playerName, WoW.realm = "Karuzo", "Morphisto"
WoW.stack = stackAt("TestAddon", "Core.lua", 42, "Interface/AddOns/TestAddon/Libs/LibGlass-1.0/LibGlass.lua:9: in function paint")
WoW.raise("Interface/AddOns/TestAddon/Core.lua:42: Karuzo's bag is nil | pipe")
WoW.advance(0)
local p = Store.List("all", true)[1]
local r = Report.ForProblem(p, { doing = "Opening mail on Karuzo-Morphisto", happened = "Nothing", expected = "The inbox" })
local md, json = Report.Render(r)
check(md and json, "rendered")
local parsed = parseJson(json)
eq(parsed.schema, "bugsy.report/1", "schema named")
check(not json:find("Karuzo", 1, true) and not md:find("Karuzo", 1, true), "the player's name never appears")
check(not json:find("Morphisto", 1, true), "nor the realm")
check(json:find("<player>", 1, true), "replaced by <player>")
eq(parsed.privacy.redactions[1], "player-name", "the redaction is listed")
eq(parsed.attribution.suspect.addon, "TestAddon", "attribution carried")
eq(parsed.destination.url, "https://example.org/testaddon", "the TOC's website is the destination")
check(md:find("Possible explanation", 1, true) == nil, "no pattern matched, no explanation section")
check(md:find("not a verdict", 1, true), "attribution is worded as a reading")
check(json:find("| pipe", 1, true), "a pipe stays literal in the exported text")
check(md:find("Captured with TestAddon 1.2.3", 1, true), "each occurrence names the versions it was captured with")
-- The client's debugstack ends with a newline: it never becomes indented blank lines (#31).
local trailing = Report.ForProblem(p)
for _, o in ipairs(trailing.occurrences) do o.stack = "[Interface/AddOns/TestAddon/Core.lua]:42: in function 'f'\n[C]: ?\n" end
local trailingMd = Report.Markdown(trailing)
check(trailingMd:find("    [C]: ?", 1, true), "the stack is there")
check(not trailingMd:find("\n    \n", 1, true), "no indented blank line after the stack's trailing newline (#31)")
-- Capture's caveats are sentences: each its own bullet, not joined into Not included (#31).
local limited = Report.ForProblem(p)
limited.capture.limits = { "First caveat.", "Second caveat." }
local limitedMd = Report.Markdown(limited)
check(limitedMd:find("### Capture limits\n- First caveat.\n- Second caveat.", 1, true), "each capture caveat is its own bullet")
check(not limitedMd:find("· First caveat", 1, true), "not joined into Not included")

-- An upgrade after the capture: the evidence keeps its version, the installed one
-- is labelled as such (Codex, PR #2).
WoW.addons[1].meta.Version = "2.0.0"
local upMd = Report.Render(Report.ForProblem(p))
check(upMd:find("Captured with TestAddon 1.2.3", 1, true), "the stack is still tied to 1.2.3")
check(upMd:find("Installed when this report was prepared: TestAddon 2.0.0", 1, true), "2.0.0 is labelled as installed now")
check(not upMd:find("**TestAddon 2.0.0**", 1, true), "the heading does not tie the evidence to 2.0.0")
-- The short text too (Codex, #30): the version the error was captured with, the build, and
-- the installed one labelled apart.
local upShort = Report.Short(Report.ForProblem(p))
check(upShort:find("Addon: TestAddon 1.2.3 (appears involved", 1, true), "the short text ties the error to 1.2.3")
check(upShort:find("Installed now: TestAddon 2.0.0", 1, true), "and labels 2.0.0 as installed now")
check(upShort:find("Error %(build %d+, "), "the error names its build")
WoW.addons[1].meta.Version = "1.2.3"
local sameShort = Report.Short(Report.ForProblem(p))
check(not sameShort:find("Installed now", 1, true), "no 'installed now' line when nothing changed")
-- A corrected addon with every text answer blank is still said (Codex, #30).
local onlyAddon = Report.Render(Report.ForProblem(p, { addon = "OtherAddon" }))
check(onlyAddon:find("The player names: OtherAddon", 1, true), "an addon-only correction is in the Markdown")
-- #51: Bugsy's preselection left as it was is not the player's answer; picking it is.
check(not Report.Render(Report.ForProblem(p, { addon = "TestAddon", addonSource = "suspect" })):find("What the player saw", 1, true),
    "keeping Bugsy's own suspect adds nothing")
check(Report.Render(Report.ForProblem(p, { addon = "TestAddon" })):find("The player names: TestAddon", 1, true),
    "an addon given without a source is the player's, as before (#51)")
eq(Report.ForProblem(p, { addon = "TestAddon" }).player.addonSource, "player", "#51: the JSON says so too")
eq(Report.ForProblem(p, { addon = "TestAddon", addonSource = "made-up" }).player.addonSource, "player",
    "#51: an unknown source is not passed through")
eq(Report.ForProblem(p, {}).player.addonSource, nil, "#51: no addon, no source")

-- Keys are redacted too, with a suffix on collision.
local keyed = { values = { ["Karuzo"] = 1, ["<player>"] = 2 } }
Report.Redact(keyed, "Karuzo", nil)
check(keyed.values["<player>"] and keyed.values["<player>#2"], "a colliding key gets #2")

-- Trimming: a report far over 64 KB fits after trimming, still valid, steps listed.
local big = Report.ForProblem(p)
big.occurrences = {}
for k = 1, 5 do
    big.occurrences[k] = { message = string.rep("m", 2048), stack = string.rep("s\n", 3000),
        locals = string.rep("l", 3072), context = { values = { A = {} } },
        breadcrumbs = { items = {} } }
    for c = 1, 40 do big.occurrences[k].context.values.A["k" .. c] = string.rep("v", 200) end
    for c = 1, 40 do big.occurrences[k].breadcrumbs.items[c] = { text = string.rep("b", 120) } end
end
local bigJson, fitted = Report.Fit(big)
check(bigJson and #bigJson <= Report.MAX_BYTES, "fitted under 64 KB (" .. tostring(bigJson and #bigJson) .. ")")
check(parseJson(bigJson), "the fitted JSON parses")
check(#fitted.privacy.trimmed > 0 and fitted.privacy.trimmed[1] == "locals", "trimmed in order, listed")

-- Something no step can trim: the minimal report.
local huge = Report.ForProblem(p)
huge.attribution.evidenceDump = string.rep("x", 200000)
local minJson, minimal = Report.Fit(huge)
check(minJson and #minJson < 16384, "the minimal report is small")
eq(minimal.privacy.trimmed[1], "all evidence: report too large", "and says why")
check(parseJson(minJson), "and parses")
huge.problem.title = string.rep("t", 100000)
local okMin = Report.Fit(huge)
check(okMin and #okMin < 16384, "a huge title is capped in the minimal report")

-- A manual report.
local m = Report.Manual("OtherAddon", { happened = "Tab empty", noVisibleProblem = false })
local mmd, mjson = Report.Render(m)
local mp = parseJson(mjson)
eq(mp.problem.kind, "manual", "kind manual")
eq(mp.problem.addon, "OtherAddon", "the picked addon")
eq(mp.destination.known, false, "no website: unknown destination")
eq(mp.problem.groupSignature, nil, "no signature")

-- Empty lists of the schema stay arrays; empty maps stay objects (Codex, PR #2).
for _, k in ipairs({ "inStack", "explanations", "redactions", "trimmed", "limits", "handlerChanges" }) do
    check(mjson:find('"' .. k .. '":[]', 1, true), "an empty " .. k .. " is []")
end
check(not mjson:find(":{}", 1, true) or mjson:find('"suppressed":{', 1, true), "maps stay objects")
eq(Json.encode({ explanations = {}, versions = {} }, { arrays = { explanations = true } }),
    '{"explanations":[],"versions":{}}', "only the named keys become arrays")

-- Locals: what the report says and shares follows the evidence in it, never the setting (#43).
-- Each case goes through the window's path (Model.Render): the review's flag, the Markdown,
-- the JSON and the short text from one render.
local Model = ns.Model
local function problemTitled(text)
    for _, q in ipairs(Store.List("all", true)) do if q.title:find(text, 1, true) then return q end end
end
local function rendered(q)
    local out = Model.Render(Model.NewDraft("problem", q.id))
    check(out.markdown and out.json, "rendered: " .. tostring(out.error))
    local notIncluded = out.markdown:match("\n### Not included\n%- ([^\n]*)")
    return out, parseJson(out.json), notIncluded
end
local ON_LOCALS = "onLocal = 43\n" .. string.rep("x", 1500)

-- On, then off: the locals captured while on are shared, and said to be.
check(ns.Bugsy.SetSetting("locals", true), "locals turned on")
WoW.locals = ON_LOCALS
WoW.stack = stackAt("TestAddon", "Core.lua", 50)
WoW.raise("Interface/AddOns/TestAddon/Core.lua:50: captured with locals on")
WoW.advance(0)
check(ns.Bugsy.SetSetting("locals", false), "locals turned off")
local onP = problemTitled("captured with locals on")
eq(onP and onP.first[1].locals, ON_LOCALS, "the problem kept its locals")
local out, pj, nots = rendered(onP)
eq(out.localsIncluded, true, "on→off: the review says locals are included")
eq(pj.privacy.localsIncluded, true, "on→off: so does the JSON")
eq(#pj.occurrences, 1, "one occurrence")
eq(pj.occurrences[1].locals, ON_LOCALS, "and the JSON shares them")
check(out.markdown:find("\nLocals:\n    onLocal = 43\n    x", 1, true), "the Markdown shares them")
check(out.markdown:find("· locals setting off now\n", 1, true), "the header names the setting as it is now")
eq(nots, nil, "on→off: nothing listed as not included (no 'locals (off)')")
check(not out.markdown:find("locals (", 1, true), "no locals disclosure contradicts the evidence")
check(not out.short:find("onLocal", 1, true), "the short text never carries locals")

-- Off, then on: no locals in the evidence, whatever the setting says now.
WoW.stack = stackAt("TestAddon", "Core.lua", 60)
WoW.raise("Interface/AddOns/TestAddon/Core.lua:60: captured with locals off")
WoW.advance(0)
check(ns.Bugsy.SetSetting("locals", true), "locals turned on")
local offP = problemTitled("captured with locals off")
out, pj, nots = rendered(offP)
eq(out.localsIncluded, false, "off→on: the review says nothing about locals")
eq(pj.privacy.localsIncluded, false, "off→on: the JSON has no locals")
eq(pj.occurrences[1].locals.reason, "off", "the occurrence says why")
check(not out.markdown:find("Locals:", 1, true), "the Markdown shows none")
check(out.markdown:find("· locals setting on now\n", 1, true), "the header names the setting as it is now")
eq(nots, "locals (not captured: the setting was off)", "off→on: Not included says why, from the occurrence")
check(ns.Bugsy.SetSetting("locals", false), "locals off again")

-- Too large: the fitter removes the locals, and every text says so.
local realMax = Report.MAX_BYTES
Report.MAX_BYTES = #rendered(onP).json - 200   -- the locals step alone makes it fit
out, pj, nots = rendered(onP)
Report.MAX_BYTES = realMax
eq(pj.privacy.trimmed[1], "locals", "trimmed: the locals step")
eq(#pj.privacy.trimmed, 1, "and only it")
eq(pj.privacy.localsIncluded, false, "trimmed: the JSON no longer says locals are included")
eq(out.localsIncluded, false, "nor does the review")
eq(pj.occurrences[1].locals.reason, "trimmed", "the occurrence says they were trimmed")
check(not out.json:find("onLocal", 1, true) and not out.markdown:find("onLocal", 1, true), "neither text has them")
check(not out.markdown:find("Locals:", 1, true), "no Locals block")
eq(nots, "trimmed: locals", "Not included: the trim, once, and no 'locals (off)'")
-- Smaller still: the minimal report shares no evidence at all.
Report.MAX_BYTES = 100
out, pj = rendered(onP)
Report.MAX_BYTES = realMax
eq(pj.privacy.trimmed[1], "all evidence: report too large", "the minimal report")
eq(pj.privacy.localsIncluded, false, "minimal: no locals included")
eq(out.localsIncluded, false, "minimal: the review agrees")
check(out.markdown:find("· locals setting off now\n", 1, true), "minimal: the header keeps the setting (off)")
-- ...with the setting on: the minimal report keeps it, never reads its absence as off (Codex, #63).
check(ns.Bugsy.SetSetting("locals", true), "locals turned on")
Report.MAX_BYTES = 100
out, pj = rendered(onP)
Report.MAX_BYTES = realMax
eq(pj.privacy.trimmed[1], "all evidence: report too large", "minimal, setting on")
eq(pj.capture.localsEnabled, true, "minimal: the setting is kept")
eq(pj.privacy.localsIncluded, false, "minimal, setting on: still no locals included")
check(out.markdown:find("· locals setting on now\n", 1, true), "minimal: the header says on")
check(not Report.Markdown({ capture = { mode = "native" } }):find("locals setting", 1, true),
    "a report without the setting doesn't name one")

-- A warning with the setting on: an event has no locals of its own, and the report says so
-- in words, not with the capture tier (Codex, #63).
WoW.fire("LUA_WARNING", "a warning while locals are on")
WoW.advance(0)
local warnP = problemTitled("a warning while locals are on")
eq(warnP and warnP.first[1].locals.reason, "event", "capture: an event's reason is 'event', not the tier")
out, pj, nots = rendered(warnP)
eq(pj.privacy.localsIncluded, false, "warning: no locals")
eq(nots, "locals (not captured: warnings and blocked actions have none)", "warning: Not included says why")
check(not out.markdown:find("not captured: full", 1, true), "never the tier")
-- A sample saved before #63 says "full"; its event metadata gives the same words.
eq(Report.LocalsNotIncluded({ problem = { kind = "warning" }, occurrences = {
    { entry = "event", stackOrigin = "event", locals = { unavailable = true, reason = "full" } } } }),
    "locals (not captured: warnings and blocked actions have none)", "an older event sample: the same words")
eq(Report.LocalsNotIncluded({ problem = { kind = "error" }, occurrences = {
    { entry = "handler", locals = { unavailable = true, reason = "top" } } } }),
    "locals (not captured: captured briefly under the rate limit)", "a brief capture: said in words")
check(ns.Bugsy.SetSetting("locals", false), "locals off again")
-- Nothing to trim: the step changes nothing and isn't listed.
local noLocals = Report.ForProblem(offP)
noLocals.attribution.pad = string.rep("p", Report.MAX_BYTES)
Report.Fit(noLocals)   -- every step runs (then the minimal report): its list is on the table
eq(noLocals.privacy.trimmed[1], Report.TRIM_STEPS[2][1], "no locals: 'trimmed: locals' isn't claimed")
eq(noLocals.occurrences[1].locals.reason, "off", "and the occurrence keeps its own reason")
eq(Report.LocalsNotIncluded({ problem = { kind = "error" }, occurrences = {
    { locals = { unavailable = true, reason = "off" } }, { locals = "a = 1" }, { locals = { unavailable = true, reason = "off" } } } }),
    "locals (in the JSON version only)", "locals only between the first and latest: the Markdown says where")

-- The player's own names, across the account's characters (#42). BugsyDB is account-wide:
-- an error caught on Alia (Realm One) and prepared on Borin (Realm Two) must lose Alia's
-- names too. Forever characters have surnames, split into UnitName's 2nd return.
local function loginAs(first, surname, realm)
    WoW.playerName, WoW.surname, WoW.realm = first, surname, realm
    WoW.fire("PLAYER_LOGIN")
end
local function absent(text, words, what)
    for _, w in ipairs(words) do check(not text:find(w, 1, true), what .. ": no '" .. w .. "'") end
end
local ALIA = { "Alia", "Brightwood", "Realm One", "RealmOne" }
local BORIN = { "Borin", "Stonefist", "Realm Two", "RealmTwo" }

eq(ns.API.PlayerIdentity and ns.API.PlayerIdentity().full, "Karuzo", "identity: the whole name")
loginAs("Alia", "Brightwood", "Realm One")
local aliaId = ns.API.PlayerIdentity()
eq(aliaId.full, "Alia Brightwood", "identity: first name and surname, not the surname as a realm")
eq(aliaId.realm, "Realm One", "identity: the realm when the client gives one")
check(ns.Bugsy.SetSetting("locals", true), "locals on")
-- one problem whose text names Alia, and one grouped problem caught on both characters
WoW.locals = 'owner = "Alia Brightwood"\nhome = "RealmOne"'
WoW.stack = stackAt("TestAddon", "Core.lua", 80)
WoW.raise("Interface/AddOns/TestAddon/Core.lua:80: Alia Brightwood's bag on Realm One is nil")
WoW.stack = stackAt("TestAddon", "Core.lua", 90)
WoW.raise("Interface/AddOns/TestAddon/Core.lua:90: a shared bug")
WoW.advance(0)
WoW.clock = WoW.clock + 120
loginAs("Borin", "Stonefist", "Realm Two")
WoW.locals = 'owner = "Borin Stonefist"\nhome = "Realm Two"'
WoW.raise("Interface/AddOns/TestAddon/Core.lua:90: a shared bug")
WoW.advance(0)
check(ns.Bugsy.SetSetting("locals", false), "locals off")

local aliaP, mixedP = problemTitled("bag on Realm One"), problemTitled("a shared bug")
eq(aliaP.first[1].by.full, "Alia Brightwood", "a sample keeps the character it was caught on (locally)")
eq(#mixedP.first + #mixedP.last, 2, "the grouped problem has an occurrence from each character")
eq(mixedP.first[2].by.full, "Borin Stonefist", "the second one Borin's")
out, pj = rendered(aliaP)
absent(out.markdown, ALIA, "Alia's error prepared on Borin, Markdown")
absent(out.json, ALIA, "JSON")
absent(out.short, ALIA, "short")
check(out.markdown:find("<player>'s bag on <realm> is nil", 1, true), "replaced by <player> and <realm>")
check(not out.json:find('"by"', 1, true), "who caught it is never exported")
eq(pj.privacy.characterUnknown, nil, "every occurrence's character known: nothing to disclose")
out, pj = rendered(mixedP)
for _, words in ipairs({ ALIA, BORIN }) do
    absent(out.markdown, words, "mixed, Markdown"); absent(out.json, words, "mixed, JSON"); absent(out.short, words, "mixed, short")
end
check(out.json:find('owner = \\"<player>\\"', 1, true), "each occurrence's own character replaced in its locals")

-- Older history: a sample saved before the character was noted. Alia is in the account's
-- list, so her names still go; a character never seen since can't be known, and is disclosed.
local oldSample = mixedP.first[1]
oldSample.by = nil
oldSample.locals = 'owner = "Alia Brightwood"\nfriend = "Cyra Gone"'
out, pj, nots = rendered(mixedP)
absent(out.json, ALIA, "older sample, a listed character")
eq(pj.privacy.characterUnknown, 1, "older sample: counted")
eq(pj.occurrences[1].characterUnknown, true, "and marked on its occurrence")
eq(out.characterUnknown, 1, "the review is told")
check(nots and nots:find("1 occurrence older than Bugsy's note of the character: a name of one of your characters "
    .. "not played since may remain", 1, true), "Not included says it may remain")
check(out.json:find("Cyra Gone", 1, true), "(a name Bugsy never saw stays: hence the disclosure)")
local _, _, oldUnknown = Report.RedactText("x", mixedP)
eq(oldUnknown, 1, "Copy details counts it too")
-- The minimal report keeps the first occurrence's title: its warning stays with it (Codex, #64).
Report.MAX_BYTES = 100
out, pj, nots = rendered(mixedP)
Report.MAX_BYTES = realMax
eq(pj.privacy.trimmed[1], "all evidence: report too large", "minimal, older history")
eq(pj.privacy.characterUnknown, 1, "minimal: the warning survives with the title")
eq(out.characterUnknown, 1, "minimal: the review and the Copy step are told")
check(out.markdown:find("may remain", 1, true), "minimal: Not included says it")

-- A hidden realm (Codex, #64): since the 2026-11-20 hotfix the client gives "", so a realm
-- in older text can't be matched; the texts promise only what Bugsy can do.
loginAs("Dara", "Fen", "")
eq(ns.API.PlayerIdentity().realm, nil, "a hidden realm is no realm")
WoW.stack = stackAt("TestAddon", "Core.lua", 95)
WoW.raise("Interface/AddOns/TestAddon/Core.lua:95: Dara Fen of Old Realm lost a bag")
WoW.advance(0)
out, pj = rendered(problemTitled("lost a bag"))
check(out.json:find("<player> of Old Realm", 1, true), "the name is replaced, the hidden realm stays")
check(pj.privacy.note:find("their realm where the game still gives it", 1, true), "the report's note says so")
check(not pj.privacy.note:find("character and realm names", 1, true), "and doesn't promise every realm")
check(ns.ReportUI.TEXT.privacy:find("a realm name can remain", 1, true), "the review says a realm name can remain")

-- Word boundaries: an alt's name doesn't eat code that contains it.
local words = { text = "Hook's HookScript failed in hook; Zoé's bag; Kaleid Sumner and Sumnerville" }
Report.Redact(words, { { full = "Hook Line" }, { full = "Zoé Ash" }, { full = "Kaleid Sumner" } })
eq(words.text, "<player>'s HookScript failed in hook; <player>'s bag; <player> and Sumnerville",
    "whole names only; a full name before its parts")
check(#ns.Store.db().characters >= 3, "the account's list holds the characters seen")

-- #44: the schema's keys, identifiers and fixed texts stay; evidence and data keys are replaced.
-- Synthetic names: "Seen" (in firstSeen/lastSeen), the report id's own suffix, "Bugsy" (the
-- generator, the privacy note), "Error" (the note's first word), "native" (the capture mode),
-- "observed" (a schema key), "trimmed" and "off" (markers' reasons).
local schemaR = Report.ForProblem(problemTitled("lost a bag"))
local idSuffix = schemaR.reportId:match("%-(%x+)$")
local idBefore, noteBefore, sigBefore = schemaR.reportId, schemaR.privacy.note, schemaR.problem.groupSignature
schemaR.occurrences[1].message = "Seen and Bugsy saw " .. idSuffix
schemaR.occurrences[1].context = { observed = "drain", values = { Seen = { Seen = 1, ["<player>"] = 2, note = "Seen" } } }
schemaR.problem.versions = { Seen = { ["1.0-Seen"] = 3 } }
schemaR.capture.mode = "native"
schemaR.occurrences[1].breadcrumbs = { unavailable = true, reason = "trimmed" }
schemaR.occurrences[1].locals = { unavailable = true, reason = "off" }
schemaR.attribution.unknownField = { Seen = "Seen" }       -- a field the schema doesn't list: data
local kinds = Report.Redact(schemaR, { { full = "Seen" }, { full = idSuffix }, { full = "Bugsy" }, { full = "Error" },
    { full = "native" }, { full = "drain" }, { full = "observed" }, { full = "trimmed" }, { full = "off" } })
eq(kinds[1], "player-name", "#44: names were replaced")
eq(schemaR.reportId, idBefore, "#44: the report id keeps its suffix")
eq(schemaR.problem.groupSignature, sigBefore, "#44: the signature stays")
eq(schemaR.generator.addon, "Bugsy", "#44: the generator stays")
eq(schemaR.privacy.note, noteBefore, "#44: Bugsy's own note stays")
eq(schemaR.capture.mode, "native", "#44: a fixed vocabulary stays")
eq(schemaR.occurrences[1].context.observed, "drain", "#44: a schema key and its fixed value stay")
eq(schemaR.occurrences[1].breadcrumbs.reason, "trimmed", "#44: a marker's reason stays")
eq(schemaR.occurrences[1].locals.reason, "off", "#44: in a field's marker too")
eq(schemaR.occurrences[1].message, "<player> and <player> saw <player>", "#44: the evidence is still replaced")
local vals = schemaR.occurrences[1].context.values
check(vals.Seen == nil and type(vals["<player>"]) == "table", "#44: a data map's key is replaced (an addon)")
local inner = vals["<player>"]
check(inner.Seen == nil and inner["<player>"] ~= nil and inner["<player>#2"] ~= nil, "#44: an author's key too, a collision gets #2")
eq(inner.note, "<player>", "#44: and its values")
check(schemaR.problem.versions["<player>"] and schemaR.problem.versions["<player>"]["1.0-<player>"] == 3,
    "#44: the versions map: addon and version keys replaced")
eq(schemaR.attribution.unknownField["<player>"], "<player>", "#44: an unlisted field is redacted as data")
local schemaJson, schemaFit = Report.Fit(schemaR)
local sj = parseJson(schemaJson)
check(sj.problem.firstSeen and sj.problem.lastSeen, "#44: the JSON keeps firstSeen and lastSeen")
check(not schemaJson:find("first<player>", 1, true), "#44: no schema key is renamed")
eq(sj.reportId, idBefore, "#44: the JSON's report id")
local schemaMd = Report.Markdown(schemaFit)
check(schemaMd:find("## Bugsy report " .. idBefore, 1, true), "#44: the Markdown names the report id")
check(schemaMd:find(" first 20%d%d%-") and schemaMd:find(", last 20%d%d%-"), "#44: the Markdown reads both dates")

-- #51: the addon a report is about, and who picked it, the same in the Markdown, the short
-- text, the JSON and the destination. Bugsy suspects TestAddon (the top frame); OtherAddon
-- called it, further down the stack.
WoW.stack = stackAt("TestAddon", "Core.lua", 80,
    "[Interface/AddOns/OtherAddon/Caller.lua]:12: in function <Interface/AddOns/OtherAddon/Caller.lua:10>")
WoW.raise("Interface/AddOns/TestAddon/Core.lua:80: the pick of report 51")
WoW.advance(0)
local q51 = problemTitled("the pick of report 51")
check(q51 and q51.attribution.suspect and q51.attribution.suspect.addon == "TestAddon", "#51: Bugsy suspects TestAddon")
local stack51 = {}
for _, a in ipairs(q51 and q51.addons or {}) do stack51[a.name] = true end
check(stack51.OtherAddon, "#51: OtherAddon is in the stack too")
local otherMeta = WoW.addons[2].meta
otherMeta["X-Website"] = "https://example.org/otheraddon"
local function heading(md) return md:match("\n%*%*([^*]+)%*%* · ") end
-- 1. Copy & report straight away: the addon is Bugsy's reading, never the player's choice.
local d51 = Model.NewDraft("problem", q51.id)
local quick = Model.Render(d51)
local qj = parseJson(quick.json)
check(quick.short:find("Addon: TestAddon 1.2.3 (appears involved, ", 1, true), "#51: quick copy: the short text says Bugsy's reading")
check(not quick.short:find("player's choice", 1, true), "#51: quick copy: not the player's choice")
check(not quick.markdown:find("What the player saw", 1, true), "#51: quick copy: the Markdown says nothing for the player")
eq(heading(quick.markdown), "TestAddon", "#51: quick copy: the heading names the suspect")
eq(qj.player.addon, "TestAddon", "#51: quick copy: player.addon is still there for older readers")
eq(qj.player.addonSource, "suspect", "#51: quick copy: the JSON says it is Bugsy's suspect")
eq(qj.destination.url, "https://example.org/testaddon", "#51: quick copy: the suspect's destination")
-- 2. The player picks the addon Bugsy preselected: now it is their choice.
local before51 = d51.version
check(Model.SetDraft(d51, "addon", "TestAddon"), "#51: picking the preselected addon is accepted")
eq(d51.guess, false, "#51: it is no longer Bugsy's guess")
check(d51.version > before51, "#51: and the report is rendered again")
local kept = Model.Render(d51)
local kj = parseJson(kept.json)
check(kept.short:find("Addon: TestAddon 1.2.3 (the player's choice)", 1, true), "#51: picked: the short text says the player's choice")
check(kept.markdown:find("- The player names: TestAddon", 1, true), "#51: picked: so does the Markdown")
eq(kj.player.addonSource, "player", "#51: picked: and the JSON")
eq(heading(kept.markdown), "TestAddon", "#51: picked: the heading names it")
-- 3. The player corrects it to OtherAddon, also in the stack: every format names OtherAddon,
-- and Bugsy's reading stays as evidence.
Model.SetDraft(d51, "addon", "OtherAddon")
local fixed = Model.Render(d51)
local fj = parseJson(fixed.json)
eq(heading(fixed.markdown), "OtherAddon", "#51: corrected: the Markdown heading names the player's addon")
check(fixed.markdown:find("- The player names: OtherAddon", 1, true), "#51: corrected: and says the player named it")
check(fixed.markdown:find("- Appears involved: TestAddon (", 1, true), "#51: corrected: Bugsy's reading stays in Involved")
check(fixed.short:find("Addon: OtherAddon", 1, true) and fixed.short:find("(the player's choice)", 1, true),
    "#51: corrected: the short text names it")
eq(fj.player.addon, "OtherAddon", "#51: corrected: the JSON names it")
eq(fj.player.addonSource, "player", "#51: corrected: as the player's")
eq(fj.attribution.suspect.addon, "TestAddon", "#51: corrected: the JSON keeps Bugsy's suspect")
eq(fj.destination.url, "https://example.org/otheraddon", "#51: corrected: the destination follows it")
eq(fixed.destination.url, "https://example.org/otheraddon", "#51: corrected: so does the window's")
-- The game's naming, kept as it was: said as such, not as the player's.
local named51 = Report.Short(Report.ForProblem(q51, { addon = "OtherAddon", addonSource = "named" }))
check(named51:find("Addon: OtherAddon", 1, true) and named51:find("(named by WoW)", 1, true), "#51: a kept naming says WoW named it")
-- The destination follows the same addon without answers too: the game's naming when Bugsy
-- has no suspect; none when the report only has an installed addon to go by.
local namedOnly = Report.copy(q51)
namedOnly.attribution = { inStack = {}, named = { addon = "OtherAddon", source = "ADDON_ACTION" } }
local noRead = Report.ForProblem(namedOnly)
eq(noRead.destination.url, "https://example.org/otheraddon", "#51: no answers, named by WoW: its destination")
eq(heading(Report.Markdown(noRead)), "OtherAddon", "#51: and its heading")
namedOnly.attribution = { inStack = {} }
local unknown51 = Report.ForProblem(namedOnly)
eq(unknown51.destination.known, false, "#51: no reading at all: no destination guessed from the installed list")
-- The minimal fallback names the same addon, and who picked it.
local realMax51 = Report.MAX_BYTES
Report.MAX_BYTES = 600
d51.version = d51.version + 1
local small = Model.Render(d51)
Report.MAX_BYTES = realMax51
check(small.json and small.json:find('"all evidence: report too large"', 1, true), "#51: (the minimal report)")
eq(heading(small.markdown), "OtherAddon", "#51: minimal: the heading names the player's addon")
check(small.short:find("Addon: OtherAddon", 1, true) and small.short:find("(the player's choice)", 1, true),
    "#51: minimal: so does the short text")
local quickSmall
Report.MAX_BYTES = 600
quickSmall = Model.Render(Model.NewDraft("problem", q51.id))
Report.MAX_BYTES = realMax51
check(quickSmall.short:find("Addon: TestAddon", 1, true) and quickSmall.short:find("(appears involved, ", 1, true),
    "#51: minimal quick copy: Bugsy's reading, with its confidence")
-- Codex on #79 [P2]: one Blizzard call site reached through TestAddon, then through
-- OtherAddon: the same problem, its attribution now OtherAddon's. A draft opened before the
-- repeat names, when rendered, the addon the attached attribution names, everywhere.
local BLZ = "[Interface/AddOns/Blizzard_SharedXML/Mixin.lua]:30: in function <Interface/AddOns/Blizzard_SharedXML/Mixin.lua:29>"
WoW.stack = BLZ .. "\n[Interface/AddOns/TestAddon/Core.lua]:90: in function <Interface/AddOns/TestAddon/Core.lua:89>\n[C]: ?"
WoW.raise("Interface/AddOns/Blizzard_SharedXML/Mixin.lua:30: the shared call site of report 51")
WoW.advance(0)
local shared = problemTitled("the shared call site of report 51")
eq(shared and shared.attribution.suspect.addon, "TestAddon", "#79: first reached through TestAddon")
local early = Model.NewDraft("problem", shared.id)
local picked = Model.NewDraft("problem", shared.id)
Model.SetDraft(picked, "addon", "TestAddon")             -- the player's own pick
eq(early.addon, "TestAddon", "#79: the draft opened then preselects TestAddon")
WoW.stack = BLZ .. "\n[Interface/AddOns/OtherAddon/Caller.lua]:12: in function <Interface/AddOns/OtherAddon/Caller.lua:10>\n[C]: ?"
WoW.raise("Interface/AddOns/Blizzard_SharedXML/Mixin.lua:30: the shared call site of report 51")
WoW.advance(0)
eq(problemTitled("the shared call site of report 51").id, shared.id, "#79: the repeat through OtherAddon is the same problem")
eq(Store.Get(shared.id).attribution.suspect.addon, "OtherAddon", "#79: whose attribution is now OtherAddon's")
local late = Model.Render(early)
local lj = parseJson(late.json)
eq(lj.attribution.suspect.addon, "OtherAddon", "#79: the report attaches OtherAddon's attribution")
eq(heading(late.markdown), "OtherAddon", "#79: the heading names it")
check(late.short:find("Addon: OtherAddon", 1, true) and late.short:find("(appears involved, ", 1, true),
    "#79: the short text names it, as Bugsy's reading")
eq(lj.player.addon, "OtherAddon", "#79: player.addon names it")
eq(lj.player.addonSource, "suspect", "#79: still Bugsy's reading")
eq(lj.destination.url, "https://example.org/otheraddon", "#79: the destination follows it")
eq(early.addon, "OtherAddon", "#79: and so does the draft, for the Review step's summary")
eq(early.guess, true, "#79: still Bugsy's to fill in")
-- the player's own pick stays, whatever the attribution says now
local mine = parseJson(Model.Render(picked).json)
eq(mine.player.addon, "TestAddon", "#79: the player's pick is kept")
eq(mine.player.addonSource, "player", "#79: as theirs")
eq(picked.addon, "TestAddon", "#79: in the draft too")
-- a render already made keeps its snapshot: the draft agrees with it, not with a newer repeat
WoW.stack = BLZ .. "\n[Interface/AddOns/TestAddon/Core.lua]:90: in function <Interface/AddOns/TestAddon/Core.lua:89>\n[C]: ?"
WoW.raise("Interface/AddOns/Blizzard_SharedXML/Mixin.lua:30: the shared call site of report 51")
WoW.advance(0)
eq(Store.Get(shared.id).attribution.suspect.addon, "TestAddon", "#79: a third repeat through TestAddon")
local cached = Model.Render(early)
eq(cached, late, "#79: the render is unchanged until an answer changes (#58)")
eq(early.addon, "OtherAddon", "#79: and the draft still names what it shows")
-- Codex on #79 [P3]: a blocked action with no addon frame. Bugsy's only lead is the game's
-- naming: the report says WoW named it, through capture and the window's render.
WoW.stack = "[C]: in function 'Hide'\n[C]: ?"
WoW.fire("ADDON_ACTION_BLOCKED", "OtherAddon", "Hide()")
WoW.advance(0)
local blocked51
for _, q in ipairs(Store.List("all", true)) do
    if q.kind == "blocked" and q.attribution.named and q.attribution.named.addon == "OtherAddon" then blocked51 = q end
end
check(blocked51, "#79: the stackless blocked action is a problem")
eq(blocked51.attribution.suspect and blocked51.attribution.suspect.from, "named", "#79: its fallback suspect says it is the game's naming")
local bName, bHow = Model.AddonOf(blocked51)
eq(bName .. "/" .. tostring(bHow), "OtherAddon/named", "#79: the window reads it as named by WoW")
local bd = Model.NewDraft("problem", blocked51.id)
local bOut = Model.Render(bd)
local bj = parseJson(bOut.json)
eq(bj.player.addonSource, "named", "#79: quick copy: the JSON says named")
eq(bj.attribution.suspect.from, "named", "#79: and keeps the fallback's provenance")
check(bOut.short:find("Addon: OtherAddon", 1, true) and bOut.short:find("(named by WoW)", 1, true),
    "#79: the short text says WoW named it")
check(not bOut.short:find("appears involved", 1, true), "#79: not that it appears involved")
local bSmall
Report.MAX_BYTES = 400
bd.version = bd.version + 1
bSmall = Model.Render(bd)
Report.MAX_BYTES = realMax51
check(bSmall.json:find('"all evidence: report too large"', 1, true) and bSmall.short:find("(named by WoW)", 1, true),
    "#79: the minimal report too")
-- An older stored suspect without `from` stays Bugsy's reading; a bad value is dropped at load.
local legacy = Report.copy(blocked51)
legacy.attribution.suspect.from = nil
eq(select(2, Model.AddonOf(legacy)), "suspect", "#79: without `from`, a suspect as before")
legacy.attribution.suspect.from = "maybe"
eq(select(2, Model.AddonOf(legacy)), "suspect", "#79: only `from = named` reads as named")
-- A report without answers (no draft) says the same, full and minimal.
local bare = Report.ForProblem(blocked51)
eq(select(2, Report.Subject(bare)), "named", "#79: no answers: the report's addon is the game's naming")
check(Report.Short(bare):find("(named by WoW)", 1, true), "#79: no answers: the short text says so")
Report.MAX_BYTES = 400
local _, _, bareFit = Report.Render(Report.ForProblem(blocked51))
Report.MAX_BYTES = realMax51
check(bareFit and Report.EvidenceLeftOut(bareFit), "#79: (the minimal report, no answers)")
eq(bareFit.attribution.suspect.from, "named", "#79: the minimal report keeps `from`")
check(Report.Short(bareFit):find("(named by WoW)", 1, true), "#79: and its short text says WoW named it")
otherMeta["X-Website"] = nil

-- #44: a destination with the player's name in it (an author testing their own addon): the
-- report leaves the link out instead of a broken one; the window still shows it as given.
local website = WoW.addons[1].meta["X-Website"]
WoW.addons[1].meta["X-Website"] = "https://github.com/Dara/TestAddon"
local destDraft = Model.NewDraft("problem", problemTitled("lost a bag").id)
local destOut = Model.Render(destDraft)
local dj = parseJson(destOut.json)
eq(dj.destination.url, nil, "#44: the JSON leaves the link out")
eq(dj.destination.urlWithheld, true, "#44: and says it did")
eq(dj.destination.known, true, "#44: the destination is still known")
check(not destOut.json:find("github.com/<player>", 1, true) and not destOut.json:find("github.com/Dara", 1, true),
    "#44: neither a broken link nor the name")
eq(destOut.destination.url, "https://github.com/Dara/TestAddon", "#44: the window gets the link as the addon gives it")
WoW.addons[1].meta["X-Website"] = "https://example.org/testaddon"
local plainOut = Model.Render(Model.NewDraft("problem", problemTitled("lost a bag").id))
eq(parseJson(plainOut.json).destination.url, "https://example.org/testaddon", "#44: a link without a name stays")
eq(parseJson(plainOut.json).destination.urlWithheld, nil, "#44: and isn't said withheld")
-- A name in other forms (Codex on #69): percent-encoded, in lower case, with + for a space.
local function withheldFor(url, ids)
    local r44 = { destination = { known = true, url = url, source = "toc" } }
    Report.Redact(r44, ids)
    return r44.destination.url == nil and r44.destination.urlWithheld == true, r44
end
check(withheldFor("https://example.com/characters/%C3%89lodie", { { full = "Élodie" } }), "#44: a percent-encoded name: withheld")
check(withheldFor("https://example.com/characters/%c3%89lodie", { { full = "Élodie" } }), "#44: lower-case hex digits too")
check(withheldFor("https://github.com/dara/TestAddon", { { full = "Dara Fen" } }), "#44: a name in lower case: withheld")
check(withheldFor("https://example.com/?who=Dara+Fen", { { full = "Dara Fen" } }), "#44: + for a space: withheld")
check(withheldFor("https://example.com/%44ara", { { full = "Dara" } }), "#44: an encoded ASCII letter: withheld")
-- A UTF-8 capital spelled in lower case (Codex on #69): Lua's lower() is ASCII only.
check(withheldFor("https://example.com/characters/%C3%A9lodie", { { full = "Élodie" } }), "#44: Élodie as %C3%A9lodie: withheld")
check(withheldFor("https://example.com/characters/élodie", { { full = "Élodie" } }), "#44: Élodie as élodie: withheld")
check(withheldFor("https://example.com/characters/%C3%89LODIE", { { full = "Élodie" } }), "#44: Élodie as ÉLODIE: the link lowered too")
check(withheldFor("https://example.com/%C5%82ukasz", { { full = "Łukasz" } }), "#44: Łukasz as łukasz (Latin Extended-A, odd capital)")
check(withheldFor("https://example.com/%C5%A1arka", { { full = "Šarka" } }), "#44: Šarka as šarka (Latin Extended-A, even capital)")
check(withheldFor("https://example.com/%D0%B8%D0%B2%D0%B0%D0%BD", { { full = "Иван" } }), "#44: Иван as иван (Cyrillic)")
check(withheldFor("https://example.com/%D1%80%D0%BE%D0%BC%D0%B0", { { full = "Рома" } }), "#44: Рома as рома (Cyrillic Р-Я)")
check(withheldFor("https://example.com/%D1%91%D0%B6", { { full = "Ёж" } }), "#44: Ёж as ёж (Cyrillic Ѐ-Џ)")
eq(Report.lowerName("ÀÞ×ŸĲ"), "àþ×ÿĳ", "#44: lowerName: Latin-1 edges, × kept, Ÿ, a pair")
eq(Report.lowerName("ĹŇŊŶŹŽİ"), "ĺňŋŷźžİ", "#44: lowerName: the odd and even runs, İ left")
eq(Report.lowerName("АЯЀЏ"), "аяѐџ", "#44: lowerName: the Cyrillic ranges' ends")
eq(Report.lowerName("àé日本"), "àé日本", "#44: lowerName: lower case and other scripts unchanged")
local kept44, r44 = withheldFor("https://example.com/darkness/addon", { { full = "Dara" } })
check(not kept44 and r44.destination.url == "https://example.com/darkness/addon", "#44: a word that only contains a name: kept")
local _, rk = withheldFor("https://example.com/addon", { { full = "Dara" } })
eq(rk.destination.url, "https://example.com/addon", "#44: a link without the name: kept as it is")
WoW.addons[1].meta["X-Website"] = website

-- #44: the shape lists every field a built report holds, so none is treated as data by mistake.
local function unlisted(t, node, path, out)
    for k, v in pairs(t) do
        local rule = node[k] or (type(k) == "number" and node["#"]) or nil
        if rule == nil then out[#out + 1] = path .. "." .. tostring(k)
        elseif type(v) == "table" and type(rule) == "table" and next(rule) ~= nil then
            unlisted(v, rule, path .. "." .. tostring(k), out)
        end
    end
    return out
end
local guardP = problemTitled("lost a bag")
guardP.callPathsPartial = true               -- #57: a problem whose old paths were rebuilt, a lower bound
local fullR = Report.ForProblem(guardP, { description = "d", expected = "e", steps = "s",
    noVisibleProblem = true, addon = "TestAddon" })
guardP.callPathsPartial = nil
eq(fullR.problem.callPathsPartial, true, "#57: (the report carries callPathsPartial)")
fullR.occurrences[1].breadcrumbs = { frozenAt = "error", fromSeq = 1, toSeq = 2, lost = 0,
    items = { { seq = 1, at = 1, addon = "TestAddon", text = "t", data = { k = 1 } } } }
fullR.occurrences[1].context = { observed = "drain", changedSinceError = false, values = { TestAddon = { k = 1 } } }
fullR.occurrences[1].event = { name = "ADDON_ACTION_BLOCKED", addon = "TestAddon", func = "f" }
fullR.occurrences[1].handled = { reporter = "TestAddon", operation = "o" }
fullR.occurrences[1].message = { text = "m", truncated = true, originalLength = 9 }
fullR.explanations = { { id = "x", rev = 1, builds = { min = 1, max = 2 }, confidence = "low", summary = "s",
    investigate = "i", ref = "r", evidence = { "e" }, noise = true } }
fullR.capture.health = ns.Capture.healthSnapshot() or { pause = { status = "suspected", evidence = "burst", at = 1,
    session = 1, observedCalls = 1, deliveredAfter = 0, noticeSeen = 0 } }
fullR.capture.forward = { suspended = true, reason = "call", at = 1, elapsedMs = 1, windowMs = 1, thresholdMs = 1,
    skipped = 0, timingUnavailable = 0 }
Report.Redact(fullR, { { full = "Nobody" } })
local _, fullFit = Report.Fit(fullR)
eq(table.concat(unlisted(fullFit, Report.REDACT_SHAPE, "report", {}), ", "), "", "#44: every field of a report is in the shape")
local manualR = Report.Manual("TestAddon", { description = "d" })
eq(table.concat(unlisted(manualR, Report.REDACT_SHAPE, "manual", {}), ", "), "", "#44: and of a manual report")
local _, minimalR = Report.Fit((function() local h = Report.ForProblem(problemTitled("lost a bag"))
    h.attribution.suspect = nil; h.occurrences[1].message = string.rep("x", 200000); h.occurrences[1].messageDump = string.rep("x", 200000); return h end)())
eq(minimalR.privacy.trimmed[1], "all evidence: report too large", "#44: (the minimal report)")
eq(table.concat(unlisted(minimalR, Report.REDACT_SHAPE, "minimal", {}), ", "), "", "#44: and of the minimal report")
-- #58: the minimal fallback. The short text is made from the same report as the Markdown and
-- the JSON (the minimal one), and says the evidence was left out instead of carrying it.
local realMax58 = Report.MAX_BYTES
Report.MAX_BYTES = 300
local minOut = Model.Render(Model.NewDraft("problem", problemTitled("lost a bag").id))
Report.MAX_BYTES = realMax58
check(minOut.json and minOut.json:find('"all evidence: report too large"', 1, true), "#58: the minimal report")
check(not minOut.markdown:find("### Error", 1, true), "#58: the Markdown is the minimal one")
check(minOut.short:find("Evidence: left out, the report was too large to include it.", 1, true),
    "#58: the short text says the evidence was left out")
check(not minOut.short:find("Stack:", 1, true) and not minOut.short:find("Error (build", 1, true),
    "#58: and doesn't carry the evidence the others dropped")
check(minOut.short:find("Client: WoW Forever 1.60.1 (", 1, true), "#58: the minimal report keeps the client's version")
check(not minOut.short:find("nil", 1, true), "#58: and the short text prints no nil")
-- a minimal report without a version (an older one, Codex on #72): the fields it has
local noVer = parseJson(minOut.json)
noVer.client.version = nil
local noVerShort = Report.Short(noVer)
check(noVerShort:find("Client: WoW Forever (", 1, true) and not noVerShort:find("nil", 1, true), "#58: no version: no nil")
-- What the short version leaves to the full report, from that same report.
local shortR = Report.ForProblem(problemTitled("lost a bag"))
local o1 = shortR.occurrences[1]
shortR.occurrences = { Report.copy(o1), Report.copy(o1), Report.copy(o1) }
shortR.occurrences[1].locals = "x = 1"
shortR.occurrences[2].context = { observed = "drain", values = { TestAddon = { k = 1 } } }
shortR.occurrences[3].breadcrumbs = { items = { { text = "t" } } }
shortR.explanations = { { id = "x", rev = 1, confidence = "low", summary = "s", investigate = "i", evidence = {} } }
-- Each named where it is (Codex on #72): the Markdown has the first and latest occurrences,
-- their locals and the explanation; the occurrences between, context and breadcrumbs are
-- in the JSON only. Checked against the formats themselves.
local s3 = Report.Short(shortR)
check(s3:find("Also in the Markdown and JSON reports: the first occurrence, local variables, "
    .. "Bugsy's possible explanation.", 1, true), "#58: what the Markdown has too: " .. s3)
check(s3:find("In the JSON report only: 1 more occurrence, addon context, breadcrumbs.", 1, true), "#58: what only the JSON has")
check(not s3:find("Full report", 1, true), "#58: no format left unnamed")
local md3 = Report.Markdown(shortR)
check(md3:find("first occurrence", 1, true) and md3:find("Locals:", 1, true) and md3:find("Possible explanation", 1, true),
    "#58: the Markdown does have the first occurrence, its locals and the explanation")
check(not md3:find("breadcrumbs", 1, true) and not md3:find("Context", 1, true), "#58: and not the context or breadcrumbs")
local j3 = Report.Fit(Report.copy(shortR))
check(j3:find('"breadcrumbs"', 1, true) and j3:find('"values"', 1, true), "#58: the JSON does")
-- locals only in an occurrence between: the JSON's
shortR.occurrences = { Report.copy(o1), Report.copy(o1), Report.copy(o1), Report.copy(o1) }
shortR.occurrences[2].locals = "x = 2"
shortR.explanations = {}
local s4 = Report.Short(shortR)
check(s4:find("In the JSON report only: 2 more occurrences, local variables.", 1, true), "#58: middle locals: JSON only: " .. s4)
check(s4:find("Also in the Markdown and JSON reports: the first occurrence.", 1, true), "#58: and the first occurrence in both")
shortR.occurrences = { Report.copy(o1), Report.copy(o1) }
local s2 = Report.Short(shortR)
check(s2:find("Also in the Markdown and JSON reports: the first occurrence.", 1, true), "#58: two occurrences: the first")
check(not s2:find("JSON report only", 1, true), "#58: nothing for the JSON alone")
shortR.occurrences = { Report.copy(o1) }
check(not Report.Short(shortR):find("JSON report", 1, true), "#58: nothing left out: no line")
local manualShort = Report.Manual("TestAddon", {})
check(not Report.Short(manualShort):find("JSON report", 1, true), "#58: a manual report with nothing left out: no line")
manualShort.occurrences[1].context = { observed = "drain", values = { TestAddon = { k = 1 } } }
check(Report.Short(manualShort):find("In the JSON report only: addon context.", 1, true), "#58: a manual report's context: the JSON's")
check(not Report.Short(manualShort):find("first occurrence", 1, true), "#58: and no first occurrence for a manual one")

-- Wording: nothing may say a report was sent or submitted.
for _, file in ipairs(tocFiles()) do
    local f = io.open(file, "rb"); local src = f:read("*a"); f:close()
    for literal in src:gmatch('"([^"\n]*)"') do
        local l = literal:lower()
        check(not l:find("submitted") and not l:find("report sent") and not l:find("sent to the author")
            and not l:find("has been sent"), file .. ": a string claims sending: " .. literal)
    end
end

-- docs/examples: generated, compared.
local function example(name, text)
    local path = "docs/examples/" .. name
    if os.getenv("BUGSY_WRITE_EXAMPLES") == "1" then
        local f = assert(io.open(path, "wb")); f:write(text); f:close()
        return
    end
    local f = io.open(path, "rb")
    local have = f and f:read("*a")
    if f then f:close() end
    -- report ids and times differ per run: compare with them masked
    -- (and line endings: git may check the examples out with CRLF on Windows)
    local function mask(s)
        return ((s or ""):gsub("\r\n", "\n"):gsub("BGY%-%x+%-%x+", "BGY-?"):gsub('"createdAt":%d+', '"createdAt":0')
            :gsub('"sourceId":"%x+"', '"sourceId":"?"'))   -- random per database (and per C library)
    end
    eq(mask(have), mask(text), "docs/examples/" .. name .. " is current (BUGSY_WRITE_EXAMPLES=1 to regenerate)")
end
example("error-report.md", md)
example("error-report.json", json)
example("manual-report.md", mmd)
example("manual-report.json", mjson)

done("test_report")
