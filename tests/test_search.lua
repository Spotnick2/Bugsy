-- Search (#84): case folded with the client's C_Intl.FoldCase when it has one, so accented
-- capitals match a lower-case query; words in any order; the newest sample's locals
-- searched too. Without C_Intl, ASCII folding only, as before.
dofile("tests/wow_stubs.lua")
dofile("tests/harness.lua")

WoW.reset()
local ns = loadAddon()
local M = ns.Model

-- A fake FoldCase: the client's folds every cased letter; this one knows three, in UTF-8.
local FOLD = { ["\195\132"] = "\195\164", ["\195\137"] = "\195\169", ["\195\150"] = "\195\182" } -- Ä É Ö
local folds = 0
local function withFold(fn)
    C_Intl = { FoldCase = fn or function(s) folds = folds + 1; return (s:gsub("\195[\132\137\150]", FOLD)) end }
end
local function noFold() C_Intl = nil end

local function problem(t)
    return { id = t.id or 1, title = t.title or "", attribution = t.addon and { named = { addon = t.addon, source = "ADDON_ACTION" } } or nil,
        last = { { message = t.message, stack = t.stack, locals = t.locals } } }
end

-- "Fehler beim Öffnen der Ärztekammer: Échec" (German and French capitals).
local p = problem({ title = "Fehler beim \195\150ffnen", message = "Fehler beim \195\150ffnen der \195\132rztekammer: \195\137chec",
    stack = "[Interface/AddOns/Gilde/Kern.lua]:12: in function <Interface/AddOns/Gilde/Kern.lua:11>",
    locals = "self = <table> {\n  zielName = \"Gr\195\182\195\159e\"\n}" })

-- Without C_Intl: today's behaviour, ASCII only.
noFold()
check(M.Matches(p, "FEHLER"), "no C_Intl: ASCII capitals still fold")
check(not M.Matches(p, "\195\182ffnen"), "no C_Intl: 'öffnen' misses 'Öffnen' (ASCII folding only)")
check(M.Matches(p, "\195\150ffnen"), "no C_Intl: the same capitals still match")
check(M.Matches(p, "   "), "a blank query matches everything")
check(M.Matches(p, nil), "no query matches everything")

-- With it: accented capitals match the same word in lower case, both ways round.
withFold()
check(M.Matches(p, "\195\182ffnen"), "'öffnen' finds 'Öffnen'")
check(M.Matches(p, "\195\164rztekammer"), "'ärztekammer' finds 'Ärztekammer'")
check(M.Matches(p, "\195\169CHEC"), "'éCHEC' finds 'Échec' (the query is folded too)")
check(M.Matches(p, "\195\150FFNEN"), "'ÖFFNEN' finds 'Öffnen'")
check(folds > 0, "through C_Intl.FoldCase")

-- Words: each must be found, in any order.
check(M.Matches(p, "kern.lua  \195\182ffnen"), "two words, in any order")
check(not M.Matches(p, "\195\182ffnen schlie\195\159en"), "every word must be found")
check(not M.Matches(p, "beim \195\150ffnen der X"), "one missing word is enough to miss")

-- The newest sample's locals are searched.
check(M.Matches(p, "zielname"), "a local's name is searchable")
check(M.Matches(p, "gr\195\182\195\159e"), "and its value")
local cut = problem({ title = "x", locals = { text = "panelHeight = 12", truncated = true, originalLength = 4000 } })
check(M.Matches(cut, "panelheight"), "cut locals are searched by their text")
local marked = problem({ title = "x", locals = { unavailable = true, reason = "off" } })
check(not M.Matches(marked, "off"), "a marker is not text")

-- A fold that throws, or returns no string, falls back to :lower().
withFold(function() error("boom") end)
check(M.Matches(p, "fehler"), "a throwing FoldCase: ASCII still folds")
check(not M.Matches(p, "\195\182ffnen"), "and nothing more")
withFold(function() return nil end)
check(M.Matches(p, "FEHLER beim"), "a FoldCase returning nil: ASCII still folds")
withFold(function() return 42 end)
check(M.Matches(p, "fehler"), "a FoldCase returning a number: ASCII still folds")

-- A NUL byte: never handed to FoldCase (a cstring would cut the text there), and it only
-- splits the folding, never turns it off (Codex on #85). The fake cuts at a NUL, as a cstring.
local gotNul = false
withFold(function(s)
    if s:find("\0", 1, true) then gotNul = true end
    s = s:sub(1, (s:find("\0", 1, true) or #s + 1) - 1)
    return (s:gsub("\195[\132\137\150]", FOLD))
end)
local nul = problem({ title = "a\0b", message = "after the NUL: Tail" })
check(M.Matches(nul, "tail"), "the text after a NUL is still searched")
local clean = problem({ title = "x", message = "Fehler beim \195\150ffnen", locals = "name = \"a\0b\"" })
check(M.Matches(clean, "\195\182ffnen"), "a NUL in the locals: the clean message still folds accents")
check(M.Matches(clean, "name"), "and the locals are still searched")
local split = problem({ title = "vor\0\195\132rzte\0nach" })
check(M.Matches(split, "\195\164rzte"), "accents between two NULs still fold")
check(M.Matches(split, "nach") and M.Matches(split, "vor"), "and the text on each side is kept")
check(not gotNul, "FoldCase never got a NUL")

-- The addon picker: title or folder, folded, every word.
withFold()
local list = {
    { name = "Gilde", title = "\195\132rzte-Gilde" },
    { name = "OtherAddon", title = "Other Addon" },
}
local function names(out) local t = {} for _, a in ipairs(out) do t[#t + 1] = a.name end return table.concat(t, ",") end
eq(names(M.SearchAddons(list, "\195\164rzte")), "Gilde", "the picker folds accented capitals")
eq(names(M.SearchAddons(list, "addon other")), "OtherAddon", "the picker: words in any order")
eq(names(M.SearchAddons(list, "gilde \195\164rzte")), "Gilde", "the picker: folder and title together")
eq(names(M.SearchAddons(list, "  ")), "Gilde,OtherAddon", "the picker: a blank query keeps them all")
noFold()
eq(names(M.SearchAddons(list, "\195\164rzte")), "", "the picker without C_Intl: ASCII folding only")
eq(names(M.SearchAddons(list, "OTHER")), "OtherAddon", "the picker without C_Intl: ASCII still folds")

done("test_search")
