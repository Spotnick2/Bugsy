-- Store.lua: incidents (DESIGN.md §4). Turns drained records into problems in
-- BugsyDB: signatures, grouping, samples, call paths, versions, sessions, mutes,
-- caps and eviction, clearing. Runs only in the drain or on the player's request.

local ADDON, ns = ...
local Safe, API, Sig, Capture, Attr, Context = ns.Safe, ns.API, ns.Signature, ns.Capture, ns.Attribution, ns.Context
local Store = {}
ns.Store = Store

Store.FORMAT = ns.DB_FORMAT
Store.MAX_PROBLEMS = 300
Store.MAX_MUTES = 200
Store.FIRST, Store.LAST = 2, 3
Store.CALL_PATHS = 20
Store.ADDONS, Store.VERSIONS = 8, 10
Store.RECENT_SESSIONS = 3
Store.MAX_CHARACTERS = 50   -- the account's characters a report replaces the names of (#42)
Store.TITLE_MAX = 200
-- New problems a session may create; past it, a new one is only counted, so one
-- session's flood of unique errors cannot evict every older problem.
Store.MAX_NEW_PER_SESSION = 150

local db
local listeners = {}

function Store.db() return db end
function Store.session() return db and db.session end

function Store.OnChange(fn) listeners[#listeners + 1] = fn end
-- Once the session is ending (#54, Codex on #70), records are stored without telling anyone:
-- no notice, sound or redraw from inside the error handler during teardown.
local quiet = false
function Store.Quiet() quiet = true end
local function changed(what, problem)
    if quiet then return end
    for _, fn in ipairs(listeners) do pcall(fn, what, problem) end
end

-- What the session's end found (#54): saved for the next session, which only reads it (the
-- probe's P16 check). Small and bounded: an event list, three counts and the session.
function Store.NoteExit(e)
    if not db or type(e) ~= "table" then return end
    local events = {}
    for i = 1, math.min(#(e.events or {}), 4) do events[i] = tostring(e.events[i]) end
    db.lastExit = { session = db.session, events = events, records = e.records, counts = e.counts, late = e.late }
end

-- Loading -------------------------------------------------------------------

local function randomHex(n)
    local out = {}
    for i = 1, n do out[i] = string.format("%x", math.random(0, 15)) end
    return table.concat(out)
end
Store.randomHex = randomHex

local function isCount(v) return type(v) == "number" and v == v and v >= 0 and v < 2 ^ 53 end

-- A problem read back from disk is untrusted: keep it only if its shape holds,
-- then rebuild every nested field a caller relies on (Codex, PR #2).
local function validProblem(id, p)
    return type(id) == "string" and #id <= 40 and type(p) == "table" and p.id == id
        and type(p.kind) == "string" and isCount(p.count) and type(p.title) == "string"
        and isCount(p.firstSeen) and isCount(p.lastSeen) and isCount(p.lastSession)
end

local function isStr(v, max) return type(v) == "string" and (max == nil or #v <= max) end
local function optStr(v, max) return v == nil or isStr(v, max) end

-- What a load left out of the saved history (#50): entries past a cap or damaged, and
-- evidence cut to the capture limits. Counted while one adoption runs, then into stats.trimmed.
local trimmed = 0

-- A list rebuilt from its array part: each entry through fn (nil drops it), at most
-- max entries (the first ones, or the last ones with fromEnd). It stops once max are
-- kept, so a damaged list's excess is never cleaned or copied (#50). Returns the list
-- and how many entries it left out, which are counted in `trimmed`.
local function cleanList(list, max, fn, fromEnd)
    local out = {}
    if type(list) ~= "table" then return out, 0 end
    local n = 0
    for _ in ipairs(list) do n = n + 1 end
    local i, step = 1, 1
    if fromEnd then i, step = n, -1 end
    while i >= 1 and i <= n and #out < max do
        local c = fn(list[i])
        if c ~= nil then out[#out + 1] = c end
        i = i + step
    end
    if fromEnd then
        for a = 1, math.floor(#out / 2) do
            local b = #out - a + 1
            out[a], out[b] = out[b], out[a]
        end
    end
    trimmed = trimmed + (n - #out)
    return out, n - #out
end

local function str(v) return isStr(v, 512) and v or nil end

-- One of the account's characters (#42): { full = "First Surname", realm }. Local
-- bookkeeping only: a report uses it to replace the player's own names, never exports it.
local function cleanIdentity(v)
    if type(v) ~= "table" or not isStr(v.full, 64) or v.full == "" or not optStr(v.realm, 64) then return nil end
    return { full = v.full, realm = v.realm ~= "" and v.realm or nil, seen = isCount(v.seen) and v.seen or nil }
end
Store.cleanIdentity = cleanIdentity

-- A marker as REPORT-SCHEMA has them, rebuilt from its known fields; nil when it isn't one.
local function cleanMarker(v)
    if type(v) ~= "table" then return nil end
    if (v.restricted == true or v.unavailable == true) and optStr(v.reason, 200) then
        return { restricted = v.restricted == true or nil, unavailable = v.unavailable == true or nil, reason = v.reason }
    end
    if isStr(v.unsupported, 16) then return { unsupported = v.unsupported } end
end

-- Stored evidence (message, stack, locals): a string, a cut string or a marker, rebuilt
-- from its known fields and held to the capture limit of its field (#50: a saved string
-- longer than capture keeps is cut as capture cuts it, and counted).
local function cleanEvidence(v, limit)
    if type(v) == "string" then
        if #v <= limit then return v end
        trimmed = trimmed + 1
        return Safe.cut(v, limit)
    end
    if type(v) == "table" and type(v.text) == "string" then
        local text, length = v.text, isCount(v.originalLength) and v.originalLength or nil
        if #text > limit then
            trimmed = trimmed + 1
            text = Safe.cut(text, limit).text
            length = math.max(length or 0, #v.text)
        end
        local cut = v.truncated == true or #text < #v.text
        return { text = text, truncated = cut or nil, originalLength = cut and (length or #v.text) or length }
    end
    return cleanMarker(v) or { unavailable = true, reason = "damaged" }
end

-- A sample's scalar facts: a boolean, a finite number or a short string; else nil.
local function scalar(v, max)
    local t = type(v)
    if t == "boolean" then return v end
    if t == "number" then return (v == v and v > -2 ^ 53 and v < 2 ^ 53) and v or nil end
    if t == "string" and #v <= (max or 64) then return v end
end

-- The involved addons' versions a sample keeps: the names attribution can give (the
-- suspect, 20 stack frames, the named addon), with room to spare.
Store.SAMPLE_VERSIONS = 24

-- A sample rebuilt from the fields Store.record writes (#50): a report copies a sample
-- whole, so a saved field nothing writes would otherwise reach it unbounded.
local function cleanSample(s)
    if type(s) ~= "table" then return nil end
    local o = {}
    for _, k in ipairs({ "provider", "tier", "stackOrigin", "exactSignature", "entry" }) do
        if isStr(s[k], 64) then o[k] = s[k] end
    end
    if type(s.build) == "number" or isStr(s.build, 16) then o.build = scalar(s.build, 16) end
    for _, k in ipairs({ "at", "session", "observedAt", "count" }) do
        if isCount(s[k]) then o[k] = s[k] end
    end
    if type(s.uptime) == "number" then o.uptime = scalar(s.uptime) end
    o.atApproximate = s.atApproximate == true or nil
    -- at capture, or markers on a backfill
    if type(s.inCombat) == "boolean" then o.inCombat = s.inCombat else o.inCombat = cleanMarker(s.inCombat) end
    o.instanceType = scalar(s.instanceType, 32) or cleanMarker(s.instanceType)
    o.taintLog = scalar(s.taintLog, 16) or cleanMarker(s.taintLog)
    o.message = cleanEvidence(s.message, Capture.LIMIT.message)
    o.stack = cleanEvidence(s.stack, Capture.LIMIT.stack)
    o.locals = cleanEvidence(s.locals, Capture.LIMIT.locals)
    o.by = cleanIdentity(s.by)
    if o.by then o.by.seen = nil end
    local e = s.event
    if type(e) == "table" and optStr(e.name, 64) and optStr(e.addon, 200) and optStr(e.func, 200) then
        o.event = { name = e.name, addon = e.addon, func = e.func }
    end
    local h = s.handled
    if type(h) == "table" and optStr(h.reporter, 200) and optStr(h.operation, 200) then
        o.handled = { reporter = h.reporter, operation = h.operation }
    end
    local versions, n = {}, 0
    if type(s.versions) == "table" then
        for name, v in pairs(s.versions) do
            if isStr(name, 64) and isStr(v, 32) then
                if n < Store.SAMPLE_VERSIONS then versions[name] = v; n = n + 1
                else trimmed = trimmed + 1 end
            end
        end
    end
    o.versions = versions
    return o
end

local function cleanAddon(a)
    if type(a) ~= "table" or not isStr(a.name, 64) then return nil end
    local versions, n = {}, 0
    if type(a.versions) == "table" then
        for v, count in pairs(a.versions) do
            if isStr(v, 32) and isCount(count) and (v == "other" or n < Store.VERSIONS) then
                versions[v] = count
                if v ~= "other" then n = n + 1 end
            end
        end
    end
    return { name = a.name, versions = versions, versionCount = n }
end

-- Attribution as Attr.attribute writes it, rebuilt from those fields (Codex on #80): a report
-- copies it whole, so a saved extra key on it, on named, on suspect or on a frame would
-- otherwise reach the report at any size.
local function cleanAttribution(a)
    if type(a) ~= "table" then return nil end
    local out = {}
    local named, suspect = a.named, a.suspect
    if named ~= nil then
        if type(named) ~= "table" or not isStr(named.addon, 200) or not isStr(named.source, 64) then return nil end
        out.named = { addon = named.addon, source = named.source }
    end
    if suspect ~= nil then
        if type(suspect) ~= "table" or not isStr(suspect.addon, 200) or not isStr(suspect.confidence, 16)
            or not optStr(suspect.library, 200) then
            return nil
        end
        -- `from` (#51): the one value it has, "named" (the game's naming is all there is)
        out.suspect = { addon = suspect.addon, confidence = suspect.confidence, library = suspect.library,
            from = suspect.from == "named" and "named" or nil, evidence = cleanList(suspect.evidence, 10, str) }
    end
    out.inStack = cleanList(a.inStack, 20, function(f)
        if type(f) == "table" and isStr(f.folder, 200) and optStr(f.library, 200) and optStr(f.host, 200) then
            return { folder = f.folder, library = f.library, host = f.host }
        end
    end)
    return out
end

local function optCount(v) return isCount(v) and v or nil end

-- Call paths keyed by an older rule (#57: before PATH_ALGO, by the exact signature, which
-- holds the raw message, so one caller with two object addresses counted twice). The old
-- keys can't be converted: the paths are rebuilt from the samples kept (the first 2 and the
-- last 3), and when the old record held more than that rebuilds, the count is a lower bound
-- (`callPathsPartial`), never a guess either way. Once per problem: it then has PATH_ALGO.
local function rekeyPaths(p)
    if p.pathAlgo == Sig.PATH_ALGO then return end
    -- The old keys were exact signatures. The rebuilt count is complete only when each old key
    -- is one of a kept sample's exact signatures (so its stack is known) and none overflowed;
    -- otherwise a lower bound (Codex on #73: comparing counts called a complete one partial).
    local paths, seen, known = {}, {}, {}
    for _, list in ipairs({ p.first, p.last }) do
        for _, s in ipairs(list) do
            if type(s.exactSignature) == "string" then known[s.exactSignature] = true end
            local key = Sig.path(p.kind, Safe.text(s.stack))
            if not seen[key] and #paths < Store.CALL_PATHS then seen[key] = true; paths[#paths + 1] = key end
        end
    end
    local partial = (p.callPathsOverflow or 0) > 0
    for _, old in ipairs(p.callPaths) do
        if not known[old] then partial = true end
    end
    p.callPaths = paths
    p.callPathsOverflow = nil
    p.callPathsPartial = partial or nil
    p.pathAlgo = Sig.PATH_ALGO
end

local function repairProblem(p)
    if #p.title > Store.TITLE_MAX then p.title = p.title:sub(1, Store.TITLE_MAX); trimmed = trimmed + 1 end
    if not optStr(p.sigAlgo, 8) then p.sigAlgo = nil end
    if not optStr(p.messageKey, 40) then p.messageKey = nil end
    p.firstSession = optCount(p.firstSession) or p.lastSession
    p.sessionCount = optCount(p.sessionCount) or 1
    p.sampledOut = optCount(p.sampledOut) or 0
    p.unconfirmedRepeats = optCount(p.unconfirmedRepeats)
    p.callPathsOverflow = optCount(p.callPathsOverflow)
    p.addonsOverflow = optCount(p.addonsOverflow)
    for _, k in ipairs({ "countIncomplete", "restricted", "bucket", "muted", "noise" }) do
        p[k] = p[k] == true or nil
    end
    p.recentSessions = cleanList(p.recentSessions, Store.RECENT_SESSIONS, optCount, true)
    p.callPaths = cleanList(p.callPaths, Store.CALL_PATHS, function(v) return isStr(v, 64) and v or nil end)
    p.callPathsPartial = p.callPathsPartial == true or nil
    p.addons = cleanList(p.addons, Store.ADDONS, cleanAddon)
    -- samples left out (past their caps, or damaged) are occurrences counted but not kept (#50)
    local lostFirst, lostLast
    p.first, lostFirst = cleanList(p.first, Store.FIRST, cleanSample)
    p.last, lostLast = cleanList(p.last, Store.LAST, cleanSample, true)
    p.sampledOut = p.sampledOut + lostFirst + lostLast
    p.attribution = cleanAttribution(p.attribution)
    rekeyPaths(p)
end
Store._repair = repairProblem

-- A signature into the mute list (at most MAX_MUTES, the oldest out): of the database in
-- use, or of the one being adopted (d).
local function addMute(id, at, d)
    d = d or db
    if not d.mutes[id] then
        if d.muteCount >= Store.MAX_MUTES then
            local oldest, oldestAt
            for k, t in pairs(d.mutes) do
                if not oldestAt or t < oldestAt then oldest, oldestAt = k, t end
            end
            if oldest then d.mutes[oldest] = nil; d.muteCount = d.muteCount - 1 end
        end
        d.muteCount = d.muteCount + 1
    end
    d.mutes[id] = at or API.Now()
end

-- Which of two problems eviction takes first: a non-muted one before a muted one, then the
-- oldest by lastSeen, then (so the choice never depends on table order) the smaller id.
local function evictsFirst(a, b)
    if (a.muted == true) ~= (b.muted == true) then return b.muted == true end
    if a.lastSeen ~= b.lastSeen then return a.lastSeen < b.lastSeen end
    return a.id < b.id
end
Store.evictsFirst = evictsFirst

function Store.adopt(saved)
    trimmed = 0
    local fresh = type(saved) ~= "table" or saved.format ~= Store.FORMAT
    if fresh then saved = { format = Store.FORMAT } end
    saved.stats = type(saved.stats) == "table" and saved.stats or {}
    for _, k in ipairs({ "evicted", "dropped" }) do
        if not isCount(saved.stats[k]) then saved.stats[k] = 0 end
    end
    if type(saved.sourceId) ~= "string" or not saved.sourceId:match("^%x+$") or #saved.sourceId ~= 16 then
        saved.sourceId = randomHex(16)
    end
    if not isCount(saved.session) then saved.session = 0 end
    saved.session = saved.session + 1
    if type(saved.settings) ~= "table" then saved.settings = {} end
    saved.settings.locals = saved.settings.locals == true
    saved.settings.notices = saved.settings.notices ~= false
    saved.settings.sound = saved.settings.sound ~= false
    -- the chosen alert sound's FileDataID (#19); Bugsy.lua maps an unknown one to the default
    if type(saved.settings.soundId) ~= "number" then saved.settings.soundId = nil end
    -- The minimap button's place and shown state: LibDBIcon's own table (#26). Made or
    -- repaired here, once: LibDBIcon keeps a reference to it, so it's never replaced after.
    if type(saved.minimap) ~= "table" then saved.minimap = {} end
    if saved.minimap.hide ~= nil and type(saved.minimap.hide) ~= "boolean" then saved.minimap.hide = nil end
    if saved.minimap.minimapPos ~= nil and type(saved.minimap.minimapPos) ~= "number" then saved.minimap.minimapPos = nil end
    saved.settings.front = saved.settings.front ~= false
    saved.settings.hidePopups = saved.settings.hidePopups ~= false   -- B-18 (#33)
    -- The window's look (#28): the own look and following Glass UI (on by default, as every
    -- suite member); the window's place and size. Junk reads as the default.
    if saved.settings.look ~= "forever" and saved.settings.look ~= "pearl" then saved.settings.look = nil end
    if saved.settings.followGlassUI ~= nil and type(saved.settings.followGlassUI) ~= "boolean" then saved.settings.followGlassUI = nil end
    if type(saved.window) ~= "table" then saved.window = nil
    else
        for _, k in ipairs({ "left", "top", "w", "h" }) do
            if saved.window[k] ~= nil and (type(saved.window[k]) ~= "number" or saved.window[k] ~= saved.window[k]) then saved.window[k] = nil end
        end
    end

    local problems = type(saved.problems) == "table" and saved.problems or {}
    -- the previous session's end (#54): kept when well-formed, else dropped
    local le = saved.lastExit
    if type(le) ~= "table" or not isCount(le.session) or not isCount(le.records) or not isCount(le.counts)
        or not isCount(le.late) then
        saved.lastExit = nil
    else
        le.events = cleanList(le.events, 4, function(v) return isStr(v, 32) and v or nil end)
    end
    local mutes, m = {}, 0
    if type(saved.mutes) == "table" then
        for id, at in pairs(saved.mutes) do
            if type(id) == "string" and #id <= 40 and isCount(at) then
                if m < Store.MAX_MUTES then mutes[id] = at; m = m + 1 else trimmed = trimmed + 1 end
            end
        end
    end
    saved.mutes, saved.muteCount = mutes, m

    -- Problems: the header checked first (cheap), then over the cap (#50) the ones eviction
    -- would take, chosen once in its order: a history saved with more than MAX_PROBLEMS
    -- loads at the cap, as if each extra one had been evicted (muted ones keep their mute),
    -- and only the problems kept are repaired.
    local valid, n = {}, 0
    for id, p in pairs(problems) do
        if validProblem(id, p) then valid[#valid + 1] = p; n = n + 1
        else saved.stats.dropped = saved.stats.dropped + 1 end
    end
    if n > Store.MAX_PROBLEMS then table.sort(valid, evictsFirst) end
    local kept, k = {}, 0
    for i = 1, n do
        local p = valid[i]
        if i <= n - Store.MAX_PROBLEMS then
            if p.muted == true then addMute(p.id, nil, saved) end
            saved.stats.evicted = saved.stats.evicted + 1
        elseif pcall(repairProblem, p) then kept[p.id] = p; k = k + 1
        else saved.stats.dropped = saved.stats.dropped + 1 end
    end
    saved.problems = kept
    saved.problemCount = k
    saved.characters = cleanList(saved.characters, Store.MAX_CHARACTERS, cleanIdentity)
    saved.stats.newCapped = isCount(saved.stats.newCapped) and saved.stats.newCapped or 0
    -- what loads have left out of the saved history, over every load (#50)
    saved.stats.trimmed = (isCount(saved.stats.trimmed) and saved.stats.trimmed or 0) + trimmed
    Store.sessionNew = 0
    Store.character = nil
    db = saved
    return db
end

-- The character playing now (#42): stamped on each sample this session, and kept in the
-- account's list (the most recently seen MAX_CHARACTERS), so a report prepared on another
-- character still replaces this one's names. Called at load and at login; nil is ignored.
function Store.NoteCharacter(identity)
    local id = cleanIdentity(identity)
    if not (db and id) then return end
    id.seen = nil
    Store.character = id
    local list, now = db.characters, API.Now()
    for _, c in ipairs(list) do
        if c.full == id.full and c.realm == id.realm then c.seen = now; return end
    end
    list[#list + 1] = { full = id.full, realm = id.realm, seen = now }
    if #list > Store.MAX_CHARACTERS then
        local oldest = 1
        for i, c in ipairs(list) do if (c.seen or 0) < (list[oldest].seen or 0) then oldest = i end end
        table.remove(list, oldest)
    end
end

-- Mutes ---------------------------------------------------------------------

function Store.SetMuted(id, on)
    local p = db and db.problems[id]
    if not p then return false end
    p.muted = on and true or nil
    if on then addMute(id)
    elseif db.mutes[id] then db.mutes[id] = nil; db.muteCount = db.muteCount - 1 end
    changed("mute", p)
    return true
end

-- Eviction -------------------------------------------------------------------

local function remove(id)
    if db.problems[id] then db.problems[id] = nil; db.problemCount = db.problemCount - 1 end
end

-- The oldest non-muted problem, or with every one muted the oldest muted (DESIGN §4), in
-- evictsFirst's order: the same choice adoption makes over the cap (#50).
local function evictOne()
    local victim
    for _, p in pairs(db.problems) do
        if not victim or evictsFirst(p, victim) then victim = p end
    end
    if victim then
        if victim.muted then addMute(victim.id) end   -- it stays muted when it comes back
        remove(victim.id)
        db.stats.evicted = db.stats.evicted + 1
    end
end

-- Recording -------------------------------------------------------------------

local function firstLine(s)
    local line = s:match("^[^\n]*") or s
    if #line > Store.TITLE_MAX then line = line:sub(1, Store.TITLE_MAX) end
    return line
end

local function noteSession(p, session)
    if p.lastSession ~= session then
        p.sessionCount = (p.sessionCount or 0) + 1
        p.lastSession = session
    end
    local recent = p.recentSessions
    if recent[#recent] ~= session then
        recent[#recent + 1] = session
        if #recent > Store.RECENT_SESSIONS then table.remove(recent, 1) end
    end
end

local function noteCallPath(p, path)
    for _, e in ipairs(p.callPaths) do if e == path then return end end
    if #p.callPaths < Store.CALL_PATHS then p.callPaths[#p.callPaths + 1] = path
    else p.callPathsOverflow = (p.callPathsOverflow or 0) + 1 end   -- occurrences on paths not kept, not paths
end

-- The involved addons of one occurrence, and their versions, into the problem.
local function noteAddons(p, names)
    local versions = {}
    for _, name in ipairs(names) do
        local info = Context.addonInfo(name)
        if info then
            versions[info.name] = info.version or "unknown"
            local entry
            for _, a in ipairs(p.addons) do if a.name == info.name then entry = a; break end end
            if not entry then
                if #p.addons < Store.ADDONS then
                    entry = { name = info.name, versions = {}, versionCount = 0 }
                    p.addons[#p.addons + 1] = entry
                else
                    p.addonsOverflow = (p.addonsOverflow or 0) + 1
                end
            end
            if entry then
                local v = info.version or "unknown"
                if entry.versions[v] then entry.versions[v] = entry.versions[v] + 1
                elseif entry.versionCount < Store.VERSIONS then
                    entry.versions[v] = 1; entry.versionCount = entry.versionCount + 1
                else
                    entry.versions.other = (entry.versions.other or 0) + 1
                end
            end
        end
    end
    return versions
end

-- Add a sample: the first FIRST kept forever, the last LAST as a ring in which a
-- weaker sample (top or count tier) evicts the oldest weaker one first, so full-stack evidence survives.
local function noteSample(p, occ)
    if #p.first < Store.FIRST then p.first[#p.first + 1] = occ; return end
    local last = p.last
    if #last < Store.LAST then last[#last + 1] = occ; return end
    local victim = 1
    if occ.tier ~= "full" then
        for i, s in ipairs(last) do if s.tier ~= "full" then victim = i; break end end
    end
    table.remove(last, victim)
    last[#last + 1] = occ
    p.sampledOut = (p.sampledOut or 0) + 1
end

-- The names involved in an occurrence: the suspect, the stack's addons, the named one.
local function involvedNames(attr)
    local names, seen = {}, {}
    local function add(n)
        if n and n ~= "" and not seen[n] and not n:match("^Blizzard_") then seen[n] = true; names[#names + 1] = n end
    end
    if attr.suspect then add(attr.suspect.addon) end
    for _, f in ipairs(attr.inStack) do add(f.host or f.folder) end
    if attr.named then add(attr.named.addon) end
    return names
end

-- One drained record (Capture's shape) into its problem.
function Store.record(rec)
    if not db then return end
    local kind = rec.kind
    local text = type(rec.message) == "string" and rec.message or Safe.text(rec.message)
    if not text and type(rec.message) == "table" and rec.message.unsupported then
        text = "<unsupported message: " .. tostring(rec.message.unsupported) .. ">"
    end
    local stackText = Safe.text(rec.stack)
    local exact, group, bucket = Sig.compute(kind, text, stackText)
    local session = db.session
    local now = API.Now()
    local count = isCount(rec.count) and rec.count or 1

    local attr = Attr.attribute({ kind = kind, message = text, stack = stackText,
        actionAddon = rec.event and rec.event.addon or nil })

    local p = db.problems[group]
    local isNew = not p
    if isNew then
        if Store.sessionNew >= Store.MAX_NEW_PER_SESSION then
            local s = Capture.state.stats.suppressed
            s[kind] = (s[kind] or 0) + count
            db.stats.newCapped = db.stats.newCapped + 1
            return
        end
        Store.sessionNew = Store.sessionNew + 1
        if db.problemCount >= Store.MAX_PROBLEMS then evictOne() end
        local title
        if text then title = firstLine(text)
        elseif bucket then title = "Restricted errors: details unavailable (may be unrelated)"
        else title = "Restricted message at " .. (Sig.where(Sig.lines(stackText)) or "?") end
        p = { id = group, sigAlgo = Sig.ALGO, pathAlgo = Sig.PATH_ALGO, kind = kind, title = title, messageKey = rec.key,
            restricted = text == nil or nil, bucket = bucket or nil,
            count = 0, firstSeen = rec.at or now, lastSeen = rec.at or now,
            firstSession = session, lastSession = session, sessionCount = 1, recentSessions = {},
            callPaths = {}, addons = {}, first = {}, last = {}, sampledOut = 0,
            muted = db.mutes[group] and true or nil }
        db.problems[group] = p
        db.problemCount = db.problemCount + 1
    end
    local firstThisSession = isNew or p.lastSession ~= session
    p.count = p.count + count
    if rec.countIncomplete then p.countIncomplete = true end
    local at = rec.at or now
    if at > p.lastSeen then p.lastSeen = at end
    if at < p.firstSeen then p.firstSeen = at end
    noteSession(p, session)
    noteCallPath(p, Sig.path(kind, stackText))   -- #57: the stack, not the raw message
    local versions = noteAddons(p, involvedNames(attr))
    p.attribution = attr                    -- the latest reading; samples keep the evidence

    local occ = { at = at, atApproximate = rec.atApproximate, uptime = rec.uptime, session = session,
        build = Context.client().build, provider = rec.provider, tier = rec.tier, entry = rec.entry,
        stackOrigin = rec.stackOrigin, observedAt = rec.observedAt or now,
        inCombat = rec.inCombat, instanceType = rec.instanceType, taintLog = rec.taintLog,
        message = rec.message, stack = rec.stack, locals = rec.locals, exactSignature = exact,
        event = rec.event, handled = rec.handled, versions = versions, count = count,
        -- the character it was captured on (#42): local, a report removes it
        by = Store.character and { full = Store.character.full, realm = Store.character.realm } or nil }
    noteSample(p, occ)
    if count > 1 then p.sampledOut = (p.sampledOut or 0) + count - 1 end
    -- "new" = new to this session: a known problem coming back gets its notice too
    changed(firstThisSession and "new" or "update", p)
end

-- A count-tier entry: unconfirmed repeats of the one problem with this message key
-- seen this session. With no such problem and a message head (a message not seen
-- this session, past the capture budget), a stackless problem keeps its text.
-- Otherwise (two or more candidates, or no head) this session's suppressed counter.
function Store.count(kind, key, n, head)
    if not db then return end
    local match, matches = nil, 0
    for _, p in pairs(db.problems) do
        if p.messageKey == key and p.kind == kind and p.lastSession == db.session then
            match, matches = p, matches + 1
            if matches > 1 then break end
        end
    end
    if matches == 1 then
        match.unconfirmedRepeats = (match.unconfirmedRepeats or 0) + n
        changed("update", match)
    elseif matches == 0 and type(head) == "string" then
        Store.record({ kind = kind, tier = "count", provider = "native", stackOrigin = "none",
            message = head, stack = { unavailable = true, reason = "flood: over the capture budget" },
            locals = { unavailable = true, reason = "flood" }, key = key, count = n, at = API.Now() })
    else
        local s = Capture.state.stats.suppressed
        s[kind] = (s[kind] or 0) + n
    end
end

-- Queries and clearing ------------------------------------------------------------

-- filter: "session" | "previous" | "all"; showMuted: bool. Newest first.
function Store.List(filter, showMuted)
    local out = {}
    if not db then return out end
    local session = db.session
    for _, p in pairs(db.problems) do
        local inFilter = filter == "all" or (filter == "session" and p.lastSession == session)
        if filter == "previous" then
            for _, s in ipairs(p.recentSessions) do if s == session - 1 then inFilter = true; break end end
        end
        if inFilter and (showMuted or not p.muted) then out[#out + 1] = p end
    end
    table.sort(out, function(a, b)
        if a.lastSeen ~= b.lastSeen then return a.lastSeen > b.lastSeen end
        return a.id < b.id
    end)
    return out
end

function Store.Get(id) return db and db.problems[id] end

-- what: a problem id, "session" (problems seen this session) or "all".
function Store.Clear(what, alsoMutes)
    if not db then return 0 end
    local n = 0
    if what == "all" or what == "session" then
        local ids = {}
        for id, p in pairs(db.problems) do
            if what == "all" or p.lastSession == db.session then ids[#ids + 1] = id end
        end
        for _, id in ipairs(ids) do remove(id); n = n + 1 end
    elseif db.problems[what] then
        remove(what); n = 1
    end
    if alsoMutes then db.mutes, db.muteCount = {}, 0 end
    changed("clear")
    return n
end

ns._test = ns._test or {}
ns._test.Store = Store
