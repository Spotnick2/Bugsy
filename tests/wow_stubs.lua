-- wow_stubs.lua: Bugsy's WoW: Forever mock for Lua 5.1 unit tests.
-- dofile("tests/wow_stubs.lua") FIRST in every test; drive it through WoW.
--
-- The mechanics are WowTestKit's (tests/kit.lua loads the commit and build that
-- tests/kit.pin names). This file adds the client APIs Bugsy touches: the error
-- handler and stack functions, add-on metadata, the chat frame, EventRegistry.
-- Each is in the 70959 dump; behaviour is modelled on Blizzard's source where it
-- matters (Blizzard_ScriptErrors.lua for the stack formula).

dofile("tests/kit.lua")
local Methods = WoW.Methods
local newWidget = WoW.newWidget

local function resetBugsy()
    WoW.cvars = { taintLog = "0" }
    WoW.handler = nil
    WoW.stack = "[Interface/AddOns/TestAddon/Core.lua]:10: in function <Interface/AddOns/TestAddon/Core.lua:5>\n[C]: ?"
    WoW.locals = "self = <table>\nx = 1"
    WoW.errorHeight = 3
    WoW.sounds = {}
    WoW.callHeight = 10
    WoW.stackCalls = {}
    WoW.instance = "none"
    WoW.clock = 1763400000
    WoW.ms = 0
    WoW.addons = {
        { name = "TestAddon", title = "Test Addon", loaded = true, meta = { Version = "1.2.3", ["X-Website"] = "https://example.org/testaddon" } },
        { name = "OtherAddon", title = "Other Addon", loaded = true, meta = { Version = "0.9" } },
        { name = "!Bugsy", title = "Bugsy", loaded = true, meta = { Version = "dev" } },
    }
    WoW.playerName, WoW.realm = "Karuzo", "Morphisto"
    WoW.surname = nil   -- Forever: UnitName("player") gives it as its 2nd return since 70374
    WoW.lines = {}
    WoW.shift = false
    WoW.interfaces, WoW.disabledAddOns = {}, {}
    UISpecialFrames = {}
    BugsyFrame = nil
    GlassUI = nil
end
table.insert(WoW.onReset, resetBugsy)
resetBugsy()

-- Templates (only what the code reads back).
-- As the client's template (SecureScrollTemplates.xml): the bar's arrows and thumb by parentKey.
WoW.templates.UIPanelScrollFrameTemplate = function(w)
    local bar = newWidget("Slider", w)
    bar.ScrollUpButton = newWidget("Button", bar)
    bar.ScrollDownButton = newWidget("Button", bar)
    bar.ThumbTexture = newWidget("Texture", bar)
    w.ScrollBar = bar
