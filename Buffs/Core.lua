-- Bundled from WoW Utils by tools/sync_buffs.py. Edit WoW Utils, then sync; changes made here are overwritten.
-- Startup, saved settings, events and slash commands.
local ADDON, crm = ...
local ns = crm.BuffTool or { crm = crm }
crm.BuffTool = ns
local D, Stock, B, G = ns.Data, ns.Stock, ns.Buffs, ns.Game

function ns.Print(msg)
	DEFAULT_CHAT_FRAME:AddMessage("|cff33ccffWoW CRM buffs:|r " .. tostring(msg))
end

local DEFAULTS = { strip = true, stripGet = true, getCollapsed = false, stripCamp = true, stripCombat = true, logs = true, autoLog = true, guide = true, talents = true, style = "auto", extras = true, locked = false }

function ns.InitDB(db)
	db = type(db) == "table" and db or {}
	db.settings = type(db.settings) == "table" and db.settings or {}
	for k, v in pairs(DEFAULTS) do if db.settings[k] == nil then db.settings[k] = v end end
	db.specs = type(db.specs) == "table" and db.specs or {} -- [character] = talent tree 1-3, or "tank" (Feral)
	db.goals = type(db.goals) == "table" and db.goals or {} -- [character] = "quest", "dungeon" or "raid"
	db.runs = type(db.runs) == "table" and db.runs or {} -- [character] = { part, ticked, logged, closed }: the dungeon guide
	db.muted = type(db.muted) == "table" and db.muted or {}
	db.bank = type(db.bank) == "table" and db.bank or {}
	db.bankSeen = type(db.bankSeen) == "table" and db.bankSeen or {}
	return db
end

-- ---------------------------------------------------------------- the buff check
local bankOpen = false

-- Reading every other character's bags and bank is the slow part, and they do not change while
-- you play this one, so that is done at most once a minute. Counts of your own bags and bank are
-- asked of the game once per item per look.
local STOCK_SECONDS = 60
local stock, stockAt
local bagCounts, bankCounts = {}, {}
function ns.ForgetStock() stock = nil end

local function bagCount(id)
	local n = bagCounts[id]
	if not n then n = G.BagCount(id); bagCounts[id] = n end
	return n
end
local function bankCount(id)
	local n = bankCounts[id]
	if not n then n = G.BankCount(id); bankCounts[id] = n end
	return n
end

local function currentStock(me)
	bagCounts, bankCounts = {}, {}
	local now = G.try(G.fn("GetTime")) or 0
	if not stock or now - stockAt > STOCK_SECONDS then
		stockAt = now
		stock = Stock.Collect({
			me = me,
			guid = G.try(G.fn("UnitGUID"), "player"),
			bags = bagCount,
			bank = bankCount,
			savedBank = ns.db.bank[me],
			mastercraft = rawget(_G, "MastercraftDB"),
			brother = rawget(_G, "BrotherBags"),
		})
	end
	return stock
end

-- What your characters' profession scans say they can make. Reading them all takes a moment, so
-- it is kept until a profession window closes, or ten minutes.
local recipes, recipesAt
function ns.RecipeIndex()
	local now = G.try(G.fn("GetTime")) or 0
	if not recipes or now - recipesAt > 600 then
		recipes, recipesAt = ns.Howto.Index(rawget(_G, "MastercraftDB")), now
	end
	return recipes
end

-- How easy an item is to come by: 0 one of your characters has it, 1 one can make it, 2 neither.
local function access(id)
	if #Stock.Find(stock, id) > 0 then return 0 end
	local made = ns.RecipeIndex().byOutput[id]
	return made and made[1].learned and 1 or 2
end

-- Who of your characters can make it.
local function maker(id)
	local made = ns.RecipeIndex().byOutput[id]
	return made and made[1].learned and made[1].who or nil
end

