-- BugsyProbe's `looks` procedure (#59, P17), run against the real Bugsy in the stubs: the
-- verdict needs both appearances and finished loops (INCONCLUSIVE without Pearl, FAIL when
-- a switch throws), and the player's look and Follow switch are put back as saved (Codex,
-- #78). The probe never ships; this tests its logic so a client run means what it says.
dofile("tests/wow_stubs.lua")
dofile("tests/harness.lua")

-- A ForeverProbe host with what the probe file uses: steps kept by name, screenshots
-- answered on the next timer, any other method a no-op.
local steps, shots
local function host()
    steps, shots = {}, {}
    local P = {}
    function P:Steps(name, def) steps[name] = def end
    function P:Screenshot(label, done)
        shots[#shots + 1] = label
        C_Timer.After(0, function() if done then done(label .. ".jpg") end end)
    end
    setmetatable(P, { __index = function() return function() end end })
    ForeverProbe = { Module = function() return P end }
end

-- Bugsy loaded (its settings as given), then the probe; returns the looks steps.
local function setup(settings, opts)
    opts = opts or {}
    WoW.reset()
    if opts.libGlass ~= false then WoW.newLibGlass(opts.minor or 12) end
    if opts.suite then WoW.newSuite(); WoW.suiteAnswer = opts.suite end
    local ns = loadAddon({ db = { format = 1, settings = settings or {} } })
    for i = 1, 3 do WoW.raise("looks problem " .. i); drain() end
    host()
    BugsyProbeDB = {}
    assert(loadfile("Tools/BugsyProbe/BugsyProbe.lua"))("BugsyProbe", {})
    check(steps.looks ~= nil, "the looks procedure is registered")
    return steps.looks, ns
end

local function run(looks)
    local ok = looks[1].run()
    for _ = 1, 10 do WoW.advance(0.5) end
    return ok
end
local function verdict(looks) return looks[3].run() end

-- LibGlass r12, the own Forever look: PASS, two screenshots, the look put back.
local looks, ns = setup({})
eq(looks.rev, 2, "rev 2")
eq(run(looks), true, "Run starts")
local t = BugsyProbeDB.looks
eq(t.done, true, "done once both screenshots are taken")
eq(table.concat(shots, ","), "looks-forever,looks-pearl", "a screenshot of each look")
eq(t.sameForever, 0, "Forever chosen 10 times: no frame")
eq(t.foreverAppearance, "forever", "the Forever window")
eq(t.pearlAppearance, "glass:pearl", "a glass Pearl window")
eq(t.samePearl, 0, "Pearl 10 times: no frame")
eq(t.alternate, 0, "10 round trips: no frame")
eq(t.windows, 2, "two windows in all")
local ok, text = verdict(looks)
eq(ok, true, "PASS")
check(text:find("^PASS"), "says PASS: " .. tostring(text))
eq(t.verdict, "PASS", "recorded")
eq(BugsyDB.settings.look, nil, "the look as saved (unset: Forever)")
eq(ns.Theme.Effective(), "forever", "and in effect")

-- No LibGlass: no Pearl window, INCONCLUSIVE, never PASS from the Forever loop alone.
looks = setup({}, { libGlass = false })
run(looks)
ok, text = verdict(looks)
eq(ok, false, "no LibGlass: not a pass")
check(text:find("^INCONCLUSIVE"), "INCONCLUSIVE: " .. tostring(text))
eq(BugsyProbeDB.looks.verdict, "INCONCLUSIVE", "recorded")
eq(BugsyProbeDB.looks.pass, false, "pass false")
eq(table.concat(shots, ","), "looks-forever", "only Forever's screenshot")

-- A LibGlass too old: the same.
looks = setup({}, { minor = 10 })
run(looks)
ok, text = verdict(looks)
check(not ok and text:find("^INCONCLUSIVE"), "LibGlass r10: INCONCLUSIVE")

-- Pearl's build failing: Bugsy shows its Forever window again, so no Pearl window.
looks = setup({})
WoW.glassFail = "Reflect"
run(looks)
WoW.glassFail = nil
ok, text = verdict(looks)
check(not ok and text:find("^INCONCLUSIVE"), "a failed glass build: INCONCLUSIVE: " .. tostring(text))

-- A switch that throws mid-loop: FAIL, not a pass on the partial count.
looks, ns = setup({})
local slash, calls = ns.Bugsy.Slash, 0
ns.Bugsy.Slash = function(msg)
    calls = calls + 1
    if calls == 15 then error("a switch broke") end
    return slash(msg)
end
run(looks)
ok, text = verdict(looks)
eq(ok, false, "a thrown switch: not a pass")
check(text:find("^FAIL") and text:find("a switch broke", 1, true), "FAIL, saying where: " .. tostring(text))
check(BugsyProbeDB.looks.failed:find("^samePearl"), "in the Pearl loop")
ns.Bugsy.Slash = slash

-- Faults a client could show, injected after a given /bugsy look call: each must keep the
-- run from passing.
local function faulty(fault)
    local looks, ns = setup({})
    local slash, n = ns.Bugsy.Slash, 0
    ns.Bugsy.Slash = function(msg)
        n = n + 1
        local r = slash(msg)
        fault(n, msg)
        return r
    end
    run(looks)
    ns.Bugsy.Slash = slash
    return verdict(looks)
end
-- A second window that isn't glass (an older Bugsy built one after a failed glass build).
ok, text = faulty(function(n, msg) if msg == "look pearl" and n == 13 then BugsyFrame.appearance = "forever" end end)
check(not ok and text:find("^INCONCLUSIVE"), "a second window that isn't glass: INCONCLUSIVE: " .. tostring(text))
-- A frame created during the round trips.
ok, text = faulty(function(n) if n == 30 then CreateFrame("Frame") end end)
check(not ok and text:find("^FAIL") and BugsyProbeDB.looks.alternate == 1, "a frame in the round trips: FAIL: " .. tostring(text))
-- A third window seen during the round trips.
ok, text = faulty(function(n) if n == 30 then BugsyFrame = setmetatable({}, { __index = BugsyFrame }) end end)
check(not ok and BugsyProbeDB.looks.windows == 3, "a third window: FAIL: " .. tostring(text))
-- A Forever window that doesn't say its appearance (a Bugsy from before #59).
ok, text = faulty(function(n) if n == 2 then BugsyFrame.appearance = nil end end)
check(not ok and text:find("FAIL: the Forever window says it is nil", 1, true), "no appearance: FAIL: " .. tostring(text))

-- Following Glass UI with Forever as the own look: Follow and the own look both put back.
looks, ns = setup({ look = "forever" }, { suite = { name = "frost", preset = "frost" } })
eq(ns.Theme.Following(), true, "following Glass UI")
run(looks)
eq(BugsyDB.settings.look, "forever", "the own look Forever again, not the Pearl the probe chose last")
eq(BugsyDB.settings.followGlassUI, nil, "the follow switch as saved")
eq(ns.Theme.Following(), true, "following again")
eq(BugsyProbeDB.looks.restored, true, "recorded as restored")
ok = verdict(looks)
eq(ok, true, "PASS while following")

-- Following, with Pearl as the own look: Pearl kept as the fallback.
looks = setup({ look = "pearl", followGlassUI = true }, { suite = { name = "frost", preset = "frost" } })
run(looks)
eq(BugsyDB.settings.look, "pearl", "the own Pearl kept")
eq(BugsyDB.settings.followGlassUI, true, "follow on")

-- Not following (switched off), own Pearl: both back.
looks, ns = setup({ look = "pearl", followGlassUI = false }, { suite = { name = "frost", preset = "frost" } })
run(looks)
eq(BugsyDB.settings.look, "pearl", "Pearl again")
eq(BugsyDB.settings.followGlassUI, false, "follow still off")
eq(ns.Theme.Appearance(), "glass:pearl", "Pearl in effect")

done("test_probe_looks")