end
-- The fields the Options page checks to know a template really built its button (#22).
WoW.templates.UICheckButtonTemplate = function(w) w.text = newWidget("FontString", w) end
WoW.templates.UIRadioButtonTemplate = function(w) w.text = newWidget("FontString", w) end
WoW.templates.UIPanelButtonTemplate = function(w) w.Text = newWidget("FontString", w) end

-- Widget methods the core lacks.
-- A button's state textures: Set<State>Texture(file) makes the texture Get<State>Texture
-- returns, as the client does (the Options page's fallback art sets coordinates on it).
for _, state in ipairs({ "Normal", "Pushed", "Highlight", "Checked", "Disabled" }) do
    Methods["Set" .. state .. "Texture"] = function(b, file)
        b["_" .. state] = b["_" .. state] or newWidget("Texture", b)
        b["_" .. state]._file = file
    end
    Methods["Get" .. state .. "Texture"] = function(b) return b["_" .. state] end
end
function Methods.HighlightText(e) e._highlighted = true end
-- Moving the cursor ends a selection, as on the client (#52); SetText calls are counted.
function Methods.SetCursorPosition(e, pos) e._cursor = pos; e._highlighted = false end
local kitSetText = Methods.SetText
function Methods.SetText(w, ...) w._writes = (w._writes or 0) + 1; return kitSetText(w, ...) end
function Methods.SetFocus(e) e._focus = true end
function Methods.ClearFocus(e) e._focus = false end
function Methods.HasFocus(e) return e._focus == true end
function Methods.LockHighlight(b) b._locked = true end
function Methods.UnlockHighlight(b) b._locked = false end
function Methods.AddMessage(f, text) table.insert(WoW.lines, text) end
function Methods.SetScrollChild(s, c) s._child = c end

-- Client functions ------------------------------------------------------------------

SlashCmdList = {}
WOW_PROJECT_ID = 21
function date(fmt, t) return os.date(fmt, t or WoW.clock) end
function time() return WoW.clock end
function GetBuildInfo() return "1.60.1", "70959", "Nov 13 2026", 16001 end
function UnitName(unit) if unit == "player" then return WoW.playerName, WoW.surname end end
function GetUnitName(unit, showServer)
    if unit == "player" then return WoW.surname and (WoW.playerName .. " " .. WoW.surname) or WoW.playerName end
end
function GetRealmName() return WoW.realm end
function IsInInstance() return WoW.instance ~= "none", WoW.instance end
function debugprofilestop() return WoW.ms end
C_CVar = { GetCVar = function(name) return WoW.cvars[name] end }

-- Secret checks: the kit's proxies are the secrets; everything else is accessible.
function canaccessvalue(v) return not issecretvalue(v) end
function canaccesstable(t) return not issecretvalue(t) end

-- The error handler, as the client keeps it.
function seterrorhandler(fn) WoW.handler = fn end
function geterrorhandler() return WoW.handler end
function GetCallstackHeight() return WoW.callHeight end
function GetErrorCallstackHeight() return WoW.errorHeight end
-- Sounds played, in order: { id, channel }.
function PlaySoundFile(id, channel) WoW.sounds[#WoW.sounds + 1] = { id, channel }; return true, 1 end
function debugstack(level, top, bottom)
    table.insert(WoW.stackCalls, { level = level, top = top, bottom = bottom })
    local s = WoW.stack
    if top and type(s) == "string" then
        local out, n = {}, 0
        for line in s:gmatch("[^\n]+") do
            n = n + 1
            if n > top then break end
            out[#out + 1] = line
        end
        s = table.concat(out, "\n")
    end
    return s
end
function debuglocals(level) return WoW.locals end

-- The Shift key (WoW.shift), for Shift+Tab in the report form (#24). In the 70959 dump.
function IsShiftKeyDown() return WoW.shift == true end

-- Raise an error the way the client does: call the installed handler.
function WoW.raise(msg) if WoW.handler then return WoW.handler(msg) end end

local function addon(nameOrIndex)
    if type(nameOrIndex) == "number" then return WoW.addons[nameOrIndex] end
    for _, a in ipairs(WoW.addons) do if a.name == nameOrIndex then return a end end
end
C_AddOns = {
    GetAddOnMetadata = function(name, field)
        local a = addon(name)
        if not a then return nil end
        if field == "Title" then return a.meta.Title or a.title end   -- the TOC Title, as the client answers
        return a.meta[field]
    end,
    IsAddOnLoaded = function(name) local a = addon(name); return a and a.loaded or false, a and a.loaded or false end,
    GetNumAddOns = function() return #WoW.addons end,
    -- #28: the interface an addon was made for (WoW.interfaces[name], else the client's),
    -- and DisableAddOn recorded (Bugsy must never call it: it only suggests).
    GetAddOnInterfaceVersion = function(name) return WoW.interfaces[name] or 16001 end,
    DisableAddOn = function(name) WoW.disabledAddOns[#WoW.disabledAddOns + 1] = name end,
    GetAddOnInfo = function(i)
        local a = addon(i)
        if a then return a.name, a.title, "", true, nil, "INSECURE" end
    end,
}

DEFAULT_CHAT_FRAME = newWidget("ScrollingMessageFrame", UIParent, "ChatFrame1")

-- EventRegistry: callbacks by event, called synchronously.
EventRegistry = { _cb = {} }
function EventRegistry:RegisterCallback(event, fn, owner)
    self._cb[event] = self._cb[event] or {}
    table.insert(self._cb[event], { fn = fn, owner = owner })
end
function EventRegistry:TriggerEvent(event, ...)
    for _, c in ipairs(self._cb[event] or {}) do c.fn(c.owner, ...) end
end

-- Retail's Settings framework, Options > AddOns (#22), recorded in WoW.settings; Blizzard's
-- Settings window, hidden until opened. Both in the 70959 dump.
local function resetSettings()
    WoW.settings = { canvas = {}, addons = {}, subs = {} }
    SettingsPanel = newWidget("Frame", UIParent, "SettingsPanel")
    SettingsPanel:Hide()
    function SettingsPanel:Close(skipTransition) WoW.settings.closedWith = skipTransition; self:Hide() end
    Settings = {
        RegisterCanvasLayoutCategory = function(frame, name)
            local cat = { frame = frame, name = name, GetID = function() return "cat:" .. name end }
            WoW.settings.canvas[#WoW.settings.canvas + 1] = cat
            return cat
        end,
        RegisterAddOnCategory = function(cat) WoW.settings.addons[#WoW.settings.addons + 1] = cat end,
        OpenToCategory = function(id) WoW.settings.opened = id; SettingsPanel:Show() end,
        RegisterCanvasLayoutSubcategory = function(parent, frame, name)
            local cat = { parent = parent, frame = frame, name = name }
            WoW.settings.subs[#WoW.settings.subs + 1] = cat
            return cat
        end,
    }
end
table.insert(WoW.onReset, resetSettings)
resetSettings()

-- Another addon's LibDataBroker-1.1 and LibDBIcon-1.0 (#26: Bugsy borrows them, never
-- embeds them): LibStub hands out recording fakes (as Gnomesweeper's stub, modelled on
-- LibDBIcon MINOR 56: Show/Hide only show or hide the button, never the saved table).
-- WoW.ldb.objects, WoW.ldbi.registered / .buttons. `LibStub = nil`: no addon brought them.
function WoW.newLDB()
    local lib = { objects = {} }
    function lib:NewDataObject(name, obj)
        if self.objects[name] then return nil end          -- the name taken
        self.objects[name] = obj
        return obj
    end
    return lib
end
function WoW.newLDBI()
    local lib = { registered = {}, buttons = {} }
    function lib:Register(name, obj, db)
        local b = newWidget("Button", UIParent, "LibDBIcon10_" .. name)
        b._scripts.OnClick = function(self, mouse) obj.OnClick(self, mouse) end
        b.dataObject, b.db = obj, db
        if db.hide then b:Hide() end
        self.registered[name], self.buttons[name] = db, b
    end
    function lib:Show(name) self.buttons[name]:Show() end
    function lib:Hide(name) self.buttons[name]:Hide() end
    return lib
end
local function resetLibs()
    WoW.ldb, WoW.ldbi = WoW.newLDB(), WoW.newLDBI()
    WoW.libGlass, WoW.libGlassMinor, WoW.glassCalls, WoW.glassFail = nil, nil, 0, nil
    LibStub = setmetatable({}, { __call = function(_, major, silent)
        if major == "LibDataBroker-1.1" then return WoW.ldb end
        if major == "LibDBIcon-1.0" then return WoW.ldbi end
        if major == "LibGlass-1.0" and WoW.libGlass then return WoW.libGlass, WoW.libGlassMinor end
        if not silent then error("Cannot find a library instance of " .. tostring(major)) end
    end })
    -- The client's minimap (in the dump), for Bugsy's own button: its centre in UI units
    -- and its effective scale, which the kit doesn't model.
    Minimap = newWidget("Minimap", UIParent, "Minimap")
    Minimap:SetSize(140, 140)
    function Minimap:GetCenter() return 1000, 600 end
    function Minimap:GetEffectiveScale() return WoW.minimapScale or 1 end
    WoW.minimapScale = 1
    GameTooltip = newWidget("GameTooltip", UIParent, "GameTooltip")
    GameTooltip._lines = {}
    function GameTooltip:AddLine(text) self._lines[#self._lines + 1] = text end
    -- Blizzard_Game's event router (wow-ui-source, forever: Shared/EventRouting.lua), which
    -- holds the blocked-action events on Forever, and the Lua warning window's frame
    -- (Blizzard_ScriptErrorsFrame), both loaded before any addon (B-18, #33).
    WoW.routed = { ADDON_ACTION_FORBIDDEN = true, ADDON_ACTION_BLOCKED = true, TRADE_REQUEST = true }
    GameEvent = {
        UnregisterInternalEvent = function(event) WoW.routed[event] = nil end,
    }
    ScriptErrorsFrame = newWidget("Frame", UIParent, "ScriptErrorsFrame")
    ScriptErrorsFrame:RegisterEvent("LUA_WARNING")
end
table.insert(WoW.onReset, resetLibs)
resetLibs()

-- The other error collector's public names (Capture.COLLECTOR must match; test_collector checks).
COLLECTOR = { global = "BugGrabber", event = "BugGrabber.BugGrabbed" }


-- Another addon's LibGlass-1.0 (#28: borrowed, never embedded): a recording fake with the
-- calls Theme makes. Every call counts in WoW.glassCalls (Theme must call it only while a
-- window is built); WoW.glassFail = "Apply" (or another name) makes that call throw.
function WoW.newLibGlass(minor)
    local lib = {}
    function lib:New(opts)
        local inst = { preset = opts and opts.preset, SIZES = { thin_small = { mask = "mask", maskMargin = 4 } } }
        local function rec(name, fn)
            inst[name] = function(...)
                WoW.glassCalls = WoW.glassCalls + 1
                if WoW.glassFail == name then error("LibGlass: " .. name .. " failed") end
                if fn then return fn(...) end
            end
        end
        rec("Apply", function(host) return { mask = newWidget("MaskTexture", host) } end)
        rec("Mask", function(host) return newWidget("MaskTexture", host) end)
        for _, n in ipairs({ "Reflect", "SetSurfaceAlpha", "SetSurfaceTint", "SetWash", "SetEdge" }) do rec(n) end
        return inst
    end
    WoW.libGlass, WoW.libGlassMinor = lib, minor or 12
    return lib
end

-- Glass UI's suite (API 1): Theme answers WoW.suiteAnswer (a table, or nil and a reason);
-- every Report is recorded in WoW.suiteReports.
function WoW.newSuite()
    WoW.suiteReports, WoW.suiteAsked = {}, 0
    WoW.suiteAnswer = { name = "pearl", preset = "pearl" }
    GlassUI = { Suite = {
        API = 1,
        Theme = function(addon)
            WoW.suiteAsked = WoW.suiteAsked + 1
            if type(WoW.suiteAnswer) == "table" then return { name = WoW.suiteAnswer.name, preset = WoW.suiteAnswer.preset } end
            return nil, WoW.suiteAnswer
        end,
        Report = function(addon, state) WoW.suiteReports[#WoW.suiteReports + 1] = { addon = addon, state = state } end,
    } }
    return GlassUI.Suite
end

Kit.strict({ "BugsyDB", "Bugsy", COLLECTOR.global, "SLASH_BUGSY1", "Bugsy_OnAddonCompartmentClick", "Bugsy_OnAddonCompartmentEnter", "Bugsy_OnAddonCompartmentLeave", "Settings", "SettingsPanel", "LibStub", "GameTooltip", "Minimap", "GlassUI", "UISpecialFrames", "BugsyFrame", "GameEvent", "ScriptErrorsFrame" })
