-- What restocking needs from the game: a record of what each of your characters can do, what this
-- character should carry, and filling a letter with what another one is waiting for.
--
-- All your characters share one saved file. Each writes its own record when it logs in, when its
-- professions change and when it logs out. Mastercraft's scans supply recipe details and what
-- everyone holds, and stand in for characters this add-on has not seen yet.
local _, ns = ...
local U, DB, Price, R = ns.Util, ns.DB, ns.Price, ns.Restock
local W = {}
ns.Warband = W

local function G(path)
	local t = _G
	for part in path:gmatch("[^%.]+") do
		if type(t) ~= "table" then return nil end
		t = rawget(t, part)
	end
	return t
end
local function try(f, ...)
	if type(f) ~= "function" then return nil end
	return (function(ok, ...) if ok then return ... end end)(pcall(f, ...))
end

-- Only the first thing a game call returns. tonumber(f()) passes on the rest too, and takes a
-- second one as a number base: TradeSkillMaster returns nil and a message, which is an error.
local function firstNumber(v) return tonumber(v) end

function W.Book() return R.Book(DB.db) end
function W.Me() return try(G("UnitGUID"), "player") end
local function mastercraft() local m = rawget(_G, "MastercraftDB"); return type(m) == "table" and m or {} end
local function part(t, k) return type(t) == "table" and type(t[k]) == "table" and t[k] or {} end

-- ---------------------------------------------------------------- this character's record

local function readSkills()
	local out, found = {}, false
	if G("GetProfessions") then
		local list = { pcall(GetProfessions) }
		for i = 2, 7 do
			local name, _, skill = nil, nil, nil
			if list[1] and list[i] then name, _, skill = try(G("GetProfessionInfo"), list[i]) end
			if type(name) == "string" then out[name], found = U.Plain(skill) or 0, true end
		end
	elseif G("GetNumSkillLines") then
		local inside = false
		for i = 1, firstNumber(try(GetNumSkillLines)) or 0 do
			local name, header, _, rank = try(G("GetSkillLineInfo"), i)
			if header then inside = name == rawget(_G, "TRADE_SKILLS") or name == rawget(_G, "SECONDARY_SKILLS")
			elseif inside and type(name) == "string" then out[name], found = U.Plain(rank) or 0, true end
		end
	end
	return found and out or nil -- nothing at all means the game is not ready, not "no professions"
end

function W.Record()
	local me = W.Me()
	if not me or not ns.ready then return end
	local chars = W.Book().chars
	local c = chars[me] or { learned = {} }
	chars[me] = c
	c.name = ns.MyName()
	c.level = U.Plain(try(G("UnitLevel"), "player")) or c.level
	c.class = select(2, try(G("UnitClass"), "player")) or c.class
	c.faction = try(G("UnitFactionGroup"), "player") or c.faction
	c.skills = readSkills() or c.skills
	c.seen = U.Now()
	return c
end

-- With your own profession window open: which recipes are learned, by id only.
local function recordRecipes()
	local T = G("C_TradeSkillUI")
	if not T or not T.GetAllRecipeIDs or not T.GetRecipeInfo then return end
	if try(T.IsTradeSkillLinked) or try(T.IsTradeSkillGuild) or try(T.IsNPCCrafting) then return end
	local c = W.Record()
	if not c then return end
	for _, id in ipairs(try(T.GetAllRecipeIDs) or {}) do
		local info = try(T.GetRecipeInfo, id)
		if type(info) == "table" then c.learned[id] = info.learned and true or nil end
	end
end

-- ---------------------------------------------------------------- everyone

local GATHER_CLASS = { [6] = "Skinning", [7] = "Mining", [9] = "Herbalism", [12] = "Enchanting" }

