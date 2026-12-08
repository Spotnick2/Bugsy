-- Front mode (DESIGN §3, D14): Bugsy installs itself ahead of another addon's error
-- handler and passes each error on. The cases are those of the Codex design review
-- (three rounds): ordering, recovery, liveness evidence, one attempt, collector
-- exclusivity, the session snapshot.
dofile("tests/wow_stubs.lua")
dofile("tests/harness.lua")

local realSet = seterrorhandler

-- A wrapper like the one measured in the owner's setup: it saves the previous
-- handler, keeps some errors, and passes the rest on (a tail call by default).
local function installWrapper(opts)
    opts = opts or {}
    local prev = geterrorhandler()
    local W = { calls = 0, kept = 0, passed = 0, prev = prev }
    W.fn = function(msg, ...)
        W.calls = W.calls + 1
        W.nargs = select("#", ...)
        if opts.during then opts.during(msg) end
        if opts.throw then error("wrapper exploded") end
        if opts.keep and type(msg) == "string" and msg:find(opts.keep, 1, true) then W.kept = W.kept + 1; return end
        if opts.limit and W.calls > opts.limit then return end
        W.passed = W.passed + 1
        if opts.defer then
            local m = msg
            C_Timer.After(0, function() prev(m) end)
            return
        end
        if opts.nontail then
            prev(msg, ...)
            return true
        end
        return prev(msg, ...)
    end
    seterrorhandler(W.fn)
    return W
end

local function fresh(opts)
    WoW.reset()
    seterrorhandler = realSet
    local ns = loadAddon(opts)
    ns.Store.MAX_NEW_PER_SESSION = math.huge
    return ns, ns.Capture, ns.Store
end

local function count(Store, title)
    local n = 0
    for _, p in ipairs(Store.List("all", true)) do if p.title == title then n = n + p.count end end
    return n
end

