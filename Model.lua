-- Model.lua: what the window shows, as plain functions over the store and the report
-- builder (#28), so the rules are tested without frames:
--   - which problems a tab, a search and the muted switch leave visible, and a selection
--     that never stays on a hidden problem;
--   - the addon a problem points at, honestly ("Unknown source"), and whether that addon
--     was made for an older client (out of date after a patch day);
--   - the capture's health in plain words, and which empty state applies;
--   - the addon picker's choices;
--   - the report draft: answers kept across steps, and a rendered report that is never
--     stale (any change bumps the draft's version; copying always renders the current one).

local ADDON, ns = ...
local G, API, Safe, L = ns.G, ns.API, ns.Safe, ns.L
local M = {}
ns.Model = M

------------------------------------------------------------
-- A problem's addon
------------------------------------------------------------

-- The addon a problem points at: name, how ("suspect" | "named"), confidence; or nil. A
-- suspect made from the game's naming alone (no addon frame) is "named" (#51).
function M.AddonOf(p)
    local a = p and p.attribution
    if a and a.suspect and a.suspect.addon then
        return a.suspect.addon, a.suspect.from == "named" and "named" or "suspect", a.suspect.confidence
    end
    if a and a.named and a.named.addon then return a.named.addon, "named" end
    return nil
end

-- An addon's friendly title (its TOC Title, colour codes and textures removed), else its name.
function M.Title(name)
    if not name then return nil end
    local t = API.AddOnMetadata(name, "Title")
    if type(t) ~= "string" or t == "" then return name end
    t = t:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", ""):gsub("|T.-|t", ""):gsub("|A.-|a", "")
    t = t:gsub("^%s+", ""):gsub("%s+$", "")
    return t ~= "" and t or name
end

function M.AddonLabel(p)
    local name = M.AddonOf(p)
    return name and M.Title(name) or L["Unknown source"]
end

-- An addon's own icon from its TOC (IconTexture: a path or a file ID), or nil.
function M.Icon(name)
    if not name then return nil end
    local v = API.AddOnMetadata(name, "IconTexture")
    if type(v) ~= "string" or v == "" then return nil end
    return tonumber(v) or v
end

-- Made for another client: "old" (an older interface: out of date after a patch day),
-- "other" (a different one), or nil (current, or unknown). Numbers only (D15).
function M.Staleness(name)
    if not name then return nil end
    local iface = API.AddOnInterface(name)
    local client = API.Build().interface
    if type(iface) ~= "number" or type(client) ~= "number" or iface == client then return nil end
    return iface < client and "old" or "other", iface, client
end

------------------------------------------------------------
-- Time
------------------------------------------------------------

function M.Ago(t, now)
    now = now or API.Now()
    if type(t) ~= "number" or type(now) ~= "number" then return "" end
    local d = now - t
    if d < 45 then return L["just now"] end
    if d < 3600 then return (L["%d min ago"]):format(math.max(1, math.floor(d / 60 + 0.5))) end
    if d < 86400 then return (L["%d h ago"]):format(math.floor(d / 3600 + 0.5)) end
    local days = math.floor(d / 86400 + 0.5)
    if days < 2 then return L["yesterday"] end
    if days < 14 then return (L["%d days ago"]):format(days) end
    local date = G("date")
    return date and date("%Y-%m-%d", t) or ""
end

------------------------------------------------------------
-- The list
------------------------------------------------------------

-- A search's words, folded (#84): each must be found, in any order. Nil for a blank query
-- (everything matches).
local function words(query)
    if type(query) ~= "string" then return nil end
    local out = {}
    for w in API.FoldCase(query):gmatch("%S+") do out[#out + 1] = w end
    return #out > 0 and out or nil
end

local function hasAll(text, ws)
    for _, w in ipairs(ws) do
        if not text:find(w, 1, true) then return false end
    end
    return true
end

-- The searchable text of a problem, folded: its addon (name and title), title, and the
-- newest sample's message, stack and locals (readable text only).
local function haystack(p)
    local parts = { p.title or "" }
    local name = M.AddonOf(p)
    if name then parts[#parts + 1] = name; parts[#parts + 1] = M.Title(name) end
    local newest = p.last and p.last[#p.last] or (p.first and p.first[#p.first])
    if newest then
        parts[#parts + 1] = Safe.text(newest.message) or ""
        parts[#parts + 1] = Safe.text(newest.stack) or ""
        parts[#parts + 1] = Safe.text(newest.locals) or ""
    end
    return API.FoldCase(table.concat(parts, "\n"))
end

function M.Matches(p, query)
    local ws = words(query)
    return ws == nil or hasAll(haystack(p), ws)
end

-- tab: "session" | "history"; scope (history): "all" | "previous".
-- Returns the visible list and { total (in the tab, muted included), muted (hidden by the
-- muted switch), searched (true when a query narrowed it) }.
function M.Visible(tab, scope, query, showMuted)
    local filter = tab == "history" and (scope == "previous" and "previous" or "all") or "session"
    local all = ns.Store.List(filter, true)
    local out, mutedHidden = {}, 0
    for _, p in ipairs(all) do
        if p.muted and not showMuted then
            mutedHidden = mutedHidden + 1
        elseif M.Matches(p, query) then
            out[#out + 1] = p
        end
    end
    local searched = type(query) == "string" and not query:match("^%s*$")
    return out, { total = #all, muted = mutedHidden, searched = searched }
end

-- The selection after a change: kept when still visible, else the first visible, else none.
function M.KeepSelection(list, selected)
    for _, p in ipairs(list) do if p.id == selected then return selected end end
    return list[1] and list[1].id or nil
end

-- How many problems an addon has in the store (this session, and in all).
function M.AddonCounts(name)
    local session, all = 0, 0
    if not name then return 0, 0 end
    local s = ns.Store.session()
    for _, p in ipairs(ns.Store.List("all", true)) do
        if M.AddonOf(p) == name then
            all = all + 1
            if p.lastSession == s then session = session + 1 end
        end
    end
    return session, all
end

------------------------------------------------------------
-- Health and empty states
------------------------------------------------------------

-- { level = "ok" | "warn" | "bad", text (one line), lines (the details) }.
function M.Health()
    local B, S = ns.Bugsy, ns.Capture.state
    local lines = {}
    if not ns.Store.db() then
        return { level = "bad", text = L["Bugsy isn't recording: its saved data couldn't be read."], lines = lines }
    end
    local _, lost, failures = B.Status()
    lines = B.StatusLines()
    if S.mode == "displaced" then
        -- #61: the collector holds the handler and its callback couldn't be registered yet
        if (S.stats.subscribeFailed or 0) > 0 and ns.Capture.collectorUsable() then
            return { level = "bad", text = L["Monitoring interrupted: Bugsy couldn't connect to the other error collector yet. It tries again on its own."], lines = lines }
        end
        return { level = "bad", text = L["Monitoring interrupted: another addon replaced the error handler."], lines = lines }
    end
    if S.health and S.health.pause then
        return { level = "bad", text = L["The game may have paused error reporting until /reload."], lines = lines }
    end
    local notes = {}
    if lost > 0 then notes[#notes + 1] = (L["%d errors only counted (a flood)"]):format(lost) end
    if failures > 0 then notes[#notes + 1] = (L["%d internal failures"]):format(failures) end
    if S.forward and S.forward.suspended then notes[#notes + 1] = L["passing errors on is suspended"] end
    -- #60: the game's timer failed; what it left is recorded when the window opens
    if S.scheduleFailing then
        local n, lowerBound = ns.Capture.waiting()
        notes[#notes + 1] = n == 0 and L["the game's timer failed: new errors wait until Bugsy's window is open"]
            or (lowerBound and (L["at least %d errors waiting: the game's timer failed"]):format(n)
                or (L["%d errors waiting: the game's timer failed"]):format(n))
    end
    if #notes > 0 then
        return { level = "warn", text = L["Monitoring active, with limits: "] .. table.concat(notes, ", "), lines = lines }
    end
    return { level = "ok", text = L["Monitoring active"], lines = lines }
end

-- Which empty state the list shows, or nil when it has problems.
-- "interrupted" first: an empty list must never look like healthy monitoring.
function M.EmptyKind(list, info, health)
    if #list > 0 then return nil end
    if health and health.level == "bad" then return "interrupted" end
    if info.searched and info.total > 0 then return "noResults" end
    if info.muted > 0 and info.muted == info.total then return "onlyMuted" end
    return "none"
end

------------------------------------------------------------
-- The addon picker
------------------------------------------------------------

-- Installed addons a player could report: loaded ones, plus `include` (a captured
-- problem's addon, loaded or not); Blizzard's own left out. Bugsy is one of them, with its
-- own version and destination (#56): a Bugsy problem that raised no error is reported here.
-- Sorted by title.
function M.AddonChoices(include)
    local out, seen = {}, {}
    for _, a in ipairs(API.AddOnList()) do
        if (a.loaded or a.name == include) and not a.name:match("^Blizzard_") then
            seen[a.name] = true
            out[#out + 1] = { name = a.name, title = M.Title(a.name), version = ns.Context.version(a.name), loaded = a.loaded }
        end
    end
    if include and not seen[include] then
        out[#out + 1] = { name = include, title = M.Title(include), version = ns.Context.version(include), loaded = false }
    end
    table.sort(out, function(x, y) return x.title:lower() < y.title:lower() end)
    return out
end

function M.SearchAddons(list, query)
    local ws = words(query)
    if not ws then return list end
    local out = {}
    for _, a in ipairs(list) do
        if hasAll(API.FoldCase(a.title .. "\n" .. a.name), ws) then out[#out + 1] = a end
    end
    return out
end

------------------------------------------------------------
-- The report draft
------------------------------------------------------------

M.DRAFT_KEYS = { addon = true, description = true, expected = true, steps = true, noVisible = true }

-- mode: "problem" | "manual". For a problem, the addon Bugsy points at is preselected
-- (guess = true), never for a manual report (the player chooses).
function M.NewDraft(mode, problemId)
    local d = { mode = mode, problemId = problemId, step = 1, version = 0, format = "markdown" }
    if mode == "problem" then
        -- guess: the addon is Bugsy's to fill in until the player picks one (an empty
        -- preselection included: Bugsy couldn't tell yet)
        d.guess = true
        M.Preselect(d, ns.Store.Get(problemId))
    end
    return d
end

-- Bugsy's preselection, from the problem `p` as it is now. A repeat through another addon
-- can change the problem's attribution (the same group, a new suspect); the report attaches
-- the attribution as it is when it is rendered, so the preselection is read again then, from
-- the same problem (#51). The player's own pick is never changed.
function M.Preselect(d, p)
    if not d.guess then return end
    local name, how, confidence = M.AddonOf(p)
    d.addon, d.guessHow, d.guessConfidence = name, how, confidence
end

-- Changes one answer; any change makes the rendered report stale.
function M.SetDraft(d, key, value)
    if not M.DRAFT_KEYS[key] then return false end
    if value == "" then value = nil end
    if d[key] == value then
        -- picking the prefilled addon is a choice too (#51): it stops being Bugsy's guess
        if key == "addon" and d.guess and value ~= nil then
            d.guess = false
            d.version = d.version + 1
            d.rendered = nil
        end
        return true
    end
    d[key] = value
    if key == "addon" then d.guess = false end
    d.version = d.version + 1
    d.rendered = nil
    return true
end

-- The report for the draft as it is now: rendered once per version. Returns the rendered
-- table { version, markdown, json, short, destination, attached, localsIncluded,
-- characterUnknown, error }. One snapshot (#58): the Review step's summary (`attached`: the
-- problem's title and count as reported), its privacy lines and all three formats come from
-- the same report, as fitted. An error that repeats while the window is open doesn't change
-- them: it is in the next render, when an answer changes or the report is prepared again.
function M.Render(d)
    if d.rendered and d.rendered.version == d.version then return d.rendered end
    local p = d.mode == "problem" and ns.Store.Get(d.problemId)
    if d.mode == "problem" and not p then
        d.rendered = { version = d.version, error = L["This problem was cleared."] }
        return d.rendered
    end
    -- Bugsy's preselection from the attribution this report attaches (#51): the heading, the
    -- short text, the destination and the Review step's summary name the same addon as
    -- Involved. Read here, not on a cached render, so they never come from two snapshots.
    if p then M.Preselect(d, p) end
    local answers = {
        description = d.description, expected = d.expected, steps = d.steps,
        noVisibleProblem = (d.mode == "problem" and d.noVisible) or nil, addon = d.addon,
        -- who picked it (#51): Bugsy's preselection the player never changed, or the player
        addonSource = d.addon and (d.guess and d.guessHow or "player") or nil,
    }
    local r
    if p then
        r = ns.Report.ForProblem(p, answers)
    else
        r = ns.Report.Manual(d.addon, answers)
    end
    -- the problem as this report has it, for the Review step's summary (#58); before
    -- redaction, as the window shows the player's own data
    local attached = d.mode == "problem" and r.problem and { title = r.problem.title, count = r.problem.count,
        countIncomplete = r.problem.countIncomplete } or nil
    -- The window shows the destination as the addon gives it (#44): it is for the player to
    -- open, never in the copied text. Redacting would turn a link with their name in it into
    -- a broken one; the report itself leaves such a link out.
    local destination = ns.Report.copy(r.destination) or { known = false }
    local md, json, fitted = ns.Report.Render(r)
    -- what the copied texts attach (Codex on #72): the minimal fallback has no evidence
    if attached then attached.evidence = fitted ~= nil and not ns.Report.EvidenceLeftOut(fitted) end
    -- what the copied texts hold: the fitted report's privacy, not the one before trimming (#43)
    local privacy = fitted and fitted.privacy or {}
    local out = { version = d.version, destination = destination, attached = attached,
        localsIncluded = privacy.localsIncluded == true,
        characterUnknown = privacy.characterUnknown }   -- #42: older samples, their character unknown
    if not md then
        out.error = L["This report could not be built small enough to copy. Try the problem's technical details instead."]
    else
        -- the short text from the fitted report too (#58): the minimal one when nothing else fit
        out.markdown, out.json, out.short = md, json, ns.Report.Short(fitted)
    end
    d.rendered = out
    return out
end

-- The text to copy in `format` ("markdown" | "short" | "json"), always for the current answers.
function M.CopyText(d, format)
    local out = M.Render(d)
    if out.error then return nil, out.error end
    return out[format or d.format] or out.markdown
end
