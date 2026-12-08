-- Report.lua: the canonical report (REPORT-SCHEMA.md, bugsy.report/1), its
-- Markdown and JSON renderings, redaction of the player's own names, and size
-- trimming that always terminates (DESIGN.md §9). Facts, explanations and the
-- player's observations stay in separate sections.

local ADDON, ns = ...
local Safe, API, Json, Capture, Context, Patterns, Store =
    ns.Safe, ns.API, ns.Json, ns.Capture, ns.Context, ns.Patterns, ns.Store
local Report = {}
ns.Report = Report

Report.SCHEMA = "bugsy.report/1"
Report.MAX_BYTES = 65536
Report.MINIMAL_MAX = 16384
Report.ANSWER_MAX = 1024

local concat, format = table.concat, string.format

-- Copies ---------------------------------------------------------------------

-- A plain deep copy of saved data (depth-capped; functions and userdata dropped).
local function copy(v, depth)
    if type(v) ~= "table" then
        if type(v) == "function" or type(v) == "userdata" or type(v) == "thread" then return nil end
        return v
    end
    if (depth or 0) > 10 then return { truncated = true, reason = "depth" } end
    local out = {}
    for k, x in pairs(v) do
        if type(k) == "string" or type(k) == "number" then out[k] = copy(x, (depth or 0) + 1) end
    end
    return out
end
Report.copy = copy

local function cutText(s, max)
    if type(s) ~= "string" then return s end
    return Safe.cut(s, max)
end

local function answer(s)
    if type(s) ~= "string" or s == "" then return nil end
    return cutText(s, Report.ANSWER_MAX)
end