-- This character's own recipe for it, when they know it: { prof, reagents }.
local function recipe(id)
	local me, name = G.try(G.fn("UnitGUID"), "player"), G.MyName():lower()
	for _, r in ipairs(ns.RecipeIndex().byOutput[id] or {}) do
		if r.learned and (r.guid == me or r.who:lower() == name) then return r end
	end
end
local function learned(id) return recipe(id) ~= nil end

-- What you are doing, when you have not said: the kind of place you are in; else questing until the
-- level cap, and dungeons at it.
function ns.AutoGoal()
	local _, kind = G.try(G.fn("IsInInstance"))
	if kind == "raid" then return "raid" elseif kind == "party" then return "dungeon" end
	return G.Level() < G.MaxLevel() and "quest" or "dungeon"
end

function ns.SetGoal(goal)
	ns.db.goals[G.MyName()] = goal
	ns.Refresh()
end

local function snapshotBank()
	if not bankOpen then return end
	local me, snap = G.MyName(), {}
	for _, id in ipairs(D.AllItems()) do
		local n = G.BankCount(id)
		if n > 0 then snap[id] = n end
	end
	ns.db.bank[me] = snap
	ns.ForgetStock()
	ns.db.bankSeen[me] = time and time() or 0
end

function ns.State()
	local me = G.MyName()
	local auras, auraIds, auraTimes = G.Auras()
	local override = ns.Camp.STYLE_ORDER[ns.db.settings.style] and ns.db.settings.style or nil
	local ranks, talents = G.TalentRanks(), G.TalentPoints()
	if ranks and not ns.Spec.TopTree(talents) then talents = ns.Talents.InTrees(G.Class(), ranks) end
	-- a spec this character was told to use wins over talents and /crm buffs style
	local spec = ns.db.specs[me]
	if spec == "tank" then override = G.Class() == "WARRIOR" and "offtank" or "tank" elseif spec then override, talents = nil, { [spec] = 1 } end
	return {
		specChoice = spec,
		goal = ns.db.goals[me] or ns.AutoGoal(),
		goalChoice = ns.db.goals[me],
		maker = maker,
		learned = learned,
		recipe = recipe,
		itemName = G.ItemName,
		firstAid = G.Skill("First Aid"),
		debuffs = G.Debuffs(),
		me = me,
		class = G.Class(),
		level = G.Level(),
		auras = auras,
		auraIds = auraIds,
		auraTimes = auraTimes,
		resting = G.Resting(),
		extraFoods = G.BagFoods(),
		talents = talents,
		ranks = ranks,
		styleOverride = override,
		weapons = G.Weapons(),
		tracking = G.Tracking(),
		known = G.Known,
		itemLevel = G.ItemLevel,
		itemSpell = G.ItemSpell,
		stock = currentStock(me),
		access = access,
		cooldown = G.CooldownLeft,
		price = G.Price,
		muted = ns.db.muted,
		extras = ns.db.settings.extras,
		maxLevel = G.MaxLevel(),
		style = override or ns.Camp.StyleFromTalents(G.Class(), talents),
		styleAuto = override == nil,
	}
end

-- Say which spec this character plays: a tree number, "tank" for a Feral tank, or nil for "from talents".
function ns.SetSpec(spec)
	ns.db.specs[G.MyName()] = spec
	if not spec then ns.db.settings.style = "auto" end
	ns.Refresh()
end

