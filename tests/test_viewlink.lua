-- #74: the new-problem notice's [View] link, and its click (EventRegistry "SetItemRef",
-- measured on Forever: PORTING "Chat frames", ChatProbe 70205).
dofile("tests/wow_stubs.lua")
dofile("tests/harness.lua")

local ns = loadAddon()
local UI, Store = ns.UI, ns.Store
Store.MAX_NEW_PER_SESSION = math.huge

local function lastLine() return WoW.lines[#WoW.lines] or "" end
local function problemNamed(title)
    for _, p in ipairs(Store.List("all", true)) do if p.title == title then return p end end
end
local function click(link) EventRegistry:TriggerEvent("SetItemRef", link, "[View]", "LeftButton", DEFAULT_CHAT_FRAME) end
local function shown() return UI.frame() and UI.frame():IsShown() end

-- One new problem: the line carries [View], a link to that problem's id, no command to type.
WoW.raise("the first viewable problem")
drain()
local p1 = problemNamed("the first viewable problem")
check(p1, "#74: the problem is stored")
local line = lastLine()
check(line:find("caught a new problem. |Haddon:bugsy:view:" .. p1.id .. "|h", 1, true), "#74: the line links to the problem: " .. line)
check(line:find("[View]|r|h", 1, true), "#74: shown as [View]")
check(not line:find("Type /bugsy", 1, true), "#74: no command to type when the link works")
check(not shown(), "#74: the notice opens no window by itself")

-- The click: the window on This session, the search cleared, the problem selected, even when
-- the player left it on History with a search that hides the problem.
UI.Show()
UI.state.tab = "history"
local box = UI.frame().search.edit
box:SetText("nothing matches this")
box:GetScript("OnTextChanged")(box, true)                -- as the player types it
eq(UI.state.query, "nothing matches this", "(the player's search)")
UI.frame():Hide()
local failures = ns.Capture.state.failures
click("addon:bugsy:view:" .. p1.id)
check(shown(), "#74: the click opens the window")
eq(UI.state.view, "problems", "#74: on the problems")
eq(UI.state.tab, "session", "#74: This session")
eq(UI.state.query, "", "#74: nothing searched")
eq(UI.frame().search:getValue(), nil, "#74: and the search box is empty")
eq(UI.state.selected, p1.id, "#74: the problem selected")
eq(ns.Capture.state.failures, failures, "#74: no failure")
-- A second click with the window already open: still shown, never toggled closed.
click("addon:bugsy:view:" .. p1.id)
check(shown(), "#74: a second click keeps it open")

-- Several new problems in one notice (inside the 10 s throttle): the newest is the one linked.
WoW.raise("the second viewable problem")
WoW.raise("the third viewable problem")
drain()
WoW.advance(11)
local p3 = problemNamed("the third viewable problem")
line = lastLine()
check(line:find("2 new problems. |Haddon:bugsy:view:" .. p3.id .. "|h", 1, true), "#74: several: the newest linked: " .. line)
UI.frame():Hide()
click("addon:bugsy:view:" .. p3.id)
eq(UI.state.selected, p3.id, "#74: the newest selected")

-- Links that aren't ours, or are malformed: nothing opens, nothing fails.
UI.frame():Hide()
for _, bad in ipairs({ "addon:guildspy:log", "item:6948", "addon:bugsy:view:", "addon:bugsy:view:zz12",
    "addon:bugsy:view:" .. p1.id .. ":more", "addon:bugsy:view:" .. string.rep("a", 40), "addon:bugsy:other:" .. p1.id }) do
    click(bad)
    check(not shown(), "#74: no window for " .. bad)
end
click(nil); click(42)
check(not shown(), "#74: nor for a link that isn't a string")
eq(ns.Capture.state.failures, failures, "#74: and no failure")

-- A problem cleared since: the window still opens, on the list's own selection.
Store.Clear(p1.id)
click("addon:bugsy:view:" .. p1.id)
check(shown(), "#74: a cleared problem: the window opens")
check(UI.state.selected ~= p1.id, "#74: and selects what the list has")

-- A failing click is Bugsy's internal failure, never an error out of the chat frame.
local realShow = UI.ShowNew
UI.ShowNew = function() error("boom") end
local okClick = pcall(click, "addon:bugsy:view:" .. p3.id)
UI.ShowNew = realShow
check(okClick, "#74: a failing click raises nothing")
eq(ns.Capture.state.failures, failures + 1, "#74: and is counted as a failure")

-- Without EventRegistry the link would be dead text: the line keeps the command.
local realReg = EventRegistry
WoW.reset()
rawset(_G, "EventRegistry", nil)
local nsNo = loadAddon()
rawset(_G, "EventRegistry", realReg)
WoW.raise("a problem without links")
drain()
line = lastLine()
check(line:find("caught a new problem. Type /bugsy to see it.", 1, true), "#74: no EventRegistry: the command: " .. line)
check(not line:find("|Haddon:", 1, true), "#74: and no link")
check(nsNo, "(loaded)")

-- Registering can fail (another addon broke EventRegistry): the command, no error.
WoW.reset()
local realRegister = EventRegistry.RegisterCallback
EventRegistry.RegisterCallback = function() error("broken registry") end
loadAddon()
EventRegistry.RegisterCallback = realRegister
WoW.raise("a problem with a broken registry")
drain()
check(lastLine():find("Type /bugsy to see it.", 1, true), "#74: a failed registration: the command")

-- With notices off, no line at all, link or not.
WoW.reset()
local nsOff = loadAddon()
nsOff.Bugsy.Slash("notices off")
local before = #WoW.lines
WoW.advance(11)
WoW.raise("a problem with notices off")
drain()
WoW.advance(11)
local linked = false
for i = before + 1, #WoW.lines do if WoW.lines[i]:find("|Haddon:bugsy", 1, true) then linked = true end end
check(not linked, "#74: notices off: no link")

done("test_viewlink")