-- Locals are in an occurrence when they are text (a string or a cut string), not a marker.
-- What the report says about locals follows these, never the setting (#43): the setting is
-- the one at preparation time, and the evidence may be older, or trimmed away.
local function hasLocals(o)
    local l = type(o) == "table" and o.locals
    return type(l) == "string" or (type(l) == "table" and l.text ~= nil)
end

local function anyLocals(occurrences)
    for _, o in ipairs(occurrences or {}) do if hasLocals(o) then return true end end
    return false
end

local function reportId()
    return "BGY-" .. Store.randomHex(8) .. "-" .. Store.randomHex(4)
end

-- Building --------------------------------------------------------------------

local function captureSection()
    local S = Capture.state
    local changes = {}
    for i, c in ipairs(S.changes) do changes[i] = { at = c.at, afterAddon = c.afterAddon, action = c.action } end
    local db = Store.db()
    return {
        mode = S.mode,
        handlerChanges = changes,
        handlerChangesDropped = S.changesDropped,
        limits = Capture.limits(),
        localsEnabled = S.settings.locals == true,
        session = { suppressed = copy(S.stats.suppressed), queueDropped = S.stats.queueDropped,
            passSuppressed = S.stats.passSuppressed, forwardFailed = S.stats.forwardFailed },
        -- trimmed (#50): what loading left out of the saved history (entries past a cap, cut evidence)
        lifetime = { evicted = db and db.stats.evicted or 0, trimmed = db and db.stats.trimmed or 0 },
        -- snapshots (#14, #11): health names the capture session it was observed in
        health = Capture.healthSnapshot(),
        forward = Capture.forwardSnapshot(),
    }
end

local function addonsSection(names)
    local out, seen = {}, {}
    for _, name in ipairs(names) do
        if not seen[name] then
            seen[name] = true
            local info = Context.addonInfo(name)
            if info then
                info.title = Context.capped(API.AddOnMetadata(name, "Title"), 64)
                out[#out + 1] = info
            end
        end
        if #out >= 8 then break end
    end
    return out
end

local function destinationFor(name)
    local url = name and Context.website(name)
    if url then return { known = true, url = url, source = "toc" } end
    return { known = false }
end

-- The pattern matches of a problem, from its newest sample.
local function explanationsFor(p, newest)
    if not newest then return {} end
    local build = tonumber(newest.build)
    local m = Safe.text(newest.message)
    local o = { kind = p.kind, message = m, stack = Safe.text(newest.stack),
        inCombat = newest.inCombat == true, taintLog = type(newest.taintLog) == "string" and newest.taintLog or nil,
        actionFunction = newest.event and newest.event.func or nil }
    return Patterns.match(o, build)
end

-- The player's answers. `description` is the window's one "Describe the problem" field
-- (#28); `doing` and `happened` stay readable for older callers. `addon` is the addon the
-- player chose (or kept) in the report flow: their reading, kept apart from Bugsy's
-- attribution, which the report keeps as it is. `addonSource` says who picked it (#51):
-- "player", or Bugsy's preselection the player left as it was ("suspect" | "named"). An
-- addon given without a source is the player's, as it always was for older callers.
local ADDON_SOURCES = { player = true, suspect = true, named = true }
local function playerSection(answers)
    answers = answers or {}
    local addon = type(answers.addon) == "string" and Context.capped(answers.addon, Context.NAME_MAX) or nil
    return {
        description = answer(answers.description),
        doing = answer(answers.doing), happened = answer(answers.happened), expected = answer(answers.expected),
        steps = answer(answers.steps), noVisibleProblem = answers.noVisibleProblem == true or nil,
        addon = addon,
        addonSource = addon and (ADDON_SOURCES[answers.addonSource] and answers.addonSource or "player") or nil,
    }
end

-- The addon a report is about, and how it was picked: "player" (chosen in the report flow,
-- or a manual report's addon), "suspect" / "named" (Bugsy's reading, not changed by the
-- player), or nil when the report only has an installed addon to go by. The Markdown
-- heading, the short text and the destination all follow it (#51).
function Report.Subject(r)
    local pl, a, p = r.player or {}, r.attribution or {}, r.problem or {}
    if p.kind == "manual" and type(p.addon) == "string" then return p.addon, "player" end
    if pl.addon then return pl.addon, pl.addonSource or "player" end
    if a.suspect and a.suspect.addon then return a.suspect.addon, a.suspect.from == "named" and "named" or "suspect" end
    if a.named and a.named.addon then return a.named.addon, "named" end
    local first = r.addons and r.addons[1]
    return first and first.name or nil, nil
end

local function baseReport()
    local db = Store.db()
    return {
        schema = Report.SCHEMA,
        reportId = reportId(),
        createdAt = API.Now(),
        generator = { addon = "Bugsy", version = Context.version(ADDON) or "dev", sigAlgo = ns.Signature.ALGO,
            dbFormat = Store.FORMAT },
        client = Context.client(),
        capture = captureSection(),
        privacy = { redactions = {}, trimmed = {}, localsIncluded = false,
            note = "Error text, context and breadcrumbs can contain other players' names or messages; "
                .. "Bugsy only replaces your own character names, and their realm where the game still gives it." },
        source = { sourceId = db and db.sourceId },
    }
end

-- The identities to replace in each built report (#42), kept beside it, never in it.
local identitiesOf = setmetatable({}, { __mode = "k" })

-- How many occurrences were captured before Bugsy noted the character (#42).
local function unknownCharacters(occurrences)
    local n = 0
    for _, o in ipairs(occurrences or {}) do if type(o) == "table" and o.characterUnknown then n = n + 1 end end
    return n > 0 and n or nil
end

-- A report for one stored problem.
function Report.ForProblem(p, answers)
    local r = baseReport()
    r.source.problemId = p.id
    local occurrences, samples = {}, {}
    for _, s in ipairs(p.first) do samples[#samples + 1] = s end
    for _, s in ipairs(p.last) do samples[#samples + 1] = s end
    for i, s in ipairs(samples) do
        local o = copy(s)
        -- who captured it stays local (#42): only whether Bugsy knew is reported
        o.by = nil
        if type(s.by) ~= "table" then o.characterUnknown = true end
        occurrences[i] = o
    end
    identitiesOf[r] = Report.Identities(samples)
    local newest = occurrences[#occurrences]
    local versions = {}
    for _, a in ipairs(p.addons or {}) do versions[a.name] = copy(a.versions) end
    r.problem = {
        id = p.id, kind = p.kind, title = p.title, count = p.count, countIncomplete = p.countIncomplete,
        unconfirmedRepeats = p.unconfirmedRepeats, firstSeen = p.firstSeen, lastSeen = p.lastSeen,
        firstSession = p.firstSession, lastSession = p.lastSession, sessionCount = p.sessionCount,
        recentSessions = copy(p.recentSessions), callPaths = #p.callPaths, callPathsMore = (p.callPathsOverflow or 0) > 0 or nil,
        callPathsPartial = p.callPathsPartial,
        versions = versions, addonsOverflow = p.addonsOverflow, groupSignature = p.id,
        messageKey = p.messageKey, muted = p.muted, restricted = p.restricted, sampledOut = p.sampledOut,
    }
    r.occurrences = occurrences
    r.attribution = copy(p.attribution) or { inStack = {} }
    local names = {}
    for _, a in ipairs(p.addons or {}) do names[#names + 1] = a.name end
    r.addons = addonsSection(names)
    r.player = playerSection(answers)
    -- where to report: the addon the report is about (#28, #51): the player's choice, else
    -- Bugsy's reading; not an addon only listed as installed
    local subject, how = Report.Subject(r)
    r.destination = destinationFor(how and subject or nil)
    if r.player.addon then
        local seen
        for _, n in ipairs(names) do if n == r.player.addon then seen = true end end
        if not seen then table.insert(names, 1, r.player.addon); r.addons = addonsSection(names) end
    end
    r.explanations = explanationsFor(p, newest)
    for _, e in ipairs(r.explanations) do if e.noise then r.problem.noise = true end end
    r.privacy.localsIncluded = anyLocals(occurrences)   -- Fit sets it again on what fits
    r.privacy.characterUnknown = unknownCharacters(occurrences)
    return r
end

-- A player-reported problem with no captured error.
function Report.Manual(addonName, answers)
    local r = baseReport()
    local name = Context.capped(addonName, Context.NAME_MAX)
    r.problem = { kind = "manual", title = "Reported by the player", count = 1, addon = name,
        firstSeen = r.createdAt, lastSeen = r.createdAt }
    r.occurrences = { {
        at = r.createdAt, session = Store.session(), build = r.client.build, provider = "player",
        inCombat = API.InCombat(),
        message = { unavailable = true, reason = "player report" },
        stack = { unavailable = true, reason = "player report" },
        locals = { unavailable = true, reason = "player report" },
    } }
    r.attribution = { named = nil, inStack = {}, suspect = nil }
    r.addons = addonsSection({ name })
    r.destination = destinationFor(name)
    r.player = playerSection(answers)
    r.explanations = {}
    return r
end

-- Redaction --------------------------------------------------------------------

local function escapePattern(s) return (s:gsub("[%^%$%(%)%%%.%[%]%*%+%-%?]", "%%%0")) end

-- The pattern for one name: whole words where it starts and ends with an ASCII letter or digit,
-- so "Hook" leaves HookScript alone (several characters' names are replaced, #42). A name
-- with a non-ASCII end is matched anywhere: a frontier can't see a UTF-8 letter.
local function namePattern(s)
    local p = escapePattern(s)
    if s:match("^%w") then p = "%f[%w]" .. p end
    if s:match("%w$") then p = p .. "%f[%W]" end
    return p
end

-- The account's own characters a report replaces the names of (#42): the one playing now,
-- the account's list, and each given sample's capturing character. Local only: the list
-- never goes into a report. Deduplicated; a nil entry is skipped.
function Report.Identities(samples)
    local out, seen = {}, {}
    local function add(id)
        if type(id) ~= "table" or type(id.full) ~= "string" then return end
        local key = id.full .. "\0" .. tostring(id.realm)
        if seen[key] then return end
        seen[key] = true
        out[#out + 1] = { full = id.full, realm = type(id.realm) == "string" and id.realm or nil }
    end
    add(Store.character or API.PlayerIdentity())
    local db = Store.db()
    for _, c in ipairs(db and db.characters or {}) do add(c) end
    for _, s in ipairs(samples or {}) do add(type(s) == "table" and s.by) end
    return out
end

-- The substitutions for a list of identities, longest first (a full name before its parts).
local function substitutions(ids)
    local subs, seen = {}, {}
    local function sub(text, repl, kind)
        if type(text) ~= "string" or #text < 2 or seen[text] then return end
        seen[text] = true
        subs[#subs + 1] = { namePattern(text), repl, kind, #text }
    end
    for _, id in ipairs(ids) do
        sub(id.full, "<player>", "player-name")
        for part in id.full:gmatch("%S+") do sub(part, "<player>", "player-name") end   -- first name, surname
        if id.realm then
            sub(id.realm, "<realm>", "realm-name")
            sub((id.realm:gsub("[%s%-']", "")), "<realm>", "realm-name")
        end
    end
    table.sort(subs, function(a, b) if a[4] ~= b[4] then return a[4] > b[4] end return a[1] < b[1] end)
    return subs
end

-- What the walk may change, by the report's shape (REPORT-SCHEMA.md; #44). In a node, a listed
-- key is a schema key: it is never renamed. Its value is
--   "fixed": an identifier or a fixed vocabulary (ids, signatures, kinds, modes, reasons,
--            Bugsy's own texts), kept as it is. None of them comes from the player's names, so
--            keeping one reveals nothing;
--   "text":  evidence, its names replaced;
--   "url":   a link, never rewritten: one with a name in it is left out (see Redact);
--   DATA:    a map whose keys are data (addon names, versions, an author's context keys): an
--            empty node, so its keys and values are replaced, at any depth;
--   a node:  a table of the schema, walked with that node.
-- `["#"]` is the node for a list's entries. A key no node lists is not the schema's: it is
-- treated as data, so a field added without updating this table is still redacted.
local DATA = {}
-- message, stack, locals, the player's answers: a string, a cut string or a marker
local FIELD = { text = "text", truncated = "fixed", originalLength = "fixed", restricted = "fixed",
    unavailable = "fixed", reason = "fixed", unsupported = "fixed" }
local MARKER = { restricted = "fixed", unavailable = "fixed", reason = "fixed" }
local function withMarker(node)
    for k, v in pairs(MARKER) do node[k] = node[k] or v end
    return node
end
local TEXTS = { ["#"] = "text" }
Report.REDACT_SHAPE = {
    schema = "fixed", reportId = "fixed", createdAt = "fixed",
    generator = { addon = "fixed", version = "fixed", sigAlgo = "fixed", dbFormat = "fixed" },
    source = { sourceId = "fixed", problemId = "fixed" },
    client = { flavor = "fixed", version = "fixed", build = "fixed", interface = "fixed", locale = "fixed",
        projectId = "fixed" },
    capture = {
        mode = "fixed", handlerChangesDropped = "fixed", localsEnabled = "fixed", limits = TEXTS,
        handlerChanges = { ["#"] = { at = "fixed", afterAddon = "text", action = "fixed" } },
        session = { suppressed = DATA, queueDropped = "fixed", passSuppressed = "fixed", forwardFailed = "fixed" },
        lifetime = { evicted = "fixed", trimmed = "fixed" },
        health = { pause = { status = "fixed", evidence = "fixed", at = "fixed", session = "fixed",
            observedCalls = "fixed", deliveredAfter = "fixed", noticeSeen = "fixed" } },
        forward = { suspended = "fixed", reason = "fixed", at = "fixed", elapsedMs = "fixed", windowMs = "fixed",
            thresholdMs = "fixed", skipped = "fixed", timingUnavailable = "fixed" },
    },
    problem = {
        id = "fixed", kind = "fixed", title = "text", count = "fixed", countIncomplete = "fixed",
        unconfirmedRepeats = "fixed", firstSeen = "fixed", lastSeen = "fixed", firstSession = "fixed",
        lastSession = "fixed", sessionCount = "fixed", recentSessions = { ["#"] = "fixed" },
        callPaths = "fixed", callPathsMore = "fixed", callPathsPartial = "fixed", versions = DATA, addonsOverflow = "fixed",
        groupSignature = "fixed", messageKey = "fixed", muted = "fixed", restricted = "fixed",
        noise = "fixed", sampledOut = "fixed", addon = "text",
    },
    occurrences = { ["#"] = {
        at = "fixed", atApproximate = "fixed", uptime = "fixed", session = "fixed", build = "fixed",
        provider = "fixed", entry = "fixed", tier = "fixed", stackOrigin = "fixed", observedAt = "fixed",
        inCombat = "fixed", instanceType = "fixed", taintLog = "text",
        message = FIELD, stack = FIELD, locals = FIELD,
        exactSignature = "fixed", characterUnknown = "fixed", count = "fixed",
        event = { name = "fixed", addon = "text", func = "text" },
        handled = { reporter = "text", operation = "text" },
        versions = DATA,
        breadcrumbs = withMarker({ frozenAt = "fixed", fromSeq = "fixed", toSeq = "fixed", lost = "fixed",
            items = { ["#"] = { seq = "fixed", at = "fixed", addon = "text", text = "text", data = DATA } } }),
        context = withMarker({ observed = "fixed", changedSinceError = "fixed", values = DATA }),
    } },
    attribution = {
        named = { addon = "text", source = "fixed" },
        inStack = { ["#"] = { folder = "text", library = "text", host = "text" } },
        suspect = { addon = "text", library = "text", confidence = "fixed", evidence = TEXTS, from = "fixed" },
    },
    addons = { ["#"] = { name = "text", title = "text", version = "text", release = "text", commit = "text",
        loaded = "fixed", registered = "fixed" } },
    destination = { known = "fixed", url = "url", urlWithheld = "fixed", instructions = "text", source = "fixed" },
    player = { description = FIELD, doing = FIELD, happened = FIELD, expected = FIELD, steps = FIELD,
        noVisibleProblem = "fixed", addon = "text", addonSource = "fixed" },
    explanations = { ["#"] = { id = "fixed", rev = "fixed", builds = { min = "fixed", max = "fixed" },
        confidence = "fixed", summary = "text", investigate = "text", ref = "fixed", evidence = TEXTS,
        noise = "fixed" } },
    privacy = { redactions = { ["#"] = "fixed" }, trimmed = { ["#"] = "fixed" }, localsIncluded = "fixed",
        characterUnknown = "fixed", note = "fixed" },
}

-- Replaces the player's own character and realm names in the report's evidence: its text
-- values, and the keys of its data maps (a key that collides gets "#2", "#3"...). The
-- schema's own keys, identifiers and fixed vocabularies stay as they are (#44), by
-- Report.REDACT_SHAPE. A link with a name in it is left out, never rewritten into
-- a broken one: `urlWithheld = true` says so. Returns the list of kinds.
-- `ids` is a list of identities ({ full, realm }); Redact(r, name, realm) still reads as one.
-- Lower case for the names a character can have (Codex on #69): Lua 5.1's string.lower is
-- byte-wise, ASCII only, so a name's UTF-8 capital (É, Ł, И) would never match its lower-case
-- spelling in a link. Covers Latin-1 (U+00C0-U+00DE), Latin Extended-A (U+0100-U+017F) and
-- Cyrillic (U+0400-U+042F); other bytes are left as they are.
local function cp2(cp) return string.char(0xC0 + math.floor(cp / 64), 0x80 + cp % 64) end
function Report.lowerName(s)
    s = s:lower()
    s = s:gsub("\195([\128-\158])", function(b)
        local c = b:byte()
        if c == 0x97 then return nil end                                -- ×
        return "\195" .. string.char(c + 32)
    end)
    s = s:gsub("([\196\197])([\128-\191])", function(a, b)
        local cp = (a:byte() - 0xC0) * 64 + (b:byte() - 0x80)
        if cp == 0x178 then return "\195\191" end                       -- Ÿ -> ÿ
        if (cp <= 0x137 and cp ~= 0x130 and cp % 2 == 0) or (cp >= 0x14A and cp <= 0x177 and cp % 2 == 0)
            or (cp >= 0x139 and cp <= 0x148 and cp % 2 == 1) or (cp >= 0x179 and cp <= 0x17E and cp % 2 == 1) then
            return cp2(cp + 1)
        end
        return nil
    end)
    s = s:gsub("\208([\128-\175])", function(b)
        local c = b:byte()
        if c < 0x90 then return "\209" .. string.char(c + 0x10) end     -- Ѐ-Џ -> ѐ-џ
        if c < 0xA0 then return "\208" .. string.char(c + 0x20) end     -- А-П -> а-п
        return "\209" .. string.char(c - 0x20)                          -- Р-Я -> р-я
    end)
    return s
end

function Report.Redact(r, ids, realm)
    if type(ids) == "string" or ids == nil then
        ids = type(ids) == "string" and { { full = ids, realm = type(realm) == "string" and realm or nil } }
            or (type(realm) == "string" and { { full = "", realm = realm } }) or {}
    end
    local subs = substitutions(ids)
    local used = {}
    local function fix(s)
        for _, sub in ipairs(subs) do
            local n
            s, n = s:gsub(sub[1], sub[2])
            if n > 0 then used[sub[3]] = true end
        end
        return s
    end
    -- A link names the player more ways than text does (Codex on #69): percent-encoded
    -- (%C3%89lodie) and in any case (github.com/karuzo). It is checked as it is, decoded, and
    -- lowercased (UTF-8 capitals included: Report.lowerName) against the lowercased names (a "+" for a space needs nothing: each word of a
    -- name matches on its own). A false match only leaves
    -- the link out of the report; the window still shows it.
    local lowered = {}
    for i, id in ipairs(ids) do
        lowered[i] = { full = type(id.full) == "string" and Report.lowerName(id.full) or id.full,
            realm = type(id.realm) == "string" and Report.lowerName(id.realm) or nil }
    end
    local lowerSubs = substitutions(lowered)
    local function decode(s)
        return (s:gsub("%%(%x%x)", function(h) return string.char(tonumber(h, 16)) end))
    end
    local function named(url)
        for _, form in ipairs({ url, decode(url) }) do
            if fix(form) ~= form then return true end
            local low = Report.lowerName(form)
            for _, sub in ipairs(lowerSubs) do
                if low:find(sub[1]) then used[sub[3]] = true; return true end
            end
        end
        return false
    end
    local function walk(t, node, depth)
        if depth > 12 then return end
        local rename, withheld = {}, {}
        for k, v in pairs(t) do
            -- the rule for this entry: nil when the table is data or the key isn't the schema's
            local rule = node and (node[k] or (type(k) == "number" and node["#"])) or nil
            if type(v) == "string" then
                if rule == "url" then
                    if named(v) then withheld[#withheld + 1] = k end
                elseif rule ~= "fixed" then
                    t[k] = fix(v)
                end
            elseif type(v) == "table" then
                walk(v, type(rule) == "table" and rule or nil, depth + 1)
            end
            if type(k) == "string" and rule == nil then
                local nk = fix(k)
                if nk ~= k then rename[#rename + 1] = { k, nk } end
            end
        end
        for _, k in ipairs(withheld) do t[k] = nil; t[k .. "Withheld"] = true end
        for _, kv in ipairs(rename) do
            local v = t[kv[1]]
            t[kv[1]] = nil
            local key, i = kv[2], 2
            while t[key] ~= nil do key = kv[2] .. "#" .. i; i = i + 1 end
            t[key] = v
        end
    end
    if #subs > 0 then walk(r, Report.REDACT_SHAPE, 0) end
    local list = {}
    for kind in pairs(used) do list[#list + 1] = kind end
    table.sort(list)
    r.privacy = r.privacy or {}
    r.privacy.redactions = list
    return list
end

-- Size ---------------------------------------------------------------------------

local function eachOccurrence(r, fn) for _, o in ipairs(r.occurrences or {}) do fn(o) end end
local function cutField(o, k, max)
    local t = Safe.text(o[k])
    if t and #t > max then o[k] = Safe.cut(t, max) end
end

-- Steps from DESIGN §9, applied in order while the JSON is too large. A step that returns
-- false changed nothing and isn't listed in privacy.trimmed.
Report.TRIM_STEPS = {
    -- only locals that are there: a marker (setting off, collector, restricted) keeps its reason (#43)
    { "locals", function(r)
        local removed = false
        eachOccurrence(r, function(o)
            if hasLocals(o) then o.locals = { unavailable = true, reason = "trimmed" }; removed = true end end)
        return removed end },
    { "samples to first and last", function(r)
        local occ = r.occurrences
        if occ and #occ > 2 then r.occurrences = { occ[1], occ[#occ] } end end },
    { "stacks to 2 KB", function(r) eachOccurrence(r, function(o) cutField(o, "stack", 2048) end) end },
    { "breadcrumbs to 10", function(r) eachOccurrence(r, function(o)
        local b = o.breadcrumbs
        if type(b) == "table" and type(b.items) == "table" and #b.items > 10 then
            local keep = {}
            for i = #b.items - 9, #b.items do keep[#keep + 1] = b.items[i] end
            b.items = keep
        end end) end },
    { "context to 8 keys an addon", function(r) eachOccurrence(r, function(o)
        local c = o.context
        if type(c) == "table" and type(c.values) == "table" then
            for addon, vals in pairs(c.values) do
                if type(vals) == "table" then
                    local keys = {}
                    for k in pairs(vals) do keys[#keys + 1] = k end
                    table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
                    for i = 9, #keys do vals[keys[i]] = nil end
                end
            end
        end end) end },
    { "breadcrumbs and context", function(r) eachOccurrence(r, function(o)
        o.breadcrumbs = o.breadcrumbs and { unavailable = true, reason = "trimmed" } or nil
        o.context = o.context and { unavailable = true, reason = "trimmed" } or nil end) end },
    { "one sample", function(r)
        local occ = r.occurrences
        if occ and #occ > 1 then r.occurrences = { occ[1] } end end },
    { "stack and message to 512 bytes", function(r) eachOccurrence(r, function(o)
        cutField(o, "stack", 512); cutField(o, "message", 512) end) end },
    { "player answers to 512 bytes", function(r)
        for k, v in pairs(r.player or {}) do
            local t = Safe.text(v)
            if t and #t > 512 then r.player[k] = Safe.cut(t, 512) end
        end end },
}

-- The fields REPORT-SCHEMA.md defines as lists: an empty one is still [].
Report.ARRAYS = { handlerChanges = true, limits = true, recentSessions = true, occurrences = true,
    items = true, inStack = true, evidence = true, addons = true, explanations = true,
    redactions = true, trimmed = true }

local function encode(r) return Json.encode(r, { maxBytes = Report.MAX_BYTES + 1, arrays = Report.ARRAYS }) end

-- The minimal report: byte-capped fields only.
local function minimal(r)
    local p = r.problem or {}
    local addons = {}
    for i, a in ipairs(r.addons or {}) do
        if i > 8 then break end
        addons[i] = { name = Context.capped(a.name, 64), version = Context.capped(a.version, 32) }
    end
    local function n(v) return type(v) == "number" and v or nil end
    local function s(v, max) return type(v) == "string" and Context.capped(v, max) or nil end
    -- capture health and forwarding survive the minimal report (Codex, #14/#11 round 3)
    local cap = r.capture or {}
    local hp = type(cap.health) == "table" and type(cap.health.pause) == "table" and cap.health.pause or nil
    local fw = type(cap.forward) == "table" and cap.forward or nil
    -- the setting too: the header names it, and a missing one would read as off (Codex, #63)
    local capture = { mode = s(cap.mode, 16) }
    if type(cap.localsEnabled) == "boolean" then capture.localsEnabled = cap.localsEnabled end
    if hp then
        capture.health = { pause = { status = s(hp.status, 16), evidence = s(hp.evidence, 16), at = n(hp.at),
            session = n(hp.session), observedCalls = n(hp.observedCalls), deliveredAfter = n(hp.deliveredAfter),
            noticeSeen = n(hp.noticeSeen) } }
    end
    if fw then
        capture.forward = { suspended = fw.suspended == true, reason = s(fw.reason, 16), at = n(fw.at),
            elapsedMs = n(fw.elapsedMs), windowMs = n(fw.windowMs), thresholdMs = n(fw.thresholdMs),
            skipped = n(fw.skipped), timingUnavailable = n(fw.timingUnavailable) }
    end
    -- the addon the report is about, and who picked it (#51): the minimal report's heading and
    -- short text name the same addon as the full one, not the first installed
    local pl, a = r.player or {}, r.attribution or {}
    local player = pl.addon and { addon = s(pl.addon, 64), addonSource = s(pl.addonSource, 16) } or nil
    local attribution
    if a.suspect or a.named then
        attribution = {
            suspect = a.suspect and { addon = s(a.suspect.addon, 64), confidence = s(a.suspect.confidence, 16),
                from = a.suspect.from == "named" and "named" or nil } or nil,
            named = a.named and { addon = s(a.named.addon, 64), source = s(a.named.source, 16) } or nil,
        }
    end
    return {
        capture = capture, player = player, attribution = attribution,
        schema = Report.SCHEMA, reportId = Context.capped(r.reportId, 24), createdAt = n(r.createdAt),
        client = { version = Context.capped(r.client and r.client.version, 16),
            build = Context.capped(r.client and r.client.build, 16),
            locale = Context.capped(r.client and r.client.locale, 8) },
        problem = { kind = Context.capped(p.kind, 16), title = Context.capped(p.title, 200), count = n(p.count),
            countIncomplete = p.countIncomplete == true or nil,
            firstSeen = n(p.firstSeen), lastSeen = n(p.lastSeen) },
        addons = addons,
        -- the title comes from the first occurrence, which the trim steps keep to the last: its
        -- character unknown, the warning stays with the title (Codex, #64)
        privacy = { trimmed = { "all evidence: report too large" }, localsIncluded = false,
            characterUnknown = r.privacy and type(r.privacy.characterUnknown) == "number" and r.privacy.characterUnknown or nil },
    }
end

-- Whether a fitted report is the minimal one, its message, stack and explanations left out.
function Report.EvidenceLeftOut(r)
    local trimmed = type(r) == "table" and type(r.privacy) == "table" and r.privacy.trimmed
    return type(trimmed) == "table" and trimmed[1] == "all evidence: report too large"
end

-- JSON that fits Report.MAX_BYTES, trimming the structure (never the output).
-- Returns json, report (the possibly trimmed table); or nil, reason.
-- privacy.localsIncluded says what the fitted occurrences hold (#43); it is set before each
-- encoding, so the size measured is the size of what is shared.
function Report.Fit(r)
    r.privacy = r.privacy or {}
    r.privacy.localsIncluded = anyLocals(r.occurrences)
    r.privacy.characterUnknown = unknownCharacters(r.occurrences)
    local out, cut = encode(r)
    if not cut and #out <= Report.MAX_BYTES then return out, r end
    r.privacy.trimmed = r.privacy.trimmed or {}
    for _, step in ipairs(Report.TRIM_STEPS) do
        if step[2](r) ~= false then r.privacy.trimmed[#r.privacy.trimmed + 1] = step[1] end
        r.privacy.localsIncluded = anyLocals(r.occurrences)
        r.privacy.characterUnknown = unknownCharacters(r.occurrences)
        out, cut = encode(r)
        if not cut and #out <= Report.MAX_BYTES then return out, r end
    end
    local m = minimal(r)
    out, cut = Json.encode(m, { maxBytes = Report.MINIMAL_MAX + 1, arrays = Report.ARRAYS })
    if not cut and #out <= Report.MINIMAL_MAX then return out, m end
    return nil, "the report could not be built small enough"
end

-- Markdown ------------------------------------------------------------------------

local function when(t)
    if type(t) ~= "number" then return "?" end
    local d = rawget(_G, "date")
    return d and d("!%Y-%m-%d %H:%M UTC", t) or tostring(t)
end

local function fieldText(v)
    if type(v) == "string" then return v end
    if type(v) == "table" then
        if v.text then return v.text .. "\n[cut: " .. tostring(v.originalLength) .. " bytes in all]" end
        if v.restricted then return "[restricted: " .. tostring(v.reason) .. "]" end
        if v.unavailable then return "[not captured: " .. tostring(v.reason) .. "]" end
        if v.unsupported then return "[message was a " .. tostring(v.unsupported) .. ", not text]" end
    end
    return "[none]"
end

-- A trailing newline (a stack's) would become an indented blank line (#31).
local function indent(s) return "    " .. s:gsub("%s+$", ""):gsub("\n", "\n    ") end

-- The occurrences the Markdown shows: the first and the latest.
local function shownOccurrences(r)
    local occ = r.occurrences or {}
    if (r.problem and r.problem.kind) == "manual" or #occ == 0 then return {} end
    return #occ == 1 and { occ[1] } or { occ[1], occ[#occ] }
end

-- Why an occurrence has no locals, as a reader can follow it; other reasons are said as stored.
Report.LOCALS_WHY = {
    off = "the setting was off",
    event = "warnings and blocked actions have none",
    top = "captured briefly under the rate limit",
}

-- The "Not included" entry for locals, from the occurrences in the report (#43); nil when
-- the Markdown shows locals, or when "trimmed: locals" (or the minimal report) says it already.
function Report.LocalsNotIncluded(r)
    local occ = r.occurrences or {}
    if anyLocals(occ) then
        return not anyLocals(shownOccurrences(r)) and "locals (in the JSON version only)" or nil
    end
    local reasons, seen = {}, {}
    for _, o in ipairs(occ) do
        local l = o.locals
        local why = type(l) == "table" and type(l.reason) == "string" and l.reason or "none"
        if type(l) == "table" and l.restricted then why = "restricted" end
        -- an event never has locals; samples saved before #63 give the tier ("full") as the reason
        if why ~= "off" and why ~= "trimmed" and (o.entry == "event" or o.stackOrigin == "event") then why = "event" end
        if why ~= "trimmed" and not seen[why] then
            seen[why] = true
            reasons[#reasons + 1] = Report.LOCALS_WHY[why] or why
        end
    end
    return #reasons > 0 and ("locals (not captured: " .. concat(reasons, ", ") .. ")") or nil
end

function Report.Markdown(r)
    local L = {}
    local function add(s) L[#L + 1] = s end
    local p, c = r.problem or {}, r.client or {}
    -- the heading names the addon the report is about (#51), as the short text and the
    -- destination do; the addon only: its installed version may not be the one the evidence
    -- came from (each occurrence says which versions it was captured with)
    local subject = Report.Subject(r)
    local who = subject or "Unknown addon"
    add("## Bugsy report " .. tostring(r.reportId))
    if p.kind == "manual" then
        local version
        for _, ad in ipairs(r.addons or {}) do if ad.name == subject then version = ad.version end end
        add("**" .. who .. " " .. (version or "?") .. "** · reported by the player · " .. when(r.createdAt))
    else
        add(format("**%s** · %s · %s%d time%s · first %s, last %s", who, tostring(p.kind),
            p.countIncomplete and "at least " or "", p.count or 0, (p.count == 1) and "" or "s",
            when(p.firstSeen), when(p.lastSeen)))
    end
    -- the setting as it is now; what the evidence holds is in each occurrence and Not included (#43).
    -- Not known, it isn't said (Codex, #63).
    local setting = r.capture and r.capture.localsEnabled
    add(format("Client Forever %s (%s), %s · captured %s%s", tostring(c.version), tostring(c.build),
        tostring(c.locale), r.capture and r.capture.mode or "?",
        type(setting) == "boolean" and (" · locals setting " .. (setting and "on" or "off") .. " now") or ""))
    -- rendered from the structured fields, so a minimal report shows them too
    local hp = r.capture and type(r.capture.health) == "table" and r.capture.health.pause
    if type(hp) == "table" then
        add(format("Capture health: error reporting %s (evidence: %s; session %s; %s calls in one burst; %s received since)",
            hp.status == "reported" and "reported paused by the game" or "possibly paused by the game",
            tostring(hp.evidence), tostring(hp.session), tostring(hp.observedCalls), tostring(hp.deliveredAfter)))
    end
    local fw = r.capture and r.capture.forward
    if type(fw) == "table" and fw.suspended then
        add(format("Forwarding: suspended after a slow call (%s; %s ms, %s ms in the last second, threshold %s ms); %s errors not passed on",
            tostring(fw.reason), tostring(fw.elapsedMs and math.floor(fw.elapsedMs + 0.5)),
            tostring(fw.windowMs and math.floor(fw.windowMs + 0.5)), tostring(fw.thresholdMs), tostring(fw.skipped)))
    end
    add("")
    local pl = r.player or {}
    -- An addon the player picked is an answer on its own, even with every text left blank
    -- (Codex, #30), whether it changes Bugsy's reading or confirms it; Bugsy's preselection
    -- the player left as it was is not theirs, and stays in "Involved" (#51).
    local corrected = pl.addon and p.kind ~= "manual" and (pl.addonSource or "player") == "player"
    if pl.description or pl.doing or pl.happened or pl.expected or pl.steps or pl.noVisibleProblem or corrected then
        add("### What the player saw")
        if pl.noVisibleProblem then add("- No visible problem noticed.") end
        if pl.description then add("- Description: " .. fieldText(pl.description)) end
        if corrected then add("- The player names: " .. pl.addon) end
        if pl.doing then add("- Doing: " .. fieldText(pl.doing)) end
        if pl.happened then add("- Happened: " .. fieldText(pl.happened)) end
        if pl.expected then add("- Expected: " .. fieldText(pl.expected)) end
        if pl.steps then add("- Steps: " .. fieldText(pl.steps)) end
        add("")
    end
    local occ = r.occurrences or {}
    for i, o in ipairs(occ) do
        if i == 1 or i == #occ then
            local label = (i == 1) and "first occurrence" or "latest occurrence"
            if p.kind == "manual" then break end
            add(format("### Error (%s, build %s, %s)", label, tostring(o.build), when(o.at)))
            local then_ = {}
            for name, v in pairs(type(o.versions) == "table" and o.versions or {}) do
                if type(name) == "string" and type(v) == "string" then then_[#then_ + 1] = name .. " " .. v end
            end
            table.sort(then_)
            if #then_ > 0 then add("Captured with " .. concat(then_, ", ")) end
            add(indent(fieldText(o.message)))
            add("")
            add(indent(fieldText(o.stack)))
            if hasLocals(o) then
                add("")
                add("Locals:")
                add(indent(fieldText(o.locals)))
            end
            add("")
            if #occ == 1 then break end
        end
    end
    local a = r.attribution or {}
    add("### Involved (Bugsy's reading, not a verdict)")
    add("- Named by WoW: " .. (a.named and (a.named.addon .. " (" .. a.named.source .. ")") or "none"))
    local parts = {}
    for _, f in ipairs(a.inStack or {}) do
        if f.library then
            parts[#parts + 1] = f.library .. " (library" .. (f.host and (", copy in " .. f.host) or "") .. ")"
        else
            parts[#parts + 1] = f.folder
        end
    end
    add("- In the stack: " .. (#parts > 0 and concat(parts, "; ") or "no addon frames"))
    if a.suspect then
        add(format("- Appears involved: %s (%s: %s)", a.suspect.addon, a.suspect.confidence,
            concat(a.suspect.evidence or {}, "; ")))
    else
        add("- Appears involved: unknown")
    end
    if r.addons and #r.addons > 0 then
        local vs = {}
        for _, ad in ipairs(r.addons) do vs[#vs + 1] = ad.name .. " " .. (ad.version or "?") end
        add("- Installed when this report was prepared: " .. concat(vs, ", "))
    end
    add("")
    if r.explanations and #r.explanations > 0 then
        add("### Possible explanation (not a diagnosis)")
        for _, e in ipairs(r.explanations) do
            add(format("- %s r%d (%s): %s", e.id, e.rev, e.confidence, e.summary))
            add("  - Evidence: " .. concat(e.evidence or {}, "; "))
            add("  - To investigate: " .. e.investigate)
        end
        add("")
    end
    local nots = {}
    local locals = Report.LocalsNotIncluded(r)
    if locals then nots[#nots + 1] = locals end
    if p.sampledOut and p.sampledOut > 0 then nots[#nots + 1] = p.sampledOut .. " occurrences counted but not kept" end
    if p.unconfirmedRepeats and p.unconfirmedRepeats > 0 then
        nots[#nots + 1] = p.unconfirmedRepeats .. " more with the same message, stack not captured"
    end
    for _, t in ipairs(r.privacy and r.privacy.trimmed or {}) do nots[#nots + 1] = "trimmed: " .. t end
    for _, red in ipairs(r.privacy and r.privacy.redactions or {}) do
        nots[#nots + 1] = (red == "player-name" and "your character name" or "your realm name") .. " replaced"
    end
    -- said where the replacing is said, so the reader doesn't take it as complete (#42)
    local unknown = r.privacy and r.privacy.characterUnknown
    if type(unknown) == "number" and unknown > 0 then
        nots[#nots + 1] = format("%d occurrence%s older than Bugsy's note of the character: a name of one of "
            .. "your characters not played since may remain", unknown, unknown == 1 and "" or "s")
    end
    if #nots > 0 then
        add("### Not included")
        add("- " .. concat(nots, " · "))
    end
    -- Capture's caveats are sentences: one bullet each, not one long line (#31).
    local limits = r.capture and r.capture.limits or {}
    if #limits > 0 then
        if #nots > 0 then add("") end
        add("### Capture limits")
        for _, l in ipairs(limits) do add("- " .. tostring(l)) end
    end
    return concat(L, "\n")
end

-- The short plain-text version, for a CurseForge comment (#28: the owner's priority is a
-- convenient paste; CurseForge's comment box doesn't render Markdown). From an already
-- redacted report. At most SHORT_MAX characters; the stack keeps its top lines.
Report.SHORT_MAX = 1800
Report.SHORT_STACK = 8
function Report.Short(r)
    local L = {}
    local function add(s) L[#L + 1] = s end
    local p, c, a = r.problem or {}, r.client or {}, r.attribution or {}
    local pl = r.player or {}
    local versions = {}
    for _, ad in ipairs(r.addons or {}) do versions[ad.name] = ad.version end
    local who, source = Report.Subject(r)   -- as the Markdown heading and the destination (#51)
    -- The evidence is the latest occurrence: its versions are the ones it was captured with,
    -- which a later update doesn't change (as the Markdown keeps them apart; Codex, #30).
    local o = p.kind ~= "manual" and r.occurrences and r.occurrences[#r.occurrences] or nil
    add("Bug report from Bugsy: " .. (p.kind == "manual" and "reported by the player" or tostring(p.title)))
    if who then
        -- who picked it: the player, or Bugsy's reading the player left as it was (#51)
        local how = ""
        if source == "player" then
            how = p.kind == "manual" and "" or " (the player's choice)"
        elseif source == "suspect" then
            local conf = a.suspect and a.suspect.addon == who and a.suspect.confidence
            how = conf and (" (appears involved, " .. tostring(conf) .. " confidence)") or " (appears involved)"
        elseif source == "named" then
            how = " (named by WoW)"
        end
        local captured = o and type(o.versions) == "table" and type(o.versions[who]) == "string" and o.versions[who]
        local now = versions[who]
        if captured then
            add("Addon: " .. who .. " " .. captured .. how)
            if now and now ~= captured then add("Installed now: " .. who .. " " .. now) end
        elseif o then
            add("Addon: " .. who .. how .. ", installed now: " .. (now or "?"))
        else
            add("Addon: " .. who .. " " .. (now or "?") .. how)
        end
    else
        add("Addon: unknown")
    end
    if p.kind ~= "manual" then
        add(format("Seen %s%d time%s, last %s", p.countIncomplete and "at least " or "", p.count or 0,
            (p.count == 1) and "" or "s", when(p.lastSeen)))
    end
    -- only the fields the report has (Codex on #72: an older minimal report has no version)
    local cl = { "Client: WoW Forever" }
    if c.version ~= nil then cl[#cl + 1] = " " .. tostring(c.version) end
    if c.build ~= nil then cl[#cl + 1] = " (" .. tostring(c.build) .. ")" end
    if c.locale ~= nil then cl[#cl + 1] = ", " .. tostring(c.locale) end
    add(table.concat(cl))
    -- What this short version leaves to the other formats (#58), from the same report they
    -- are made of, each named where it really is (Codex on #72): the Markdown renders the first
    -- and the latest occurrence (this text shows the latest), their locals and the
    -- explanations; only the JSON has the occurrences between, addon context and breadcrumbs.
    if Report.EvidenceLeftOut(r) then
        add("Evidence: left out, the report was too large to include it.")
    else
        -- (a manual report has one occurrence, without locals: only its context can show)
        local both, json, occ = {}, {}, r.occurrences or {}
        if #occ > 1 then both[#both + 1] = "the first occurrence" end
        if #occ > 2 then json[#json + 1] = (#occ - 2) .. " more occurrence" .. (#occ > 3 and "s" or "") end
        local shownLocals = #occ > 0 and (hasLocals(occ[1]) or hasLocals(occ[#occ]))
        if shownLocals then both[#both + 1] = "local variables"
        elseif anyLocals(occ) then json[#json + 1] = "local variables" end
        if r.explanations and #r.explanations > 0 then both[#both + 1] = "Bugsy's possible explanation" end
        local ctx, crumbs
        for _, x in ipairs(occ) do
            if type(x.context) == "table" and x.context.values then ctx = true end
            if type(x.breadcrumbs) == "table" and x.breadcrumbs.items then crumbs = true end
        end
        if ctx then json[#json + 1] = "addon context" end
        if crumbs then json[#json + 1] = "breadcrumbs" end
        if #both > 0 then add("Also in the Markdown and JSON reports: " .. concat(both, ", ") .. ".") end
        if #json > 0 then add("In the JSON report only: " .. concat(json, ", ") .. ".") end
    end
    if pl.noVisibleProblem then add("No visible problem noticed.") end
    if pl.description then add("What happened: " .. fieldText(pl.description)) end
    if pl.expected then add("Expected: " .. fieldText(pl.expected)) end
    if pl.steps then add("Steps: " .. fieldText(pl.steps)) end
    if o then
        add("")
        add(format("Error (build %s, %s): %s", tostring(o.build), when(o.at), fieldText(o.message)))
        local stack = fieldText(o.stack)
        local lines, n = {}, 0
        for line in stack:gmatch("[^\n]+") do
            n = n + 1
            if n <= Report.SHORT_STACK then lines[#lines + 1] = line end
        end
        if #lines > 0 then
            add("Stack:")
            for _, l in ipairs(lines) do add("  " .. l) end
            if n > #lines then add("  (" .. (n - #lines) .. " more lines in the full report)") end
        end
    end
    local text = concat(L, "\n")
    if #text > Report.SHORT_MAX then
        text = text:sub(1, Report.SHORT_MAX - 40):gsub("[\192-\255][\128-\191]*$", "") .. "\n(cut: see the full report)"
    end
    return text
end

-- A problem's text with the account's own names replaced, as a report would (#49: Copy
-- details). Returns the text, the kinds replaced, and how many of the problem's samples
-- were captured before Bugsy noted the character.
function Report.RedactText(text, p)
    local samples = {}
    for _, s in ipairs(p and p.first or {}) do samples[#samples + 1] = s end
    for _, s in ipairs(p and p.last or {}) do samples[#samples + 1] = s end
    local box = { text = text }
    local kinds = Report.Redact(box, Report.Identities(samples))
    local unknown = 0
    for _, s in ipairs(samples) do if type(s.by) ~= "table" then unknown = unknown + 1 end end
    return box.text, kinds, unknown
end

-- The texts the report window offers: redacted, fitted. Returns markdown, json, and the
-- fitted report both were made from (its privacy is what they share, #43); or nil, reason.
function Report.Render(r)
    -- every character of the account, and the samples' own (#42); a manual report: the account's
    Report.Redact(r, identitiesOf[r] or Report.Identities())
    local json, fitted = Report.Fit(r)
    if not json then return nil, fitted end
    return Report.Markdown(fitted), json, fitted
end

ns._test = ns._test or {}
ns._test.Report = Report