-- Who gathers a material and the skill it takes.
function W.Gather(id)
	local BT = ns.BuffTool
	local mat = BT and BT.Data and BT.Data.MATS[id]
	local note = mat and mat.note or ""
	local skill = R.GATHER_SKILL[id]
	if note:find("Herbalism", 1, true) then return "Herbalism", skill end
	if note:find("^Mined") then return "Mining", skill end
	if note:find("fishing", 1, true) then return "Fishing", skill end
	if note:find("disenchanting", 1, true) then return "Enchanting", skill end
	if note ~= "" then return nil end
	local _, _, _, _, _, class, sub = try(G("C_Item.GetItemInfoInstant") or G("GetItemInfoInstant"), id)
	if class ~= 7 then return nil end
	if sub == 8 then return W.ItemName(id):find("^Raw ") and "Fishing" or nil end
	return GATHER_CLASS[sub], skill
end

function W.IsVendor(id)
	local BT = ns.BuffTool
	local mat = BT and BT.Data and BT.Data.MATS[id]
	return (mat and mat.note:find("^Sold by") ~= nil) or Price.IsVendorItem(id)
end

local names
function W.ItemName(id)
	local BT = ns.BuffTool
	if not names then
		names = {}
		if BT and BT.Data then
			for _, g in ipairs(BT.Data.GROUPS) do for _, o in ipairs(g.options) do if o.item then names[o.item] = o.name end end end
			for k, m in pairs(BT.Data.MATS) do names[k] = m.name end
		end
	end
	return names[id] or Price.ItemName(id)
end