local function newest(Store, title)
    for _, p in ipairs(Store.List("all", true)) do
        if p.title == title then return p.last[#p.last] or p.first[#p.first] end
    end
end

-- 1. The measured case: a wrapper installed after us, then our next check.
local ns, C, Store = fresh()
eq(C.state.frontEnabled, true, "front is on by default")
local W = installWrapper({ keep = "hostaddon" })
WoW.fire("ADDON_LOADED", "HostAddon")
eq(C.state.mode, "front", "Bugsy put itself in front of the wrapper")
eq(WoW.handler, C.front, "the installed handler is the front")
eq(C.state.nextHandler, W.fn, "and it passes on to the wrapper")
eq(C.state.changes[#C.state.changes].action, "front", "the transition is recorded as ours")
eq(C.state.changes[#C.state.changes].afterAddon, "HostAddon", "after the addon that installed the wrapper")
WoW.fire("ADDON_LOADED", "Later")
eq(#C.state.changes, 2, "our own front is not a new takeover at the next check")

WoW.raise("plain error")
drain()
eq(count(Store, "plain error"), 1, "an error is recorded once")
eq(W.calls, 1, "and the wrapper sees it once")
eq(newest(Store, "plain error").entry, "front", "the sample says it arrived through the front")
eq(C.state.passing, false, "the passing guard is cleared")
eq(C.state.busy, false, "and the busy guard")

WoW.raise("an error naming HostAddon in hostaddon/Core.lua")
drain()
eq(W.kept, 1, "the wrapper kept its own error")
eq(count(Store, "an error naming HostAddon in hostaddon/Core.lua"), 1, "Bugsy recorded it anyway")

-- Varargs, trailing nils included.
WoW.handler("with args", nil, "x", nil)
eq(W.nargs, 3, "the extra arguments are passed on, trailing nils too")
drain()

-- An idle call to our original handler (a library holding it), no error in flight.
local alive = C.state.aliveVia
WoW.errorHeight = nil
C.handler("reported by a library")
WoW.errorHeight = 3
drain()
eq(count(Store, "reported by a library"), 1, "a direct report to the original handler is recorded")
eq(C.state.mode, "front", "and changes no mode")
eq(C.state.aliveVia, alive, "nor the liveness evidence")
eq(newest(Store, "reported by a library").entry, "handler", "its sample says how it arrived")

-- 2. A non-tail wrapper: the same.
ns, C, Store = fresh()
W = installWrapper({ nontail = true })
C.check("HostAddon")
WoW.raise("non-tail")
drain()
eq(count(Store, "non-tail"), 1, "non-tail pass-on: one capture")
eq(W.calls, 1, "one downstream call")

-- 3. A wrapper that stops passing errors on (a flood cutoff): Bugsy still sees them.
ns, C, Store = fresh()
W = installWrapper({ limit = 2 })
C.check("HostAddon")
for i = 1, 5 do WoW.raise("after cutoff " .. i) end
drain()
eq(count(Store, "after cutoff 5"), 1, "an error past the wrapper's cutoff is recorded")

-- 4. Capture failure still forwards; a forward failure is counted; guards clear.
ns, C, Store = fresh()
W = installWrapper()
C.check("HostAddon")
local realStack = _G.debugstack
_G.debugstack = function() error("debugstack exploded") end
WoW.raise("capture fails")
_G.debugstack = realStack
eq(W.calls, 1, "a failed capture still passes the error on")
eq(C.state.busy, false, "busy cleared after a failed capture")
ns, C, Store = fresh()
W = installWrapper({ throw = true })
C.check("HostAddon")
WoW.raise("downstream throws")
eq(C.state.stats.forwardFailed, 1, "the wrapper's failure is counted")
eq(C.state.passing, false, "passing cleared after it")
WoW.raise("next after the throw")
drain()
eq(count(Store, "downstream throws"), 1, "the error was still recorded")
eq(count(Store, "next after the throw"), 1, "and the next one too")

-- 5. A distinct report made while the wrapper handles one: dropped and counted.
ns, C, Store = fresh()
local recursive = function(msg)
    if msg == "outer" then geterrorhandler()("inner via front"); C.handler("inner via original") end
end
W = installWrapper({ during = function(msg) recursive(msg) end })
C.check("HostAddon")
local before = C.state.stats.passSuppressed
WoW.raise("outer")
drain()
eq(count(Store, "outer"), 1, "the outer error is recorded")
eq(count(Store, "inner via front"), 0, "a report through the front while passing is dropped")
eq(count(Store, "inner via original"), 0, "and one through the original handler")
eq(C.state.stats.passSuppressed - before, 2, "the two distinct reports are counted as dropped")
eq(C.state.stats.passReturned, 1, "the wrapper's own pass-back is counted apart, as expected")
local _, lostNow = ns.Bugsy.Status()
check(lostNow >= 2, "the dropped reports are in the status's loss count")
local rep = ns.Report.ForProblem(ns.Store.List("all", true)[1])
eq(rep.capture.session.passSuppressed, 2, "and in the report")

-- 6. A wrapper that defers its pass-on: the documented duplicate.
ns, C, Store = fresh()
W = installWrapper({ defer = true })
C.check("HostAddon")
WoW.raise("deferred")
drain()
eq(count(Store, "deferred"), 2, "a deferred pass-on is recorded a second time (documented)")

-- 7. Setters: no-op, throwing after installing, throwing before; one attempt only.
ns, C, Store = fresh()
W = installWrapper()
local calls = 0
seterrorhandler = function() calls = calls + 1 end      -- a no-op setter
C.check("HostAddon")
eq(C.state.mode, "displaced", "a no-op setter: no front")
eq(C.state.nextHandler, nil, "and no next handler kept")
eq(C.state.frontTried, true, "the attempt is spent")
C.check("Again")
eq(calls, 1, "exactly one attempt a session")
seterrorhandler = realSet

ns, C, Store = fresh()
W = installWrapper()
seterrorhandler = function(f) WoW.handler = f; error("setter exploded") end
C.check("HostAddon")
seterrorhandler = realSet
eq(C.state.mode, "front", "a setter that installs, then throws: front, by identity")
eq(C.state.nextHandler, W.fn, "with its next handler intact")

ns, C, Store = fresh()
W = installWrapper()
seterrorhandler = function() error("setter exploded first") end
C.check("HostAddon")
seterrorhandler = realSet
eq(C.state.mode, "displaced", "a setter that throws before installing: unchanged")
eq(C.state.nextHandler, nil, "no next handler")

-- 8. A later wrapper capturing the front: no second attempt, the chain intact.
ns, C, Store = fresh()
W = installWrapper()
C.check("HostAddon")
local W2 = installWrapper()
eq(W2.prev, C.front, "the later wrapper saved the front")
C.check("LaterAddon")
eq(C.state.mode, "displaced", "the change is noticed")
eq(C.state.nextHandler, W.fn, "the front still passes on to the first wrapper")
WoW.raise("through both")
drain()
eq(count(Store, "through both"), 1, "recorded once")
eq(W2.calls, 1, "the later wrapper saw it")
eq(W.calls, 1, "and the first one")
eq(C.state.mode, "chained", "a real error reached the front through the later wrapper: chained")
C.check("Again")
eq(WoW.handler, W2.fn, "no second front")

-- 9. A collector appearing after the front: collector mode, no native copies.
ns, C, Store = fresh()
W = installWrapper()
C.check("HostAddon")
local bg = { db = {} }
function bg:GetDB() return self.db end
function bg:GetSessionId() return 1 end
function bg:GetErrorByID() end
rawset(_G, COLLECTOR.global, bg)
seterrorhandler(function() end)                          -- the collector's own handler
C.check("CollectorAddon")
eq(C.state.mode, "collector", "the collector's API is used")
local wCalls = W.calls
for _, h in ipairs({ 3, false }) do
    WoW.errorHeight = h or nil
    C.handler("native copy A")
    C.front("native copy B")
end
WoW.errorHeight = 3
drain()
eq(C.state.mode, "collector", "neither entry point leaves collector mode")
eq(count(Store, "native copy A") + count(Store, "native copy B"), 0, "nothing native recorded")
eq(C.state.stats.nativeInCollector, 4, "each call counted")
eq(W.calls - wCalls, 2, "the front still passes calls on")
rawset(_G, COLLECTOR.global, nil)

-- 10. The setting: persisted off, and a toggle that waits for the next session.
ns, C, Store = fresh({ db = { format = 1, settings = { front = false } } })
eq(C.state.frontEnabled, false, "a saved 'off' is read at load")
W = installWrapper()
C.check("HostAddon")
eq(C.state.mode, "displaced", "no front when off")
-- A library's direct call to our original handler (no error in flight) is not
-- evidence that the wrapper passes errors on: still displaced, now and at the next check.
WoW.errorHeight = nil
C.handler("direct while displaced")
WoW.errorHeight = 3
eq(C.state.mode, "displaced", "a nil-height call does not make it chained")
C.check("Next")
eq(C.state.mode, "displaced", "nor does the next check, from that call")
drain()
eq(count(Store, "direct while displaced"), 1, "the report itself is recorded")
WoW.raise("with front off")
eq(C.state.mode, "chained", "the wrapper passes errors on: chained")

ns, C, Store = fresh()
ns.Bugsy.Slash("front off")
eq(BugsyDB.settings.front, false, "the toggle is saved")
W = installWrapper()
C.check("HostAddon")
eq(C.state.mode, "front", "but this session still fronts (read once at load)")

-- 11. Status and limits.
check(ns.Bugsy.Status():find("ahead of another addon", 1, true), "the status says where Bugsy sits")
check(C.limits()[1]:find("captures each Lua error first, then passes it on", 1, true), "the limits say what it does")
check(C.limits()[2]:find("counted as dropped", 1, true), "that a distinct report meanwhile is lost")
check(C.limits()[2]:find("twice", 1, true), "and that a deferred pass-on is recorded twice")
local changes = ns.Report.ForProblem(ns.Store.List("all", true)[1] or { first = {}, last = {}, callPaths = {} }).capture.handlerChanges
eq(changes[#changes] and changes[#changes].action, "front", "the report keeps the front transition's action")
ns.Bugsy.Slash("status")
check(chatHas("captures each Lua error first"), "/bugsy status prints the limits")
local d = ns.Bugsy.Diagnostics("plain")
eq(d.mode, "front", "Diagnostics: the mode")
eq(d.fronted, true, "and that the front is installed")

-- 12. #53: a liveness getter that throws stays inside Bugsy's guard, on both entry points.
local realGet = geterrorhandler
local function throwOnce()
    local armed = true
    geterrorhandler = function()
        if armed then armed = false; error("getter exploded") end
        return realGet()
    end
end
-- Native.
ns, C, Store = fresh()
eq(C.state.mode, "native", "native to start")
local failures = C.state.failures
throwOnce()
local okR = pcall(WoW.raise, "getter fails natively")
geterrorhandler = realGet
check(okR, "native: the handler returns, no error out of it")
eq(C.state.failures, failures + 1, "native: an internal failure is recorded")
eq(C.state.busy, false, "native: not left busy")
drain()
eq(count(Store, "getter fails natively"), 1, "native: the error itself is still recorded")
WoW.raise("next native delivery")
drain()
eq(count(Store, "next native delivery"), 1, "native: the next delivery is accepted")
-- Front: the pass-on still gets the original arguments, once.
ns, C, Store = fresh()
W = installWrapper()
C.check("HostAddon")
eq(C.state.mode, "front", "front to start")
failures = C.state.failures
local wCalls0 = W.calls
throwOnce()
WoW.errorHeight = 3
local okF = pcall(C.front, "getter fails in front", "arg2", "arg3")
geterrorhandler = realGet
check(okF, "front: returns, no error out of it")
eq(C.state.failures, failures + 1, "front: an internal failure is recorded")
eq(W.calls - wCalls0, 1, "front: the next handler is called once")
eq(W.nargs, 2, "with the original extra arguments")
eq(C.state.busy, false, "front: not left busy")
eq(C.state.passing, false, "nor left passing")
drain()
eq(count(Store, "getter fails in front"), 1, "front: the error is recorded once")
WoW.raise("next front delivery")
drain()
eq(count(Store, "next front delivery"), 1, "front: the next delivery is accepted")
eq(W.calls - wCalls0, 2, "and passed on")

-- 13. #47: a wrapper that gives our entry point back: the mode follows what is installed,
-- with no second capture and no takeover attempt.
local sets = 0
local function countSets() seterrorhandler = function(fn) sets = sets + 1; return realSet(fn) end end
local function lastAction(nsX)
    local ch = nsX.Capture.state.changes
    return ch[#ch] and ch[#ch].action
end
-- native -> displaced -> native (front off).
ns, C, Store = fresh({ db = { format = 1, settings = { front = false } } })
W = installWrapper()
C.check("WrapAddon")
eq(C.state.mode, "displaced", "displaced while the wrapper holds the handler")
countSets(); sets = 0
realSet(W.prev)                                     -- the wrapper gives ours back
C.check("WrapAddon")
eq(C.state.mode, "native", "native -> displaced -> native: native again")
eq(lastAction(ns), "restored", "the change is recorded as a restore")
eq(ns.Bugsy.Status(), "catching errors itself", "the status says so")
check(not ns.Model.Health().text:find("interrupted", 1, true), "the footer no longer says interrupted")
eq(ns.Report.ForProblem({ first = {}, last = {}, callPaths = {} }).capture.mode, "native", "and new reports say native")
WoW.raise("after a restore")
drain()
eq(count(Store, "after a restore"), 1, "an error after it: recorded once")
C.check("Later")
eq(sets, 0, "no handler set: nothing taken over")
eq(C.state.frontTried, false, "no front attempt")
seterrorhandler = realSet
-- native -> chained -> native, after a real delivery through the wrapper.
ns, C, Store = fresh({ db = { format = 1, settings = { front = false } } })
W = installWrapper()
C.check("WrapAddon")
WoW.raise("through the wrapper")
eq(C.state.mode, "chained", "a delivery through it: chained")
drain()
eq(count(Store, "through the wrapper"), 1, "recorded once")
countSets(); sets = 0
realSet(W.prev)
local wBefore = W.calls
WoW.raise("after the chain")                        -- the next error: its drain checks
drain()
eq(C.state.mode, "native", "native -> chained -> native: native again, at the next error's drain")
eq(lastAction(ns), "restored", "recorded as a restore")
eq(count(Store, "after the chain"), 1, "recorded once")
eq(W.calls, wBefore, "the wrapper isn't in the path any more")
eq(sets, 0, "no handler set")
seterrorhandler = realSet
-- A restored front: front -> displaced -> chained -> front.
ns, C, Store = fresh()
W = installWrapper()
C.check("HostAddon")
eq(C.state.mode, "front", "front ahead of the first wrapper")
W2 = installWrapper()
C.check("LaterAddon")
WoW.raise("through the later wrapper")
eq(C.state.mode, "chained", "a delivery through the later wrapper: chained")
countSets(); sets = 0
realSet(W2.prev)                                    -- the later wrapper gives the front back
C.check("LaterAddon")
eq(C.state.mode, "front", "the restored front: front again")
eq(C.state.nextHandler, W.fn, "still passing on to the handler it replaced")
eq(lastAction(ns), "restored", "recorded as a restore")
check(ns.Bugsy.Status():find("ahead of another addon", 1, true), "the status says so")
local w1, w2 = W.calls, W2.calls
WoW.raise("after the front came back")
drain()
eq(count(Store, "after the front came back"), 1, "recorded once")
eq(W.calls - w1, 1, "passed on once")
eq(W2.calls, w2, "the later wrapper isn't in the path")
eq(sets, 0, "no handler set: no second front attempt")
seterrorhandler = realSet
-- The same wrapper takes over again after a restore: its earlier delivery is no evidence
-- for this takeover (Codex P2 on #68). Displaced, until an error comes through it again.
ns, C, Store = fresh({ db = { format = 1, settings = { front = false } } })
W = installWrapper()
C.check("WrapAddon")
WoW.raise("through it once")
eq(C.state.mode, "chained", "chained after a delivery through it")
drain()
realSet(W.prev)
C.check("WrapAddon")
eq(C.state.mode, "native", "native once it gives ours back")
realSet(W.fn)                                       -- the very same function, again
C.check("WrapAddon")
eq(C.state.mode, "displaced", "the same wrapper again: displaced, not chained")
check(not ns.Bugsy.Status():find("through another addon", 1, true), "the status doesn't claim errors arrive")
WoW.raise("through it again")
eq(C.state.mode, "chained", "its first delivery this time: chained again")
drain()
eq(count(Store, "through it again"), 1, "recorded once")
-- A front given back, then the later wrapper again: displaced too.
ns, C, Store = fresh()
W = installWrapper()
C.check("HostAddon")
W2 = installWrapper()
C.check("LaterAddon")
WoW.raise("through the later one")
drain()
realSet(W2.prev)
C.check("LaterAddon")
eq(C.state.mode, "front", "front again")
realSet(W2.fn)
C.check("LaterAddon")
eq(C.state.mode, "displaced", "the later wrapper again: displaced, not chained")
-- The restore is recorded from the handler the check read (Codex P3 on #68): a getter that
-- gives our handler once, then throws, still leaves the "restored" entry.
ns, C, Store = fresh({ db = { format = 1, settings = { front = false } } })
W = installWrapper()
C.check("WrapAddon")
realSet(W.prev)
local reads = 0
geterrorhandler = function()
    reads = reads + 1
    if reads > 1 then error("getter exploded on the second read") end
    return realGet()
end
local okC = pcall(C.check, "WrapAddon")
geterrorhandler = realGet
check(okC, "the check reads the handler once")
eq(C.state.mode, "native", "native again")
eq(lastAction(ns), "restored", "and the restore is recorded")
-- A change to another handler is recorded from the same read too.
ns, C, Store = fresh({ db = { format = 1, settings = { front = false } } })
local changes0 = #C.state.changes
local other = function() end
realSet(other)
reads = 0
geterrorhandler = function()
    reads = reads + 1
    if reads > 1 then error("getter exploded on the second read") end
    return realGet()
end
okC = pcall(C.check, "OtherAddon")
geterrorhandler = realGet
check(okC, "a takeover: the handler is read once")
eq(#C.state.changes, changes0 + 1, "and recorded")
eq(C.state.mode, "displaced", "displaced")
-- And the front transition, from the read that verified it: the check's read and the
-- front attempt's own, then a getter that throws.
ns, C, Store = fresh()
W = installWrapper()
reads = 0
geterrorhandler = function()
    reads = reads + 1
    if reads > 2 then error("getter exploded on the third read") end
    return realGet()
end
okC = pcall(C.check, "HostAddon")
geterrorhandler = realGet
check(okC, "the front attempt: recorded from the read that verified it")
eq(C.state.mode, "front", "front")
eq(lastAction(ns), "front", "and the front transition is recorded")

done("test_front")