-- What there is to choose from: { { spec, name }, ... }
function ns.SpecChoices()
	local class, out = G.Class(), {}
	for i, name in ipairs(ns.Spec.TREES[class] or {}) do out[i] = { i, name } end
	if class == "DRUID" then out[#out + 1] = { "tank", "Feral tank" } end
	if class == "WARRIOR" then out[#out + 1] = { "tank", "Off-spec tank" } end
	return out
end

-- ---------------------------------------------------------------- errors
-- The game hides Lua errors unless "Display Lua errors" is on, so WoW CRM's buff reminders catches its own:
-- it says so once in chat, and keeps the message and where it happened in its saved data
-- (WoWCRMBuffsDB.errors) so it can be read after a /reload. /crm buffs errors shows them.
local said = {}
local unpack = table.unpack or unpack
local function stackText()
	local ds = rawget(_G, "debugstack")
	if type(ds) == "function" then local ok, s = pcall(ds, 3, 10, 0); if ok then return s end end
	if debug and debug.traceback then return debug.traceback("", 3) end
	return ""
end

function ns.Report(where, err, stack)
	local msg = tostring(err)
	ns.lastError = where .. ": " .. msg
	if ns.db then
		ns.db.errors = type(ns.db.errors) == "table" and ns.db.errors or {}
		local list, dup = ns.db.errors, false
		for _, e in ipairs(list) do if e.msg == msg then dup = true; e.count = (e.count or 1) + 1 end end
		if not dup and #list < 10 then
			list[#list + 1] = { when = time and time() or 0, where = where, msg = msg, stack = stack or "", version = ns.VERSION }
		end
	end
	if not said[msg] then
		said[msg] = true
		ns.Print("|cffff4444something went wrong (" .. where .. "): " .. msg .. "|r  (/crm buffs errors shows it again)")
	end
end

-- Run f(...) and report any error instead of stopping.
function ns.Safe(where, f, ...)
	local args, n = { ... }, select("#", ...)
	local stack
	local ok, err = xpcall(function() return f(unpack(args, 1, n)) end, function(e) stack = stackText(); return e end)
	if not ok then ns.Report(where, err, stack) end
	return ok
end

local dirty, sinceDirty, sinceRefresh = false, 0, 0

-- Your own buffs during a fight (B.Watch). blind: the game hid a cast, so it could have been any of
-- them; better silent than wrong until the fight is over.
local watch, lasts, blind = {}, {}, false
local function inFight()
	if #watch == 0 or not ns.UI then return end
	local due = {}
	if ns.db.settings.stripCombat and ns.UI.Wanted() then
		if G.AurasReadable() then
			local auras, _, times = G.Auras()
			B.WatchAuras(watch, auras, times, lasts)
			blind = false
		end
		if not blind then due = B.Due(watch, G.try(G.fn("GetTime")) or 0) end
	end
	ns.UI.Alert(due)
end

-- Points to spend are said once in chat, and again when they change.
local saidPoints
local function sayTalents()
	local text = ns.db.settings.talents and ns.Talents.SpendText(ns.talents) or nil
	if text and text ~= saidPoints then ns.Print(text .. " /crm buffs shows the build.") end
	saidPoints = text
end

local function refresh()
	if not ns.ready then return end
	if G.InCombat() then return end -- secure buttons cannot change in combat; the strip is hidden then
	dirty, sinceRefresh = false, 0
	ns.Spec.logs = ns.db.settings.logs
	ns.state = ns.State()
	ns.results = B.Evaluate(ns.state)
	ns.cures = B.Cures(ns.state)
	local first, last = B.CureResults(ns.cures, ns.state)
	for i, r in ipairs(first) do table.insert(ns.results, i, r) end
	for _, r in ipairs(last) do ns.results[#ns.results + 1] = r end
	ns.camp = ns.Camp.Evaluate(ns.state)
	ns.talents = ns.db.settings.logs and ns.Talents.Advise(ns.state) or nil
	sayTalents()
	watch, blind = B.Watch(ns.results, ns.state, lasts), false
	if ns.UI then ns.UI.Update(ns.results, ns.state) end
end
function ns.Refresh() ns.Safe("refresh", refresh) end

-- Something changed: look again in a moment, together with whatever else changes meanwhile.
function ns.Dirty()
	if not dirty then dirty, sinceDirty = true, 0 end
end

-- ---------------------------------------------------------------- combat log
-- In dungeons and raids, have the game write its combat log file, so the run can go to Warcraft Logs.
-- An add-on cannot upload it: the Archon App does. Logging you started yourself is left alone.
local ours = false
function ns.AutoLog()
	local _, kind = G.try(G.fn("IsInInstance"))
	local inside = kind == "raid" or kind == "party"
	if inside and ns.db.settings.autoLog then
		if G.Logging() then return end
		if G.SetLogging(true) then
			if not ours then ns.Print("combat logging is on for this " .. (kind == "raid" and "raid" or "dungeon") .. ". /crm buffs autolog turns this off.") end
			ours = true
		else
			ns.Print("the game did not start its combat log. Type /combatlog to try it yourself.")
		end
	elseif ours and not G.Ghost() then -- running back after a wipe is still the same run
		ours = false
		if G.SetLogging(false) then ns.Print("combat logging is off. /crm buffs steps shows how to upload and review the run.") end
	end
end

-- ---------------------------------------------------------------- the dungeon guide
function ns.Run()
	local me = G.MyName()
	local run = ns.db.runs[me]
	if type(run) ~= "table" or type(run.ticked) ~= "table" then run = { ticked = {} }; ns.db.runs[me] = run end
	return run
end

-- What the guide shows now, or nil when there is nothing to show.
function ns.Guide()
	local run = ns.Run()
	if not run.part or run.closed then return nil end
	local missing = {}
	for _, r in ipairs(B.Reminders(ns.results or {})) do missing[#missing + 1] = r.group.label end
	return ns.Steps.Look(run, { missing = missing, spend = ns.Talents.SpendText(ns.db.settings.talents and ns.talents or nil), durability = G.Durability(),
		logging = G.Logging(), logged = run.logged, autoLog = ns.db.settings.autoLog })
end

function ns.StartGuide()
	local _, kind = G.try(G.fn("IsInInstance"))
	local inside = kind == "raid" or kind == "party"
	ns.db.runs[G.MyName()] = { part = inside and "inside" or "before", ticked = {}, logged = inside and G.Logging() or nil }
	ns.Refresh()
end

function ns.CloseGuide() ns.Run().closed = true; ns.UI.Guide() end

function ns.Tick(key)
	local run = ns.Run()
	run.ticked[key] = true
	local now = ns.Guide()
	if run.part == "after" and now and not now.current then
		ns.db.runs[G.MyName()] = nil
		ns.Print("all steps done. The guide comes back with your next dungeon group, or type /crm buffs steps.")
	end
	ns.UI.Guide()
end

-- A guide that opened for a group is put away when the group breaks up before going in.
local function dropStale()
	local run = ns.Run()
	if run.auto and run.part == "before" and G.GroupSize() < 2 then ns.db.runs[G.MyName()] = nil; ns.UI.Guide() end
end

-- Going in or out of a dungeon turns the page. Called after AutoLog, so the recording has started by now.
function ns.MoveGuide()
	if not ns.db.settings.guide then return end
	local _, kind = G.try(G.fn("IsInInstance"))
	local inside = kind == "raid" or kind == "party"
	if not inside and G.Ghost() then return end
	dropStale()
	local run = ns.Run()
	local after = ns.Steps.Move(run, inside, run.logged)
	if inside and G.Logging() then after.logged = true end
	ns.db.runs[G.MyName()] = after
	ns.UI.Guide()
end

-- A nearly full group outside a dungeon is probably about to go into one: open the guide once per group.
local offered = false
local function groupChanged()
	if not ns.ready then return end
	local n = G.GroupSize()
	if n < 2 then offered = false; dropStale() end
	if n < 4 or offered or not ns.db.settings.guide or G.InCombat() then return end
	offered = true
	local _, kind = G.try(G.fn("IsInInstance"))
	if kind == "raid" or kind == "party" or ns.Run().part then return end -- do not throw away steps you are on
	ns.StartGuide()
	ns.Run().auto = true
end

-- ---------------------------------------------------------------- events
local frame = CreateFrame("Frame")
ns.eventFrame = frame
local handlers = {}
local function on(event, f)
	handlers[event] = f
	-- unknown event names raise an error on newer clients; skip the ones this client lacks
	pcall(frame.RegisterEvent, frame, event)
end

frame:SetScript("OnEvent", function(_, event, ...)
	local f = handlers[event]
	if f and (ns.ready or event == "PLAYER_LOGIN") then ns.Safe(event, f, ...) end
end)

-- A full look happens only when something changed, at most once a second, and never in combat or
-- while neither the reminders nor the window can be seen. Once a minute it looks regardless.
local WAIT, GAP, WEAPON_EVERY, FULL_EVERY = 0.3, 1, 5, 60
local step, sinceWeapon, sinceFight, weaponBuffs = 0, 0, 0, nil
frame:SetScript("OnUpdate", function(_, dt)
	step = step + dt
	if step < 0.1 then return end
	dt, step = step, 0
	if not ns.ready then return end
	sinceDirty, sinceRefresh, sinceWeapon = sinceDirty + dt, sinceRefresh + dt, sinceWeapon + dt
	if G.InCombat() then
		sinceFight = sinceFight + dt
		if sinceFight >= 0.5 then sinceFight = 0; ns.Safe("combat", inFight) end
	end
	if G.InCombat() or (ns.UI and not ns.UI.Wanted()) then dirty = true; return end
	-- temporary weapon buffs run out without telling anyone, so check just that every few seconds
	if sinceWeapon > WEAPON_EVERY then
		sinceWeapon = 0
		local now = G.WeaponBuffs()
		if now ~= weaponBuffs then weaponBuffs, dirty = now, true end
	end
	if (dirty and sinceDirty > WAIT and sinceRefresh >= GAP) or sinceRefresh > FULL_EVERY then
		dirty, sinceRefresh = false, 0
		ns.Refresh()
	end
end)

-- Each file sets its part of ns when it loads; a file the game could not read leaves a gap.
local PARTS = { { "Data", "Data.lua" }, { "Stock", "Stock.lua" }, { "Howto", "Howto.lua" }, { "Spec", "Spec.lua" },
	{ "Talents", "Talents.lua" }, { "Steps", "Steps.lua" }, { "Buffs", "Buffs.lua" }, { "Camp", "Camp.lua" }, { "Game", "Game.lua" }, { "UI", "UI.lua" } }

function ns.Start()
	if ns.ready then return end
	WoWCRMBuffsDB = ns.InitDB(rawget(_G, "WoWCRMBuffsDB"))
	ns.db = WoWCRMBuffsDB
	ns.db.errors = nil -- a fresh list for this session
	local missing = {}
	for _, p in ipairs(PARTS) do if not ns[p[1]] then missing[#missing + 1] = p[2] end end
	if #missing > 0 then ns.Report("load", "the game could not load " .. table.concat(missing, ", ")) end
	ns.ready = true
	if ns.UI then ns.Safe("startup", ns.UI.Init) end
	ns.Refresh()
end
on("PLAYER_LOGIN", function() if ns.crm.BuffToolEnabled() then ns.Start() end end)

local function aura(unit) if unit == "player" then ns.Dirty() end end
-- only your own: the game sends these for everyone around you, which adds up in a crowd
local function onPlayer(event, f)
	handlers[event] = f
	pcall(frame.RegisterUnitEvent, frame, event, "player")
end
onPlayer("UNIT_AURA", aura)
onPlayer("UNIT_INVENTORY_CHANGED", aura)
onPlayer("UNIT_SPELLCAST_SUCCEEDED", function(unit, _, id)
	if unit ~= "player" or #watch == 0 then return end
	local name = G.CastName(id)
	if name then B.WatchCast(watch, name, G.try(G.fn("GetTime")) or 0) elseif G.InCombat() then blind = true end
end)
for _, e in ipairs({ "PLAYER_ENTERING_WORLD", "PLAYER_EQUIPMENT_CHANGED", "MINIMAP_UPDATE_TRACKING",
	"PLAYER_LEVEL_UP", "PLAYER_UPDATE_RESTING", "ZONE_CHANGED_NEW_AREA", "UPDATE_EXHAUSTION",
	"CHARACTER_POINTS_CHANGED", "TRAIT_CONFIG_UPDATED", "TRAIT_NODE_CHANGED", "PLAYER_TALENT_UPDATE" }) do
	on(e, ns.Dirty)
end
-- the kind of place you are in is known by now; a /reload stops the game's log, so this also restarts it
on("PLAYER_ENTERING_WORLD", function() ns.Dirty(); if ns.ready then ns.AutoLog(); ns.MoveGuide() end end)
on("ZONE_CHANGED_NEW_AREA", function() ns.Dirty(); if ns.ready then ns.AutoLog(); ns.MoveGuide() end end)
on("GROUP_ROSTER_UPDATE", groupChanged)
on("UPDATE_INVENTORY_DURABILITY", function() if ns.ready and ns.Run().part == "before" then ns.UI.Guide() end end)
-- sent once after a batch of bag changes; BAG_UPDATE comes once per bag
on("BAG_UPDATE_DELAYED", function() snapshotBank(); ns.Dirty() end)
-- every add-on's item lookups arrive here: only the ones this add-on asked for matter
on("GET_ITEM_INFO_RECEIVED", function(id, ok) if G.ItemArrived(id, ok) then ns.Dirty() end end)
on("SPELLS_CHANGED", function() G.ForgetSpellbook(); ns.Dirty() end)
on("LEARNED_SPELL_IN_TAB", function() G.ForgetSpellbook(); ns.Dirty() end)
on("BANKFRAME_OPENED", function() bankOpen = true; snapshotBank(); ns.Dirty() end)
on("PLAYERBANKSLOTS_CHANGED", function() snapshotBank(); ns.Dirty() end)
on("BANKFRAME_CLOSED", function() snapshotBank(); bankOpen = false; ns.Dirty() end)
on("TRADE_SKILL_CLOSE", function() recipes = nil end)
on("PLAYER_REGEN_DISABLED", function()
	-- this handler runs just before combat lockdown starts: the last moment to hide secure buttons
	if ns.UI then ns.UI.EnterCombat() end
end)
on("PLAYER_REGEN_ENABLED", function()
	if ns.UI then ns.UI.LeaveCombat() end
	ns.Refresh()
end)

-- ---------------------------------------------------------------- slash commands
local function check()
	local s = ns.State()
	local bits = {}
	for n in pairs(s.tracking) do bits[#bits + 1] = n end
	ns.Print(("%s, %s level %d. Interface %s."):format(s.me, s.class, s.level, tostring(select(4, G.try(G.fn("GetBuildInfo"))))))
	ns.Print("tracking on: " .. (#bits > 0 and table.concat(bits, ", ") or "none the game reports"))
	local buffs = {}
	for n in pairs(s.auras) do buffs[#buffs + 1] = n end
	table.sort(buffs)
	ns.Print("your buffs: " .. (#buffs > 0 and table.concat(buffs, ", ") or "none"))
	local plan = ns.Camp.Plan(s)
	ns.Print(("camp buffs ranked for: %s%s, from %s"):format(plan.label, s.styleAuto and " (from your talents)" or " (set with /crm buffs style)", plan.source))
	local w = s.weapons[16]
	ns.Print("main hand: " .. (w and (("item %d, kind %s, buffed: %s"):format(w.id, tostring(w.subclass), w.enchanted and "yes" or "no")) or "none"))
	local api = {}
	for _, name in ipairs({ "C_UnitAuras.GetAuraDataByIndex", "UnitBuff", "GetWeaponEnchantInfo", "C_Minimap.GetTrackingInfo",
		"GetTrackingTexture", "C_SpellBook.GetSpellBookItemName", "GetSpellBookItemName", "C_Item.GetItemCount" }) do
		api[#api + 1] = name .. (G.fn(name) and " yes" or " no")
	end
	ns.Print("game calls: " .. table.concat(api, "; "))
	ns.Print(("other characters' bags: Mastercraft %s, BagBrother %s"):format(
		rawget(_G, "MastercraftDB") and "found" or "not found", rawget(_G, "BrotherBags") and "found" or "not found"))
end

local function groupKeys()
	local keys = {}
	for _, g in ipairs(D.GROUPS) do keys[#keys + 1] = g.key end
	for _, c in ipairs(D.CURES) do keys[#keys + 1] = c.key end
	return table.concat(keys, ", ")
end

function ns.Slash(msg)
	msg = (msg or ""):lower():gsub("^%s+", ""):gsub("%s+$", "")
	local cmd, arg = msg:match("^(%S*)%s*(.-)$")
	if not ns.ready then ns.Print("still loading."); return end
	if not ns.UI and cmd ~= "errors" and cmd ~= "check" then
		ns.Print("the window part of WoW CRM's buff reminders did not load. /crm buffs errors shows why.")
		return
	end
	if cmd == "" then
		ns.UI.Toggle()
	elseif cmd == "buffs" or cmd == "strip" then
		ns.db.settings.strip = not ns.db.settings.strip
		ns.Print("buff reminders " .. (ns.db.settings.strip and "on." or "off."))
		ns.Refresh()
	elseif cmd == "get" or cmd == "shop" then
		ns.db.settings.stripGet = not ns.db.settings.stripGet
		ns.Print("\"Worth getting\" on the reminder strip " .. (ns.db.settings.stripGet and "on." or "off."))
		ns.Refresh()
	elseif cmd == "extras" then
		ns.db.settings.extras = not ns.db.settings.extras
		ns.Print("elixirs and scrolls " .. (ns.db.settings.extras and "included." or "left out."))
		ns.Refresh()
	elseif cmd == "mute" or cmd == "unmute" then
		local g = D.Group(arg)
		for _, c in ipairs(D.CURES) do if c.key == arg then g = c end end
		if not g then ns.Print("which one? " .. groupKeys()); return end
		ns.db.muted[g.key] = (cmd == "mute") or nil
		ns.Print(g.label .. (cmd == "mute" and " muted." or " unmuted."))
		ns.Refresh()
	elseif cmd == "camp" then
		ns.db.settings.stripCamp = not ns.db.settings.stripCamp
		ns.Print("camp buffs on the reminder strip " .. (ns.db.settings.stripCamp and "on." or "off."))
		ns.Refresh()
	elseif cmd == "logs" then
		ns.db.settings.logs = not ns.db.settings.logs
		ns.Print("Warcraft Logs numbers " .. (ns.db.settings.logs and "on." or "off: everything goes by item stats."))
		ns.Refresh()
	elseif cmd == "steps" or cmd == "guide" then
		if arg == "off" or arg == "on" then
			ns.db.settings.guide = arg == "on"
			ns.Print("the dungeon guide " .. (arg == "on" and "opens by itself." or "opens only when you type /crm buffs steps."))
			return
		end
		local run = ns.Run()
		if run.part and run.closed then run.closed = nil; ns.UI.Guide()
		elseif run.part and arg ~= "new" then ns.CloseGuide()
		else ns.StartGuide() end
	elseif cmd == "autolog" then
		ns.db.settings.autoLog = not ns.db.settings.autoLog
		ns.Print("combat logging in dungeons and raids " .. (ns.db.settings.autoLog and "on." or "off."))
		ns.AutoLog()
		ns.Refresh()
	elseif cmd == "talents" then
		if not ns.talents then
			ns.Print(ns.db.settings.logs and "no build for your spec, or the game does not show your talents." or "talent builds come from Warcraft Logs, which is off (/crm buffs logs).")
			return
		end
		ns.Print(ns.Talents.SpendText(ns.talents) or ("no points to spend. %d of your %d points match the build."):format(ns.talents.matched, ns.talents.spent))
	elseif cmd == "combat" then
		ns.db.settings.stripCombat = not ns.db.settings.stripCombat
		ns.Print("reminders during a fight " .. (ns.db.settings.stripCombat and "on." or "off."))
	elseif cmd == "style" then
		if arg == "auto" or ns.Camp.STYLE_ORDER[arg] then
			ns.db.settings.style = arg
			ns.db.specs[G.MyName()] = nil
			ns.Refresh()
			ns.Print("camp buffs ranked for: " .. ns.camp.label .. (arg == "auto" and " (from your talents)" or "") .. ".")
		else
			ns.Print("/crm buffs style auto, tank, melee, ranged, caster or healer")
		end
	elseif cmd == "spec" then
		local names, pick = {}, nil
		for _, c in ipairs(ns.SpecChoices()) do
			names[#names + 1] = c[2]:lower()
			if arg ~= "" and (c[2]:lower() == arg or (not pick and c[2]:lower():find(arg, 1, true) == 1)) then pick = c[1] end
		end
		if pick or arg == "auto" then
			ns.SetSpec(pick)
			ns.Print("picks are now for: " .. ns.camp.label .. (pick and "." or " (from your talents)."))
		else
			ns.Print("/crm buffs spec auto, " .. table.concat(names, ", "))
		end
	elseif cmd == "goal" then
		if arg == "auto" or arg == "quest" or arg == "dungeon" or arg == "raid" then
			ns.SetGoal(arg ~= "auto" and arg or nil)
			ns.Print("goal: " .. arg .. ".")
		else
			ns.Print("/crm buffs goal auto, quest, dungeon or raid")
		end
	elseif cmd == "lock" then
		ns.db.settings.locked = not ns.db.settings.locked
		ns.Print("reminders " .. (ns.db.settings.locked and "locked in place." or "can be dragged."))
		ns.Refresh()
	elseif cmd == "reset" then
		ns.db.settings.point = nil
		ns.UI.Place()
		ns.Print("reminders moved back to the top of the screen.")
	elseif cmd == "check" then
		check()
	elseif cmd == "errors" then
		local list = ns.db.errors or {}
		if #list == 0 then ns.Print("no errors this session.") end
		for i, e in ipairs(list) do
			ns.Print(("%d. (%s%s) %s"):format(i, e.where, (e.count or 1) > 1 and (", " .. e.count .. " times") or "", e.msg))
		end
	else
		ns.Print("/crm buffs - open the window; /crm buffs buffs - reminders on/off; /crm buffs get - \"worth getting\" on the strip on/off;")
		ns.Print("/crm buffs extras - elixirs and scrolls on/off; /crm buffs camp - camp buffs on the strip on/off; /crm buffs combat - your own buffs during a fight on/off;")
		ns.Print("/crm buffs spec <name> or auto - which spec you play, for the best picks;")
		ns.Print("/crm buffs goal auto|quest|dungeon|raid - what you are preparing for; /crm buffs logs - Warcraft Logs numbers on/off;")
		ns.Print("/crm buffs steps - the dungeon guide, step by step (/crm buffs steps off: do not open it by itself; /crm buffs steps new: start over);")
		ns.Print("/crm buffs talents - what to spend points on; /crm buffs autolog - combat logging in dungeons and raids on/off;")
		ns.Print("/crm buffs style auto|tank|melee|ranged|caster|healer - how you play, for the best camp buffs;")
		ns.Print("/crm buffs mute <name> or unmute <name>; /crm buffs lock; /crm buffs reset; /crm buffs check. Names: " .. groupKeys())
	end
end

