-- Bundled from WoW Utils by tools/sync_buffs.py. Edit WoW Utils, then sync; changes made here are overwritten.
-- Reads what the buff manager needs from the game. Every call is guarded: this client mixes
-- old and new APIs, so each question tries the modern call first and the old one after.
local _, crm = ...
local ns = crm.BuffTool or { crm = crm }
crm.BuffTool = ns
local G = {}
ns.Game = G

local paths = {} -- "C_Item.GetItemCount" -> { "C_Item", "GetItemCount" }: split once, looked up often
local function fn(path)
	local parts = paths[path]
	if not parts then
		parts = {}
		for part in path:gmatch("[^%.]+") do parts[#parts + 1] = part end
		paths[path] = parts
	end
	local t = _G
	for i = 1, #parts do
		if type(t) ~= "table" then return nil end
		t = rawget(t, parts[i])
	end
	return type(t) == "function" and t or nil
end
G.fn = fn

local unpack = table.unpack or unpack
local function pack(...) return { n = select("#", ...), ... } end
local function try(f, ...)
	if not f then return nil end
	local r = pack(pcall(f, ...))
	if not r[1] then return nil end
	-- a game call that returns nothing at all (an empty bag slot) still gives one nil, so
	-- firstNumber(try(...)) and the like never see "no value"
	if r.n < 2 then return nil end
	-- values this client hides from add-ons read as unknown: comparing one is an error
	local hidden = rawget(_G, "issecretvalue")
	if hidden then
		for i = 2, r.n do if hidden(r[i]) then r[i] = nil end end
	end
	return unpack(r, 2, r.n)
end
G.try = try

-- Only the first thing a game call returns. tonumber(f()) passes on the rest too, and takes a
-- second one as a number base: TradeSkillMaster returns nil and a message, which is an error.
local function firstNumber(v) return tonumber(v) end

local function secret(v)
	local f = fn("issecretvalue")
	return f and f(v) or false
end

-- ---------------------------------------------------------------- you
function G.Class()
	local _, file = try(fn("UnitClass"), "player")
	return file or "WARRIOR"
end

function G.Level() return firstNumber(try(fn("UnitLevel"), "player")) or 1 end

function G.MaxLevel()
	return firstNumber(try(fn("GetMaxPlayerLevel"))) or tonumber(rawget(_G, "MAX_PLAYER_LEVEL")) or 60
end

-- Points spent in each talent tree: { [tab] = points }. Old clients return
-- name, icon, points; newer ones id, name, description, icon, points.
function G.TalentPoints()
	local out = {}
	local num, info = fn("GetNumTalentTabs"), fn("GetTalentTabInfo")
	if not (num and info) then return out end
	for tab = 1, (firstNumber(try(num)) or 0) do
		local a, _, c, _, e = try(info, tab)
		out[tab] = tonumber(type(a) == "number" and e or c) or 0
	end
	return out
end

-- The talents you have, by the game's own numbers: { [node] = points }, or nil when it does not say.
-- Points you spent, not ranks the game gives for free.
function G.TalentRanks()
	local id = try(fn("C_ClassTalents.GetActiveConfigID"))
	if not id then
		local group = try(fn("C_SpecializationInfo.GetActiveSpecGroup"))
		id = group and try(fn("C_SpecializationInfo.GetCombatConfigIDForSpecGroup"), group)
	end
	local config = id and try(fn("C_Traits.GetConfigInfo"), id)
	local nodesOf, info = fn("C_Traits.GetTreeNodes"), fn("C_Traits.GetNodeInfo")
	if type(config) ~= "table" or type(config.treeIDs) ~= "table" or not (nodesOf and info) then return nil end
	local out, seen = {}, false
	for _, tree in ipairs(config.treeIDs) do
		for _, node in ipairs(try(nodesOf, tree) or {}) do
			local n = try(info, id, node)
			local rank = type(n) == "table" and n.ranksPurchased
			if type(rank) == "number" and not secret(rank) then
				seen = true
				if rank > 0 then out[node] = rank end
			end
		end
	end
	return seen and out or nil
end

-- ---------------------------------------------------------------- the game's combat log file
-- Whether it is being written; nil when the game does not say.
function G.Logging()
	local on = try(fn("LoggingCombat"))
	if type(on) == "boolean" then return on end
end

-- Start or stop writing Logs\\WoWCombatLog. Warcraft Logs needs the "advanced" lines (gear, talents, health).
function G.SetLogging(on)
	if on then
		local set = fn("C_CVar.SetCVar") or fn("SetCVar")
		try(set, "advancedCombatLogging", "1")
	end
	try(fn("LoggingCombat"), on)
	return G.Logging() == on
end

-- The most worn piece you have on, in percent; nil when nothing can wear out.
function G.Durability()
	local worst
	for slot = 1, 18 do
		local now, full = try(fn("GetInventoryItemDurability"), slot)
		if type(now) == "number" and type(full) == "number" and full > 0 then
			local p = math.floor(now * 100 / full)
			if not worst or p < worst then worst = p end
		end
	end
	return worst
end

function G.GroupSize() return firstNumber(try(fn("GetNumGroupMembers"))) or 0 end

function G.Ghost() return try(fn("UnitIsGhost"), "player") == true end

-- Your name. A name with a space in it ("Claire Paige") comes back from UnitName in two parts.
local myName
function G.MyName()
	local n, second = try(fn("UnitName"), "player")
	if not n then return myName or "?" end
	if type(second) == "string" and second ~= "" then n = n .. " " .. second end
	myName = n
	return n
end

-- ---------------------------------------------------------------- buffs on you
-- Your buffs by name, and by spell id as a second table.
function G.Auras()
	local out, ids, times = {}, {}, {} -- times: [name] = { ends = when, lasts = seconds }, for those that run out
	local byIndex = fn("C_UnitAuras.GetAuraDataByIndex")
	local unitBuff = fn("UnitBuff")
	for i = 1, 40 do
		local name, id, lasts, ends
		if byIndex then
			local a = try(byIndex, "player", i, "HELPFUL")
			if not a then break end
			name, id, lasts, ends = a.name, a.spellId, a.duration, a.expirationTime
		elseif unitBuff then
			local r = { try(unitBuff, "player", i) }
			name = r[1]
			if not name then break end
			id, lasts, ends = r[10], r[5], r[6]
		else
			break
		end
		if type(name) == "string" and not secret(name) then
			out[name] = true
			if type(ends) == "number" and not secret(ends) and type(lasts) == "number" and not secret(lasts) and lasts > 0 then
				times[name] = { ends = ends, lasts = lasts }
			end
		end
		if type(id) == "number" and not secret(id) then ids[id] = true end
	end
	return out, ids, times
end

-- The harmful effects on you of a kind that can be cured: { { name, type, left }, ... }. The game
-- marks diseases, poisons, curses and magic; whether it marks bleeds is up to the client.
function G.Debuffs()
	local out = {}
	local byIndex, unitDebuff = fn("C_UnitAuras.GetAuraDataByIndex"), fn("UnitDebuff")
	local now = try(fn("GetTime")) or 0
	for i = 1, 40 do
		local name, kind, ends
		if byIndex then
			local a = try(byIndex, "player", i, "HARMFUL")
			if not a then break end
			name, kind, ends = a.name, a.dispelName, a.expirationTime
		elseif unitDebuff then
			local r = { try(unitDebuff, "player", i) }
			name, kind, ends = r[1], r[4], r[6]
			if not name then break end
		else break end
		if type(name) == "string" and not secret(name) and type(kind) == "string" and not secret(kind) and kind ~= "" then
			local left = type(ends) == "number" and not secret(ends) and ends > 0 and ends - now or nil
			out[#out + 1] = { name = name, type = kind, left = left }
		end
	end
	return out
end

-- This character's skill in a profession, by its English name; nil when it does not have it or the game does not say.
function G.Skill(prof)
	local info = fn("GetProfessionInfo")
	if fn("GetProfessions") and info then
		local list = { try(fn("GetProfessions")) }
		for i = 1, 6 do
			if list[i] then
				local name, _, skill = try(info, list[i])
				if name == prof and type(skill) == "number" and not secret(skill) then return skill end
			end
		end
		return nil
	end
	for i = 1, tonumber((try(fn("GetNumSkillLines")))) or 0 do
		local name, _, _, rank = try(fn("GetSkillLineInfo"), i)
		if name == prof and type(rank) == "number" then return rank end
	end
	return nil
end

-- Whether the buffs on you can be read right now; the game may hide them in a fight.
function G.AurasReadable()
	local hidden = fn("C_Secrets.ShouldAurasBeSecret")
	return not (hidden and try(hidden))
end

-- The name of a spell just cast, or nil when the game hides which one it was.
function G.CastName(id)
	if type(id) ~= "number" or secret(id) then return nil end
	local name = try(fn("C_Spell.GetSpellName") or fn("GetSpellInfo"), id)
	return type(name) == "string" and not secret(name) and name or nil
end

-- ---------------------------------------------------------------- weapons
local function weaponInfo(slot, enchanted)
	local id = try(fn("GetInventoryItemID"), "player", slot)
	if not id then return nil end
	local subclass
	local instant = fn("C_Item.GetItemInfoInstant") or fn("GetItemInfoInstant")
	if instant then
		local _, _, _, _, _, classID, subclassID = try(instant, id)
		if classID == 2 then subclass = subclassID
		elseif classID ~= nil then return nil end -- a shield or an off-hand book: no weapon buff
	else
		local equipLoc = select(9, try(fn("GetItemInfo"), id))
		if equipLoc == "INVTYPE_SHIELD" or equipLoc == "INVTYPE_HOLDABLE" then return nil end
	end
	return { id = id, subclass = subclass, enchanted = enchanted and true or false }
end

-- Which hands have a temporary buff, as one number to compare: it runs out with no event.
function G.WeaponBuffs()
	local hasMain, _, _, _, hasOff = try(fn("GetWeaponEnchantInfo"))
	return (hasMain and 1 or 0) + (hasOff and 2 or 0)
end

function G.Weapons()
	local hasMain, _, _, _, hasOff = try(fn("GetWeaponEnchantInfo"))
	return { [16] = weaponInfo(16, hasMain), [17] = weaponInfo(17, hasOff) }
end

-- ---------------------------------------------------------------- spells
local book
function G.ForgetSpellbook() book = nil end

local function scanBook()
	local out = {}
	-- modern spellbook
	local lines, lineInfo, itemName = fn("C_SpellBook.GetNumSpellBookSkillLines"), fn("C_SpellBook.GetSpellBookSkillLineInfo"), fn("C_SpellBook.GetSpellBookItemName")
	if lines and lineInfo and itemName then
		for l = 1, (firstNumber(try(lines)) or 0) do
			local info = try(lineInfo, l)
			if type(info) == "table" then
				local first, n = info.itemIndexOffset or 0, info.numSpellBookItems or 0
				for i = first + 1, first + n do
					local name = try(itemName, i, 0) -- Enum.SpellBookSpellBank.Player
					if type(name) == "string" then out[name] = true end
				end
			end
		end
	end
	-- old spellbook
	local tabs, tabInfo = fn("GetNumSpellTabs"), fn("GetSpellTabInfo")
	local oldName = fn("GetSpellBookItemName") or fn("GetSpellName")
	if tabs and tabInfo and oldName then
		for t = 1, (firstNumber(try(tabs)) or 0) do
			local _, _, offset, n = try(tabInfo, t)
			for i = (offset or 0) + 1, (offset or 0) + (n or 0) do
				local name = try(oldName, i, "spell")
				if type(name) == "string" then out[name] = true end
			end
		end
	end
	return out
end

function G.Known(name, id)
	if id then
		if try(fn("IsPlayerSpell"), id) then return true end
		if try(fn("IsSpellKnown"), id) then return true end
		local cs = fn("C_SpellBook.IsSpellKnown")
		if cs and try(cs, id) then return true end
	end
	if name then
		book = book or scanBook()
		if book[name] then return true end
	end
	return false
end

function G.SpellIcon(name, id)
	local tex = fn("C_Spell.GetSpellTexture")
	local v = tex and (try(tex, id or name) or (name and try(tex, name)))
	if v then return v end
	tex = fn("GetSpellTexture")
	return tex and (try(tex, id or name) or (name and try(tex, name))) or nil
end

-- ---------------------------------------------------------------- tracking
function G.Tracking()
	local out = {}
	local num, info = fn("C_Minimap.GetNumTrackingTypes"), fn("C_Minimap.GetTrackingInfo")
	if not (num and info) then num, info = fn("GetNumTrackingTypes"), fn("GetTrackingInfo") end
	if num and info then
		for i = 1, (firstNumber(try(num)) or 0) do
			local a, _, active = try(info, i)
			if type(a) == "table" then
				if not secret(a.active) and not secret(a.name) and a.active and a.name then out[a.name] = true end
			elseif a and active then
				out[a] = true
			end
		end
	end
	-- the original game showed one tracking icon on the minimap: match it to the spell's icon
	local current = try(fn("GetTrackingTexture"))
	if current then
		for _, o in ipairs(ns.Data.Group("tracking").options) do
			local icon = G.SpellIcon(o.spell, o.id)
			if icon and (icon == current or tostring(icon):lower() == tostring(current):lower()) then out[o.spell] = true end
		end
	end
	return out
end

-- ---------------------------------------------------------------- items
local function itemInfo(id)
	return try(fn("C_Item.GetItemInfo") or fn("GetItemInfo"), id)
end

function G.ItemName(id)
	local name = itemInfo(id)
	return name
end

-- Each unknown item is asked for once a session. Asking again on every look, with every answer
-- (even "no such item") causing another look, kept the add-on working flat out for nothing.
local levels, asked, waiting, dead = {}, {}, {}, {}
local function ask(id)
	if asked[id] then return end
	asked[id], waiting[id] = true, true
	local req = fn("C_Item.RequestLoadItemDataByID")
	if req then try(req, id) end
end

-- The game answered about an item. True when it is one we asked for and now know.
function G.ItemArrived(id, ok)
	if not id or not waiting[id] then return false end
	waiting[id] = nil
	if ok == false then dead[id] = true; return false end
	return true
end

function G.ItemLevel(id)
	if levels[id] then return levels[id] end
	if dead[id] then return nil end
	local name, _, _, _, minLevel = itemInfo(id)
	if name then
		levels[id] = tonumber(minLevel)
		return levels[id]
	end
	ask(id)
	return nil
end

function G.ItemSpell(id)
	local name = try(fn("C_Item.GetItemSpell") or fn("GetItemSpell"), id)
	return name
end

-- The text of an item's tooltip, from the game's tooltip data (newer clients) or a hidden tooltip.
local scanTip
local function tooltipText(id)
	local byId = fn("C_TooltipInfo.GetItemByID")
	if byId then
		local data = try(byId, id)
		if type(data) == "table" and type(data.lines) == "table" then
			local out = {}
			for _, l in ipairs(data.lines) do
				if type(l.leftText) == "string" and not secret(l.leftText) then out[#out + 1] = l.leftText end
			end
			return table.concat(out, "\n")
		end
	end
	local create = fn("CreateFrame")
	if not create then return nil end
	if not scanTip then
		scanTip = try(create, "GameTooltip", "WoWCRMBuffsScanTip", nil, "GameTooltipTemplate")
		if not scanTip then return nil end
		pcall(scanTip.SetOwner, scanTip, rawget(_G, "WorldFrame") or rawget(_G, "UIParent"), "ANCHOR_NONE")
	end
	pcall(scanTip.ClearLines, scanTip)
	if not pcall(scanTip.SetItemByID, scanTip, id) then return nil end
	local out = {}
	for i = 1, (firstNumber(try(scanTip.NumLines, scanTip)) or 0) do
		local fs = rawget(_G, "WoWCRMBuffsScanTipTextLeft" .. i)
		local t = fs and try(fs.GetText, fs)
		if type(t) == "string" then out[#out + 1] = t end
	end
	return table.concat(out, "\n")
end
G.TooltipText = tooltipText

-- Well Fed foods in your bags that the catalog may not know, read from their tooltips:
-- { { item, name, level, stats, source }, ... }. Each item is read once per session.
local foodCache = {}
function G.BagFoods()
	local out, seen = {}, {}
	local slots = fn("C_Container.GetContainerNumSlots") or fn("GetContainerNumSlots")
	local itemId = fn("C_Container.GetContainerItemID") or fn("GetContainerItemID")
	if not (slots and itemId) then return out end
	for bag = 0, 4 do
		for slot = 1, (firstNumber(try(slots, bag)) or 0) do
			local id = firstNumber(try(itemId, bag, slot))
			if id and not seen[id] then
				seen[id] = true
				local f = foodCache[id]
				if f == nil then
					local text = tooltipText(id)
					local stats = text and ns.Spec.ParseWellFed(text)
					if stats then
						f = { item = id, name = G.ItemName(id) or ("item " .. id), level = G.ItemLevel(id) or 1, stats = stats,
							source = ns.Data.COOK, fromBags = true }
					end
					-- not known yet (item data still loading): try again next time
					if dead[id] or (text and G.ItemName(id)) then foodCache[id] = f or false else ask(id) end
				end
				if f then out[#out + 1] = f end
			end
		end
	end
	return out
end

-- What an item sells for on the auction house, from TradeSkillMaster or Auctionator, in copper.
local prices = {}
function G.Price(id)
	local now = try(fn("GetTime")) or 0
	local hit = prices[id]
	if hit and now - hit.at < 300 then return hit.v end
	local v = firstNumber(try(fn("TSM_API.GetCustomPriceValue"), "dbmarket", "i:" .. id))
		or firstNumber(try(fn("Auctionator.API.v1.GetAuctionPriceByItemID"), "WoWCRMBuffs", id))
	if v and v <= 0 then v = nil end
	prices[id] = { at = now, v = v }
	return v
end

function G.Money(copper)
	if not copper then return nil end
	copper = math.floor(copper + 0.5)
	local g, s = math.floor(copper / 10000), math.floor(copper % 10000 / 100)
	if g > 0 then return g .. "g" .. ((s > 0 and g < 10) and (" " .. s .. "s") or "") end
	return s > 0 and (s .. "s") or (copper .. "c")
end

function G.ItemIcon(id)
	return try(fn("C_Item.GetItemIconByID") or fn("GetItemIcon"), id)
end

local function count(id, bank)
	return firstNumber(try(fn("C_Item.GetItemCount") or fn("GetItemCount"), id, bank)) or 0
end

-- Seconds until an item can be used again; 0 when it can, or when the game does not say.
function G.CooldownLeft(id)
	local start, length = try(fn("C_Container.GetItemCooldown") or fn("C_Item.GetItemCooldown") or fn("GetItemCooldown"), id)
	start, length = tonumber(start), tonumber(length)
	if not start or not length or length <= 2 then return 0 end -- 2: the pause after any spell
	return math.max(0, start + length - (firstNumber(try(fn("GetTime"))) or 0))
end

function G.BagCount(id) return count(id, false) end

-- What the game knows about your bank right now (zero unless it has seen it this session).
function G.BankCount(id) return math.max(0, count(id, true) - count(id, false)) end

-- ---------------------------------------------------------------- places
function G.Resting() return try(fn("IsResting")) and true or false end

function G.RestedXP()
	local xp, max = firstNumber(try(fn("GetXPExhaustion"))), firstNumber(try(fn("UnitXPMax"), "player"))
	return xp or 0, max or 0
end

function G.InCombat() return try(fn("InCombatLockdown")) and true or false end
