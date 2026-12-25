-- The Restock tab: what this character keeps in stock, its jobs, and everyone else's.
local _, ns = ...
local U, DB, UI, W, R = ns.Util, ns.DB, ns.UI, ns.Warband, ns.Restock
local K = UI.kit

local function money(id)
	local v, from = ns.Price.GetByID(id)
	if v > 0 and from ~= "vendor" then return U.FormatMoney(v) end
end
local function named(o) return ns.BuffTool.Buffs.OptionName(o) end
local function priced(o) local m = money(o.item); return named(o) .. (m and (", about " .. m) or "") end

local WORD = { mail = "Mail", craft = "Craft", gather = "Farm", vendor = "Buy from a vendor", get = "Farm or buy", buy = "Buy" }
local COLOR = { mail = "40ff40", craft = "ffd100", gather = "80c0ff", vendor = "cccccc", get = "ff9f40", buy = "ff9f40" }

UI.AddTab("Restock", function(p, tab)
	local sel, jobSel, look
	K.At(K.Label(p, "Kept in stock on this character"), p, 2, -2)
	local on = K.At(K.Check(p, "Restock this character"), p, 212, 2)
	local wants = K.At(K.List(p, 380, 176, function(row) tab.Select(row.id) end), p, 0, -20)
	local detail = K.At(K.Label(p, "", "GameFontHighlightSmall", 374), p, 4, -202)
	local choice = K.At(K.Cycle(p, R.CHOICES, 80), p, 0, -262)
	K.At(K.Label(p, "Keep", "GameFontHighlightSmall"), p, 90, -267)
	local qty = K.At(K.Edit(p, 40), p, 126, -263)

	K.At(K.Label(p, "Jobs for this character"), p, 394, -2)
	local mine = K.At(K.List(p, 382, 176, function(j) jobSel = j.id; tab.Draw() end), p, 392, -20)
	local about = K.At(K.Label(p, "", "GameFontHighlightSmall", 376), p, 396, -202)
	K.At(K.Label(p, "Jobs for your other characters"), p, 2, -296)
	local others = K.At(K.List(p, 774, 124, function() end), p, 0, -314)

	local function row() for _, r in ipairs(look and look.rows or {}) do if r.id == sel then return r end end end
	local function currentJob() for _, j in ipairs(look and look.jobs or {}) do if j.id == jobSel then return j end end end

	K.At(K.Button(p, "Save", 60, function()
		local r = row()
		if not r then UI.Msg("Pick a line above first.", true) return end
		local n = tonumber(qty:GetText())
		if not n or n < 0 then UI.Msg("Type how many to keep.", true) return end
		W.Prefs()[r.id] = { choice = choice.value, qty = math.min(200, math.floor(n)) }
		ns.Changed(true)
		tab.Refresh()
		UI.Msg("Saved.")
	end), p, 176, -262)
	on:SetScript("OnClick", function(self)
		W.Prefs().off = not self:GetChecked() or nil
		ns.Changed(true)
		tab.Refresh()
	end)
	local mail = K.At(K.Button(p, "Fill letter", 100, function()
		local j = currentJob()
		if not j or j.kind ~= "mail" then UI.Msg("Pick a Mail job first.", true) return end
		local ok, text = W.FillLetter(j.dest)
		UI.Msg(text, not ok)
	end), p, 392, -262)
	local open = K.At(K.Button(p, "Open recipe", 100, function()
		local j = currentJob()
		if not j or not j.recipe then return end
		local T = rawget(_G, "C_TradeSkillUI")
		local ok = T and T.OpenRecipe and pcall(T.OpenRecipe, j.recipe)
		UI.Msg(ok and "If the recipe did not open, open your " .. j.prof .. " window first." or "Open your " .. j.prof .. " window.", not ok)
	end), p, 496, -262)

	local function who(g) local c = look.chars[g]; return c and c.name or "?" end
	local function jobText(j)
		local text = ("|cff%s%s|r %d x %s"):format(COLOR[j.kind], WORD[j.kind], j.qty, W.ItemName(j.item))
		if j.dest ~= j.who then text = text .. (j.kind == "mail" and " to " or " for ") .. who(j.dest) end
		local c, right = look.chars[j.who], ""
		if j.kind == "mail" then
			right = (c.bags[j.item] or 0) >= j.qty and "in bags" or ((c.bank[j.item] or 0) > 0 and "in the bank") or ((c.mail[j.item] or 0) > 0 and "in the mailbox") or ""
		elseif j.kind == "craft" then right = j.ready and "|cff40ff40mats ready|r" or "needs mats"
		elseif j.kind == "gather" then right = j.prof
		elseif j.kind == "buy" or j.kind == "get" then right = money(j.item) and (money(j.item) .. " each") or "" end
		return text, right
	end

	function tab.Select(id)
		sel = id
		local r = row()
		if r then choice:Set(r.choice); K.SetEdit(qty, tostring(r.qty)) end
		tab.Draw()
	end

	function tab.Draw()
		if not look then return end
		on:SetChecked(not W.Prefs().off)
		local me = look.chars[look.me]
		wants:Set(look.rows, function(r)
			if not r.pick then return "|cff888888" .. r.label .. (r.instead and (" - " .. r.instead .. " instead") or r.learn and (" - nobody can make " .. r.learn .. " yet") or r.questing and " - not for questing" or " - off") .. "|r", "" end
			local have = me and me.stock[r.pick.item] or 0
			return ("%s: %s%s"):format(r.label, r.pick.name, r.pick == r.budget and " |cff88dd88(cheaper)|r" or ""),
				("|cff%s%d / %d|r"):format(have <= r.qty / 2 and "ff6040" or "40ff40", have, r.qty)
		end, sel)
		local r = row()
		detail:SetText(r and (("|cffffd100Best:|r %s\n|cffffd100One tier below:|r %s\n|cff888888auto takes the best if your characters have or can make it, else the cheaper one.|r"):format(
			priced(r.best), r.budget and priced(r.budget) or "nothing at your level"))
			or (#look.rows == 0 and "Nothing to stock yet: no consumable suits this character." or "Pick a line to see its choices and set how many to keep.\nA job is made when you are down to half."))

		local jobs = W.JobsFor(look.me, look.jobs)
		mine:Set(jobs, jobText, jobSel)
		local rest = {}
		for _, j in ipairs(look.jobs) do if j.who ~= look.me then rest[#rest + 1] = j end end
		table.sort(rest, function(a, b) if a.who ~= b.who then return who(a.who) < who(b.who) end return a.id < b.id end)
		others:Set(rest, function(j) local l, right = jobText(j); return "|cffffff00" .. who(j.who) .. "|r  " .. l, right end)

		local j = currentJob()
		if j and j.who ~= look.me then j = nil end
		local L = {}
		if j then
			for _, m in ipairs(j.mats or {}) do
				L[#L + 1] = ("%s%d / %d %s|r"):format(m.have >= m.need and "|cff40ff40" or "|cffff9f40", m.have, m.need, W.ItemName(m.id))
			end
			if #L > 0 then L = { table.concat(L, ", ") } end
			if j.kind == "mail" then L[#L + 1] = "At a mailbox, Fill letter attaches everything they are waiting for." end
			if j.note then L[#L + 1] = j.note end
		elseif #jobs == 0 then
			L[1] = rawget(_G, "MastercraftDB") and "Nothing to do." or "This needs the Mastercraft add-on: it records what your characters hold and can make."
		else
			L[1] = "Pick a job to see its materials."
		end
		about:SetText(table.concat(L, "\n"))
		if j and j.kind == "mail" then mail:Enable() else mail:Disable() end
		if j and j.recipe then open:Enable() else open:Disable() end
	end

	function tab.Refresh()
		look = W.Look()
		tab.Draw()
	end
end)

-- After bags or mail changed: only while the tab can be seen.
function UI.RefreshRestock()
	local tab = UI.tabs.Restock
	if tab.panel and tab.panel:IsVisible() then tab.Refresh() end
end