-- Every recipe in Mastercraft's scans by what it makes, and who has learned which. Reading them
-- all takes a moment, so it is kept until a profession window closes.
local recipes, mcLearned
local function readRecipes()
	if recipes then return end
	recipes, mcLearned = {}, {}
	local seen = {}
	for guid, profs in pairs(part(mastercraft(), "recipes")) do
		mcLearned[guid] = {}
		for prof, p in pairs(type(profs) == "table" and profs or {}) do
			for _, rec in ipairs(part(p, "list")) do
				local out = tonumber(rec.output)
				if out and rec.id then
					if rec.learned then mcLearned[guid][rec.id] = true end
					if not seen[rec.id] and not tostring(rec.name):find("^Transmute") then
						seen[rec.id] = true
						local mats = {}
						for _, m in ipairs(part(rec, "reagents")) do
							local id, n = tonumber(m.itemID), tonumber(m.qty)
							if id and n then mats[#mats + 1] = { id, n } end
						end
						recipes[out] = recipes[out] or {}
						table.insert(recipes[out], { id = rec.id, prof = prof, qty = tonumber(rec.outputQty) or 1, reagents = mats })
					end
				end
			end
		end
	end
	for _, list in pairs(recipes) do table.sort(list, function(a, b) return tostring(a.id) < tostring(b.id) end) end
end
function W.ForgetRecipes() recipes = nil end

-- Everyone on this side, from their own records and from Mastercraft.
function W.Characters()
	readRecipes()
	local mc, book, me = mastercraft(), W.Book(), W.Me()
	local out, faction = {}, try(G("UnitFactionGroup"), "player")
	-- the server's number in the character's id: the realm's name is sometimes saved blank
	local function server(guid) return tostring(guid):match("^Player%-(%d+)%-") end
	local function add(guid)
		if out[guid] ~= nil then return end
		local own, m = book.chars[guid], part(mc, "chars")[guid]
		m = type(m) == "table" and m or nil
		local side = own and own.faction or m and m.faction
		if guid ~= me then
			if faction and side and side ~= faction then return end
			if server(guid) ~= server(me) then return end -- no mail between servers
		end
		local name = own and own.name
		if not name and m and type(m.name) == "string" then
			name = m.name .. ((type(m.surname) == "string" and m.surname ~= "") and (" " .. m.surname) or "")
		end
		if not name then return end
		local skills = own and own.skills
		if not skills then
			skills = {}
			for _, p in pairs(part(m, "professions")) do if p.name then skills[p.name] = tonumber(p.skill) or 0 end end
		end
		local learned = {}
		for id in pairs(mcLearned[guid] or {}) do learned[id] = true end
		for id in pairs(own and own.learned or {}) do learned[id] = true end
		local inv, stock = part(part(mc, "inv"), guid), {}
		for _, place in ipairs({ "bags", "bank", "mail" }) do
			for id, n in pairs(part(inv, place)) do
				if type(id) == "number" then stock[id] = (stock[id] or 0) + (tonumber(n) or 0) end
			end
		end
		out[guid] = { name = name, skills = skills, learned = learned, stock = stock,
			bags = part(inv, "bags"), bank = part(inv, "bank"), mail = part(inv, "mail") }
	end
	for guid in pairs(book.chars) do add(guid) end
	for guid in pairs(part(mc, "chars")) do add(guid) end
	return out
end

-- ---------------------------------------------------------------- what this character should carry

local function defaultQty(g) return g.qty or (g.optional and 5 or 10) end

function W.Prefs()
	local book, me = W.Book(), W.Me()
	book.prefs[me] = book.prefs[me] or {}
	return book.prefs[me]
end

-- One row per kind of consumable that suits this character: { id, label, best, budget, choice, qty, pick }.
-- Saves what to hold, so your other characters can see it.
function W.UpdateTargets(chars)
	local me = W.Me()
	local BT = ns.BuffTool
	local rows, book = {}, W.Book()
	if not me or not BT or not ns.BuffState then return rows end
	local state = ns.BuffState()
	if not state then return rows end
	chars = chars or W.Characters()
	local function canMake(id)
		for _, c in pairs(chars) do
			for _, rec in ipairs(recipes[id] or {}) do if c.learned[rec.id] then return true end end
		end
		return false
	end
	local function canGet(id)
		for _, c in pairs(chars) do if (c.stock[id] or 0) > 0 then return true end end
		return canMake(id)
	end
	local prefs, byKey = W.Prefs(), {}
	for _, g in ipairs(BT.Data.GROUPS) do
		if g.kind ~= "tracking" and not (state.muted and state.muted[g.key]) then
			local best, budget = BT.Buffs.Picks(g, state)
			if budget and not budget.item then budget = nil end
			local how = best and best.item and BT.Data.HOW[best.item]
			-- spells need no stock, and a rogue makes their own poisons
			if best and best.item and not (how and how.prof == "Poisons") then
				local p = prefs[g.key] or {}
				local row = { id = g.key, label = g.label, group = g, best = best, budget = budget,
					choice = p.choice or "auto", qty = p.qty or defaultQty(g) }
				row.pick = not prefs.off and row.qty > 0 and R.Choose(row.choice, best, budget, canGet) or nil
				-- while questing, only extras your characters have or can make; anything you set yourself stays
				if row.pick and state.goal == "quest" and g.optional and not prefs[g.key] and not canGet(row.pick.item) then
					row.pick, row.questing = nil, true
				end
				rows[#rows + 1] = row
				byKey[g.key] = row
			end
		end
	end
	-- something against disease and poison; not ordered while nobody of yours can make a useful one
	for _, c in ipairs(BT.Data.CURES) do
		if c.nag and not (state.muted and state.muted[c.key]) then
			local best, budget = BT.Buffs.CureStock(c, state, canMake)
			if best then
				local p = prefs[c.key] or {}
				local row = { id = c.key, label = c.label, group = c, best = best, budget = budget, choice = p.choice or "auto", qty = p.qty or 5 }
				row.pick = not prefs.off and row.qty > 0 and R.Choose(row.choice, best, budget, canMake) or nil
				if row.pick and not prefs[c.key] and not canMake(row.pick.item) then row.pick, row.learn = nil, best.name end
				rows[#rows + 1] = row
				byKey[c.key] = row
			end
		end
	end
	-- of two that do not combine (a Strength elixir and scroll), only the stronger is stocked
	for _, row in ipairs(rows) do
		for _, key in ipairs(BT.Buffs.Conflicts(row.group, row.pick)) do
			local other = byKey[key]
			if other and row.pick and other.pick then
				local lose = BT.Buffs.Value(other.pick, other.group, state) > BT.Buffs.Value(row.pick, row.group, state) and row or other
				lose.pick, lose.instead = nil, (lose == row and other or row).label
			end
		end
	end
	local want = {}
	for _, row in ipairs(rows) do
		if row.pick then
			local id = row.pick.item
			want[id] = { qty = (want[id] and want[id].qty or 0) + row.qty }
		end
	end
	book.targets[me] = want
	return rows
end

-- Everything the Restock tab shows: this character's rows, and everyone's jobs.
function W.Look()
	W.Record()
	local chars = W.Characters()
	local rows = W.UpdateTargets(chars)
	local BT = ns.BuffTool
	local jobs = R.Plan({
		chars = chars, targets = W.Book().targets, recipes = recipes, gather = W.Gather, vendor = W.IsVendor,
		profOf = function(id) local h = BT and BT.Data.HOW[id]; return h and h.prof or recipes[id] and recipes[id][1].prof end,
	})
	W.last = { rows = rows, jobs = jobs, chars = chars, me = W.Me() }
	return W.last
end

-- ---------------------------------------------------------------- filling a letter

local function bagStacks(id)
	local out = {}
	local slots = G("C_Container.GetContainerNumSlots") or G("GetContainerNumSlots")
	local info = G("C_Container.GetContainerItemInfo")
	for bag = 0, 4 do
		for slot = 1, firstNumber(try(slots, bag)) or 0 do
			local i = try(info, bag, slot)
			if type(i) == "table" and i.itemID == id and not i.isLocked and not i.isBound then
				out[#out + 1] = { bag = bag, slot = slot, n = i.stackCount or 1 }
			end
		end
	end
	return out
end

-- Puts everything this character owes dest into a letter. You check it and press Send.
function W.FillLetter(dest)
	if not ns.Mail.open or not MailFrame or not MailFrame:IsShown() then return false, "Open a mailbox first." end
	if InCombatLockdown() then return false, "Not in combat." end
	if not (SendMailNameEditBox and SendMailSubjectEditBox) then return false, "This client's mail window was not recognised." end
	local pickup, attach = G("C_Container.PickupContainerItem") or G("PickupContainerItem"), G("ClickSendMailItemButton")
	if not pickup or not attach then return false, "This client does not let add-ons attach items. Attach them yourself." end
	local look = W.Look()
	local to = look.chars[dest]
	if not to then return false, "That character is not known." end
	if MailFrameTab_OnClick then pcall(MailFrameTab_OnClick, nil, 2) end
	-- start from an empty letter, or what is attached now would go along
	local used = 0
	local max = rawget(_G, "ATTACHMENTS_MAX_SEND") or 12
	for i = 1, max do if try(G("GetSendMailItem"), i) then return false, "Take out what is attached to the letter first." end end
	local parts, short = {}, {}
	for _, j in ipairs(look.jobs) do
		if j.who == look.me and j.kind == "mail" and j.dest == dest then
			local picks, n = R.PickStacks(bagStacks(j.item), j.qty)
			local sent = 0
			for _, s in ipairs(picks) do
				if used < max then
					if G("ClearCursor") then ClearCursor() end
					pickup(s.bag, s.slot)
					attach()
					used, sent = used + 1, sent + s.n
				end
			end
			if G("ClearCursor") then ClearCursor() end
			if sent > 0 then parts[#parts + 1] = sent .. " x " .. W.ItemName(j.item) end
			if sent < j.qty then short[#short + 1] = (j.qty - math.min(n, sent)) .. " x " .. W.ItemName(j.item) end
		end
	end
	if used == 0 then return false, "Nothing for " .. to.name .. " is in your bags. Fetch it from your bank or mailbox first." end
	SendMailNameEditBox:SetText(to.name)
	SendMailSubjectEditBox:SetText(U.Shorten("Restock: " .. table.concat(parts, ", "), 60))
	return true, ("Letter to %s: %s. Check it and press Send.%s"):format(to.name, table.concat(parts, ", "),
		#short > 0 and (" Not in your bags: " .. table.concat(short, ", ") .. ".") or "")
end

-- ---------------------------------------------------------------- when to look

function W.JobsFor(guid, jobs)
	local out = {}
	for _, j in ipairs(jobs) do if j.who == guid then out[#out + 1] = j end end
	return out
end

local function enabled() return ns.ready and DB.settings.restock and W.Me() ~= nil end
local function after(s, f) if C_Timer and C_Timer.After then C_Timer.After(s, f) else f() end end
local function redraw() if ns.UI and ns.UI.RefreshRestock then ns.UI.RefreshRestock() end end

ns.On("PLAYER_LOGIN", function()
	-- a few seconds later: talents, professions and Mastercraft's data are in by then
	after(8, function()
		if not enabled() then return end
		ns.Guard("restock", function()
			local look = W.Look()
			local n = { mail = 0, craft = 0, gather = 0 }
			for _, j in ipairs(W.JobsFor(look.me, look.jobs)) do if n[j.kind] then n[j.kind] = n[j.kind] + 1 end end
			if n.mail + n.craft + n.gather > 0 then
				ns.Print(("restock orders for this character: %d to mail, %d to craft, %d to gather. |cffffff00/crm restock|r shows them."):format(n.mail, n.craft, n.gather))
			end
			redraw()
		end)
	end)
end)
ns.On("PLAYER_LOGOUT", function() if enabled() then W.Record() end end)
ns.On("SKILL_LINES_CHANGED", function() if enabled() then W.Record() end end)
ns.On("NEW_RECIPE_LEARNED", function(id)
	if not enabled() or type(id) ~= "number" then return end
	local c = W.Record()
	if c then c.learned[id] = true end
end)
-- the window sends this many times while it fills; read it once it has settled
local reading = false
ns.On("TRADE_SKILL_LIST_UPDATE", function()
	if reading or not enabled() then return end
	reading = true
	after(1, function() reading = false; ns.Guard("restock", recordRecipes) end)
end)
ns.On("TRADE_SKILL_CLOSE", function() W.ForgetRecipes(); after(1, redraw) end)

local waiting = false
local function soon()
	if waiting or not enabled() then return end
	waiting = true
	after(1, function() waiting = false; ns.Guard("restock", redraw) end)
end
for _, e in ipairs({ "BAG_UPDATE_DELAYED", "MAIL_SHOW", "MAIL_CLOSED" }) do ns.On(e, soon) end

-- Letters to your own characters go in a short log.
local sending
if type(rawget(_G, "SendMail")) == "function" then
	hooksecurefunc("SendMail", function(recipient)
		sending = nil
		if not enabled() or type(recipient) ~= "string" or (issecretvalue and issecretvalue(recipient)) then return end
		local own
		for _, c in pairs(W.Book().chars) do if c.name and c.name:lower() == recipient:lower() then own = c.name end end
		if not own and W.last then
			for _, c in pairs(W.last.chars) do if c.name:lower() == recipient:lower() then own = c.name end end
		end
		if not own then return end
		local items = {}
		for i = 1, rawget(_G, "ATTACHMENTS_MAX_SEND") or 12 do
			local name, _, _, n = try(G("GetSendMailItem"), i)
			if name then items[#items + 1] = (tonumber(n) or 1) .. " x " .. name end
		end
		if #items > 0 then sending = { t = U.Now(), from = ns.MyName(), to = own, items = table.concat(items, ", ") } end
	end)
end
ns.On("MAIL_SEND_SUCCESS", function()
	if sending then R.Log(W.Book(), sending) end
	sending = nil
	soon()
end)
ns.On("MAIL_FAILED", function() sending = nil end)

-- /crm restock [on | off | forget Name]
function W.Slash(rest)
	local cmd, name = rest:match("^(%S*)%s*(.-)$")
	cmd = cmd:lower()
	if cmd == "on" or cmd == "off" then
		DB.settings.restock = cmd == "on"
		ns.Print("restock orders " .. cmd .. ".")
	elseif cmd == "forget" then
		local book = W.Book()
		for guid, c in pairs(book.chars) do
			if c.name and c.name:lower() == name:lower() then
				book.chars[guid], book.targets[guid], book.prefs[guid] = nil, nil, nil
				ns.Print(c.name .. " forgotten.")
				return
			end
		end
		ns.Print("no character called \"" .. name .. "\" is recorded.")
	else
		ns.UI.Show("Restock")
	end
end
