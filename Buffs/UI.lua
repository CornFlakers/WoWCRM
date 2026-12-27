-- Bundled from WoW Utils by tools/sync_buffs.py. Edit WoW Utils, then sync; changes made here are overwritten.
-- On screen: the reminder strip (missing buffs, in your face, clickable where the game allows)
-- and the WoW CRM's buff reminders window (/crm buffs) with every buff, the shopping list and settings.
--
-- The reminder buttons are the game's secure action buttons: the game itself uses the item or
-- casts the spell when you click one. This add-on never uses anything for you. Secure buttons
-- cannot be changed during combat, so the strip hides when combat starts and comes back after.
local _, crm = ...
local ns = crm.BuffTool or { crm = crm }
crm.BuffTool = ns
local B, G, Stock, D, H = ns.Buffs, ns.Game, ns.Stock, ns.Data, ns.Howto
local UI = {}
ns.UI = UI

local MAX_ROWS = 8
local ROW_H = 40
local MAX_GET = 6
local GET_H = 22
local COLORS = {
	active = "|cff33ff33", covered = "|cff88dd88", ready = "|cffffd100", make = "|cffffd100", elsewhere = "|cffff9933", get = "|cffff4444", muted = "|cff888888",
}
local STATUS = { active = "active", covered = "covered", ready = "missing", make = "missing", elsewhere = "missing", get = "missing", muted = "muted" }
local QUESTION = "Interface\\Icons\\INV_Misc_QuestionMark"

local function icon(r)
	local p = r.pick and r.pick.option or r.get or r.group.options[1]
	if p and p.spell then return G.SpellIcon(p.spell, p.id) or QUESTION end
	return (p and G.ItemIcon(p.item)) or QUESTION
end

-- "Mithril Head Trout (+20 Attack Power)"
local function itemName(o) return B.OptionName(o) end

-- ---------------------------------------------------------------- tooltips: what it is and how to get it
local TIP = { head = { 1, 0.82, 0 }, good = { 0.3, 1, 0.3 }, warn = { 1, 0.6, 0.2 }, info = { 1, 1, 1 }, dim = { 0.6, 0.6, 0.6 } }
local function moneyFor(id) return G.Money(G.Price(id)) end

-- Tooltip lines for a buff: the best choice and the one a tier below, with prices.
local function withChoices(r, list)
	local text = B.Choices(r, moneyFor)
	if text then list[#list + 1] = { text, "head" } end
	return list
end

-- The game's own tooltip for the item or spell, then: where yours are, who makes it, the
-- materials and where the recipe comes from. extra: lines to put first, { text, kind }.
function UI.ShowHow(owner, o, extra)
	GameTooltip:SetOwner(owner, "ANCHOR_RIGHT")
	local shown = false
	if o.item and GameTooltip.SetItemByID then
		shown = pcall(GameTooltip.SetItemByID, GameTooltip, o.item)
	elseif o.spell and o.id and G.Known(o.spell, o.id) and GameTooltip.SetSpellByID then
		shown = pcall(GameTooltip.SetSpellByID, GameTooltip, o.id)
	end
	if not shown then GameTooltip:SetText(itemName(o)) end
	GameTooltip:AddLine(" ")
	local state = ns.state or {}
	local list = {}
	for _, l in ipairs(extra or {}) do list[#list + 1] = l end
	local spec = state.spec
	if o.stats and spec and state.weights then
		list[#list + 1] = { ("Worth %d to a %s (ranked by what it gives you). %s recommend %s."):format(
			math.floor(ns.Spec.Score(o.stats, state.weights) + 0.5), spec.label, spec.guide, spec.food), "dim" }
		local top = ns.Spec.TopText(o, spec, state.goal)
		if top then list[#list + 1] = { top, "good" } end
		if o.fromBags then list[#list + 1] = { "Found in your bags: its tooltip says it makes you Well Fed.", "dim" } end
	end
	for _, l in ipairs(H.Lines(o, { stock = state.stock, index = ns.RecipeIndex(), itemName = G.ItemName, known = G.Known, level = state.level })) do
		list[#list + 1] = l
	end
	for _, l in ipairs(list) do
		local c = TIP[l[2]] or TIP.info
		GameTooltip:AddLine(l[1], c[1], c[2], c[3], true)
	end
	GameTooltip:Show()
end

local function hideTip() GameTooltip:Hide() end

-- The line on the strip and in the window for something worth getting.
local function getText(r)
	local o = r.get
	local verb = r.verb or o.spell and "Train" or (r.status == "get" and "Get" or "Better")
	local cheaper = r.status == "get" and not r.verb and r.budget
	if cheaper and cheaper ~= o and not cheaper.spell then
		return ("|cffff9933%s:|r %s |cff88dd88or cheaper:|r %s"):format(verb, itemName(o), itemName(cheaper))
	end
	return ("|cffff9933%s:|r %s |cffaaaaaa- %s|r"):format(verb, itemName(o), r.group.label)
end

-- A talent: the game's own tooltip, then who takes it.
function UI.ShowTalent(owner, t)
	GameTooltip:SetOwner(owner, "ANCHOR_RIGHT")
	if not (GameTooltip.SetSpellByID and pcall(GameTooltip.SetSpellByID, GameTooltip, t.spell)) then GameTooltip:SetText(t.name) end
	local a = ns.talents
	if a then
		GameTooltip:AddLine(" ")
		GameTooltip:AddLine(("%d of %d %s of your spec take it (level 60, Warcraft Logs, %s)."):format(t.used, a.build.n, ns.Spec.WHO[a.where], D.BUILDS.read), 0.3, 1, 0.3, true)
	end
	GameTooltip:Show()
end

-- ---------------------------------------------------------------- camp buffs
local CAMP_KIND = { active = "good", covered = "good", ready = "warn", elsewhere = "warn", get = "dim" }
local CAMP_WORD = { active = "on", covered = "covered", ready = "missing", elsewhere = "missing", get = "missing" }

-- The whole camp picture in one tooltip: the best set for how you play, best first.
function UI.ShowCamp(owner)
	local camp = ns.camp
	if not camp then return end
	GameTooltip:SetOwner(owner, "ANCHOR_RIGHT")
	GameTooltip:SetText("Best camp buffs for you: " .. camp.label)
	if camp.note then GameTooltip:AddLine(camp.note, 1, 0.82, 0, true) end
	for i, r in ipairs(camp.list) do
		local c = TIP[CAMP_KIND[r.status]] or TIP.info
		GameTooltip:AddLine(("%d. %s - %s"):format(i, CAMP_WORD[r.status], ns.Camp.Describe(r, camp.level)), c[1], c[2], c[3], true)
	end
	GameTooltip:AddLine("A Basic Campfire holds 3; the top three you can use are the ones the strip names.", 0.6, 0.6, 0.6, true)
	GameTooltip:AddLine("Ranking from " .. (camp.source or "?") .. ", November 2026.", 0.6, 0.6, 0.6, true)
	GameTooltip:AddLine(" ")
	if #camp.campfire > 0 then
		GameTooltip:AddLine("Campfire kits: " .. Stock.Describe(camp.campfire, 2), 0.3, 1, 0.3, true)
	else
		GameTooltip:AddLine("No campfire kit: Cooking trainers teach the Basic Campfire and sell its Simple Wood and Flint and Tinder.", 1, 0.6, 0.2, true)
	end
	GameTooltip:AddLine("Place camp objects by a campfire, then sit or craft nearby for a minute to get their buffs. You can place one object an hour yourself; friends can add theirs. Not indoors or in instances.", 1, 1, 1, true)
	GameTooltip:AddLine("Open /crm buffs and hover a camp object for how to make it. Wrong spec? Pick yours at the top of that window.", 0.6, 0.6, 0.6, true)
	GameTooltip:Show()
end

local function campExtra(r)
	local f = r.feature
	local level = ns.camp and ns.camp.level
	local out = { { f.name .. ": " .. ns.Camp.BuffText(f, level), "head" }, { "Why: " .. (r.why or ""), "info" } }
	if ns.camp then
		out[#out + 1] = { ("Ranked %d of %d for %s, from %s."):format(r.rank, #ns.camp.list, ns.camp.label, ns.camp.source or "?"), "dim" }
	end
	if f.exclusive then out[#out + 1] = { "Does not stack with " .. f.exclusive[1] .. ".", "dim" } end
	if #f.names > 1 then out[#out + 1] = { "Higher tiers keep this buff: " .. table.concat(f.names, ", ", 2), "dim" } end
	out[#out + 1] = { "Needs a campfire nearby; sit or craft by it for a minute.", "dim" }
	return out
end

-- ---------------------------------------------------------------- reminder strip
local strip, rows, getHead, getRows, campRow
local win, content, lines = nil, nil, {} -- the window, built further down

local function savePoint()
	local p, _, rp, x, y = strip:GetPoint()
	ns.db.settings.point = { p, rp, x, y }
end

function UI.Place()
	if not strip or G.InCombat() then return end
	strip:ClearAllPoints()
	local pt = ns.db and ns.db.settings.point
	if pt then strip:SetPoint(pt[1], UIParent, pt[2], pt[3], pt[4])
	else strip:SetPoint("TOP", UIParent, "TOP", 0, -110) end
end

local function buildStrip()
	strip = CreateFrame("Frame", "WoWCRMBuffsReminders", UIParent)
	strip:SetSize(380, 30)
	strip:SetFrameStrata("HIGH")
	strip:SetMovable(true)
	strip:SetClampedToScreen(true)
	local bg = strip:CreateTexture(nil, "BACKGROUND")
	bg:SetAllPoints()
	bg:SetColorTexture(0.1, 0, 0, 0.75)

	local head = CreateFrame("Button", "WoWCRMBuffsRemindersHead", strip)
	head:SetPoint("TOPLEFT", 0, 0)
	head:SetPoint("TOPRIGHT", -70, 0)
	head:SetHeight(24)
	head:RegisterForDrag("LeftButton")
	head:SetScript("OnDragStart", function() if not ns.db.settings.locked and not G.InCombat() then strip:StartMoving() end end)
	head:SetScript("OnDragStop", function() strip:StopMovingOrSizing(); savePoint() end)
	head:SetScript("OnClick", function() UI.Toggle() end)
	strip.title = head:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
	strip.title:SetPoint("LEFT", 8, 0)
	strip.title:SetText("Missing buffs")

	local snooze = CreateFrame("Button", "WoWCRMBuffsSnooze", strip, "UIPanelButtonTemplate")
	snooze:SetSize(66, 20)
	snooze:SetPoint("TOPRIGHT", -4, -2)
	snooze:SetText("Later")
	snooze:SetScript("OnClick", function()
		ns.snoozeUntil = (G.try(G.fn("GetTime")) or 0) + 600
		ns.Print("buff reminders hidden for 10 minutes. /crm buffs shows the full list.")
		UI.Update(ns.results or {}, ns.state)
	end)
	snooze:SetScript("OnEnter", function(self)
		GameTooltip:SetOwner(self, "ANCHOR_BOTTOM")
		GameTooltip:SetText("Hide these reminders for 10 minutes")
		GameTooltip:Show()
	end)
	snooze:SetScript("OnLeave", function() GameTooltip:Hide() end)

	rows = {}
	for i = 1, MAX_ROWS do
		local b = CreateFrame("Button", "WoWCRMBuffsReminder" .. i, strip, "SecureActionButtonTemplate")
		b:SetSize(ROW_H - 4, ROW_H - 4)
		b:SetPoint("TOPLEFT", 6, -26 - (i - 1) * ROW_H)
		-- both up and down: the template itself picks the one that matches the "cast on key down" option
		b:RegisterForClicks("AnyUp", "AnyDown")
		b.icon = b:CreateTexture(nil, "ARTWORK")
		b.icon:SetAllPoints()
		b:SetHighlightTexture("Interface\\Buttons\\ButtonHilight-Square", "ADD")
		b.label = strip:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
		b.label:SetPoint("LEFT", b, "RIGHT", 8, 0)
		b.label:SetWidth(320)
		b.label:SetJustifyH("LEFT")
		b:SetScript("OnEnter", function(self)
			local r = self.result
			if not r then return end
			UI.ShowHow(self, r.pick.option, withChoices(r, {
				{ B.Describe(r), "info" },
				r.pick.craft and { "Click to open " .. r.pick.prof .. (r.pick.rank == Stock.BAGS and "." or ". Fetch the materials from your bank first."), "good" }
					or self.macro and { "Click to " .. (r.pick.spell and "cast it." or "use it."), "good" } or { "Fetch it first: it is not in your bags.", "warn" },
			}))
		end)
		b:SetScript("OnLeave", hideTip)
		b:Hide()
		rows[i] = b
	end

	-- camp buffs: one plain line
	campRow = CreateFrame("Button", "WoWCRMBuffsCampRow", strip)
	campRow:SetSize(370, 26)
	campRow.icon = campRow:CreateTexture(nil, "ARTWORK")
	campRow.icon:SetSize(22, 22)
	campRow.icon:SetPoint("LEFT", 8, 0)
	campRow.label = campRow:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
	campRow.label:SetPoint("LEFT", campRow.icon, "RIGHT", 6, 0)
	campRow.label:SetWidth(330)
	campRow.label:SetJustifyH("LEFT")
	campRow:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")
	campRow:SetScript("OnEnter", function(self) UI.ShowCamp(self) end)
	campRow:SetScript("OnLeave", hideTip)
	campRow:SetScript("OnClick", function() UI.Toggle() end)
	campRow:Hide()

	-- what to go and get: plain buttons, hover one for how
	getHead = CreateFrame("Button", "WoWCRMBuffsGetHead", strip)
	getHead:SetSize(370, 20)
	getHead.text = getHead:CreateFontString(nil, "OVERLAY", "GameFontNormal")
	getHead.text:SetPoint("LEFT", 6, 0)
	getHead:SetScript("OnClick", function()
		ns.db.settings.getCollapsed = not ns.db.settings.getCollapsed
		UI.Update(ns.results or {}, ns.state)
	end)
	getHead:SetScript("OnEnter", function(self)
		GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
		GameTooltip:SetText("Worth getting")
		GameTooltip:AddLine("Consumables and spells that would help you now and that you have on no character. Hover one to see what it is, how it is made and where to find it. Click here to fold the list.", 1, 1, 1, true)
		GameTooltip:Show()
	end)
	getHead:SetScript("OnLeave", hideTip)
	getRows = {}
	for i = 1, MAX_GET do
		local g = CreateFrame("Button", "WoWCRMBuffsGet" .. i, strip)
		g:SetSize(370, GET_H)
		g.icon = g:CreateTexture(nil, "ARTWORK")
		g.icon:SetSize(18, 18)
		g.icon:SetPoint("LEFT", 10, 0)
		g.label = g:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
		g.label:SetPoint("LEFT", g.icon, "RIGHT", 6, 0)
		g.label:SetWidth(330)
		g.label:SetJustifyH("LEFT")
		g:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")
		g:SetScript("OnEnter", function(self)
			if self.result then UI.ShowHow(self, self.result.get, withChoices(self.result, { { "Worth getting for: " .. self.result.group.label, "info" } })) end
		end)
		g:SetScript("OnLeave", hideTip)
		g:Hide()
		getRows[i] = g
	end
	UI.Place()
	strip:Hide()
end

local function rowText(r)
	local o, color = r.pick.option, COLORS[r.status]
	if r.status == "ready" then
		local where = r.pick.spell and "" or (" |cffaaaaaa(" .. Stock.Describe(r.pick.where, 1) .. ")|r")
		return color .. r.group.label .. "|r\n" .. (r.pick.spell and "Click to cast " or "Click to use ") .. itemName(o) .. where
	end
	if r.status == "make" then
		return color .. r.group.label .. "|r\nMake " .. itemName(o) .. " |cffaaaaaa(" .. B.CraftText(r.pick) .. ")|r"
	end
	return color .. r.group.label .. "|r\n" .. itemName(o) .. " is in " .. Stock.Describe(r.pick.where, 2)
end

local function updateStrip(results)
	if not strip then return end
	local show = ns.db.settings.strip and not ((ns.snoozeUntil or 0) > (G.try(G.fn("GetTime")) or 0))
	local list = show and B.Reminders(results) or {}
	for i, b in ipairs(rows) do
		local r = list[i]
		b.result = r
		if r then
			b.macro = B.Macro(r)
			if b.macro then
				b:SetAttribute("type", "macro")
				b:SetAttribute("macrotext", b.macro)
			else
				b:SetAttribute("type", nil)
				b:SetAttribute("macrotext", nil)
			end
			b.icon:SetTexture(icon(r))
			b.icon:SetDesaturated(b.macro == nil)
			b.label:SetText(rowText(r))
			b:Show()
			b.label:Show()
		else
			b.macro = nil
			b:SetAttribute("type", nil)
			b:SetAttribute("macrotext", nil)
			b:Hide()
			b.label:Hide()
		end
	end
	local n = math.min(#list, MAX_ROWS)
	strip.count = n

	-- under the missing buffs: what is worth going to get
	local gets = (show and ns.db.settings.stripGet) and B.Shopping(results) or {}
	local folded = ns.db.settings.getCollapsed
	local y = -26 - n * ROW_H

	-- camp buffs: one line, hover for the best set for how you play
	local camp = ns.camp
	local place = show and ns.db.settings.stripCamp and camp and ns.Camp.ToPlace(camp) or nil
	if place then
		campRow:ClearAllPoints()
		campRow:SetPoint("TOPLEFT", 0, y - 2)
		campRow.icon:SetTexture(G.ItemIcon(place.where[1].item) or QUESTION)
		campRow.label:SetText(("|cffff9933Camp:|r put down your %s |cffaaaaaa(%s)|r"):format(place.feature.name, ns.Camp.BuffText(place.feature, camp.level)))
		campRow:Show()
		y = y - 28
	else
		campRow:Hide()
	end
	if #gets > 0 then
		getHead:ClearAllPoints()
		getHead:SetPoint("TOPLEFT", 4, y - 2)
		getHead.text:SetText(("Worth getting (%d)%s"):format(#gets, folded and " - click to show" or " - hover for how"))
		getHead:Show()
		y = y - 24
	else
		getHead:Hide()
	end
	for i, g in ipairs(getRows) do
		local r = (not folded) and gets[i] or nil
		g.result = r
		if r then
			g:ClearAllPoints()
			g:SetPoint("TOPLEFT", 0, y)
			local o = r.get
			g.icon:SetTexture(o.spell and (G.SpellIcon(o.spell, o.id) or QUESTION) or G.ItemIcon(o.item) or QUESTION)
			g.label:SetText(getText(r))
			g:Show()
			y = y - GET_H
		else
			g:Hide()
		end
	end
	strip.gets = #gets

	if n > 0 or #gets > 0 or place then
		strip.title:SetText(n == 0 and "No buffs missing" or (n == 1 and "1 buff missing" or (n .. " buffs missing")))
		strip:SetHeight(-y + 6)
		strip:Show()
	else
		strip:Hide()
	end
	strip:EnableMouse(not ns.db.settings.locked)
end

-- ---------------------------------------------------------------- the dungeon guide
-- One step at a time: what is done, what to do now, and what comes after.
local guide
local MAX_GUIDE = 4
local function buildGuide()
	guide = CreateFrame("Frame", "WoWCRMBuffsGuide", UIParent)
	guide:SetSize(330, 200)
	guide:SetFrameStrata("HIGH")
	guide:SetMovable(true)
	guide:SetClampedToScreen(true)
	guide:EnableMouse(true)
	guide:RegisterForDrag("LeftButton")
	local pt = ns.db.settings.guidePoint
	if pt then guide:SetPoint(pt[1], UIParent, pt[2], pt[3], pt[4]) else guide:SetPoint("LEFT", UIParent, "LEFT", 30, 60) end
	guide:SetScript("OnDragStart", guide.StartMoving)
	guide:SetScript("OnDragStop", function(self)
		self:StopMovingOrSizing()
		local p, _, rp, x, y = self:GetPoint()
		ns.db.settings.guidePoint = { p, rp, x, y }
	end)
	local bg = guide:CreateTexture(nil, "BACKGROUND")
	bg:SetAllPoints()
	bg:SetColorTexture(0.05, 0.05, 0.08, 0.9)
	guide.title = guide:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
	guide.title:SetPoint("TOPLEFT", 12, -10)
	local close = CreateFrame("Button", nil, guide, "UIPanelCloseButton")
	close:SetPoint("TOPRIGHT", 0, 0)
	close:SetScript("OnClick", function() ns.CloseGuide(); ns.Print("dungeon guide closed. /crm buffs steps opens it again.") end)
	guide.rows = {}
	for i = 1, MAX_GUIDE do
		local f = guide:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
		f:SetWidth(306)
		f:SetJustifyH("LEFT")
		guide.rows[i] = f
	end
	guide.text = guide:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
	guide.text:SetWidth(290)
	guide.text:SetJustifyH("LEFT")
	guide.done = CreateFrame("Button", "WoWCRMBuffsGuideDone", guide, "UIPanelButtonTemplate")
	guide.done:SetSize(90, 22)
	guide.done:SetScript("OnClick", function(self) if self.key then ns.Tick(self.key) end end)
	guide:Hide()
end

function UI.Guide()
	local g = ns.Guide()
	if not g then
		if guide then guide:Hide() end
		return
	end
	if not guide then buildGuide() end
	guide.title:SetText(("%s (part %d of 3)"):format(g.title, g.number))
	local y = -38
	for i, f in ipairs(guide.rows) do
		local s = g.steps[i]
		if s then
			f:ClearAllPoints()
			f:SetPoint("TOPLEFT", 12, y)
			f:SetText(s.state == "done" and ("|cff40ff40%d. %s - done|r"):format(i, s.title)
				or s.state == "now" and ("|cffffd100%d. %s|r"):format(i, s.title) or ("|cff888888%d. %s|r"):format(i, s.title))
			f:Show()
			y = y - 20
			if s.state == "now" then
				guide.text:ClearAllPoints()
				guide.text:SetPoint("TOPLEFT", 28, y)
				guide.text:SetText(s.text)
				local tall = guide.text:GetStringHeight()
				y = y - math.max(16, tall or 48) - 8
				guide.done.key = s.key
				guide.done:ClearAllPoints()
				guide.done:SetPoint("TOPLEFT", 28, y)
				guide.done:SetText(s.manual and "Done" or "Skip")
				-- going in and coming out turn the page by themselves
				if s.key == "enter" or s.key == "finish" then guide.done:Hide() else guide.done:Show(); y = y - 30 end
			end
		else
			f:Hide()
		end
	end
	if g.current then guide.text:Show() else guide.text:Hide(); guide.done:Hide() end
	guide:SetHeight(-y + 8)
	guide:Show()
end

-- Is there anything on screen to keep current?
function UI.Wanted()
	if win and win:IsShown() or guide and guide:IsShown() then return true end
	return ns.db.settings.strip and (ns.snoozeUntil or 0) <= (G.try(G.fn("GetTime")) or 0) or false
end

function UI.EnterCombat()
	if strip then strip:Hide() end
end

function UI.LeaveCombat() UI.Alert({}) end

-- During a fight: which of your own buffs to put back up. No button, because the game does not
-- let add-ons show or change those in combat; it sits where the reminders are.
local alert
function UI.Alert(due)
	if not strip or (#due == 0 and not alert) then return end
	if not alert then
		alert = CreateFrame("Frame", "WoWCRMBuffsAlert", UIParent)
		alert:SetSize(230, 36)
		alert:SetPoint("TOPLEFT", strip, "TOPLEFT", 0, 0)
		alert.icon = alert:CreateTexture(nil, "ARTWORK")
		alert.icon:SetSize(32, 32)
		alert.icon:SetPoint("LEFT", 0, 0)
		alert.text = alert:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
		alert.text:SetPoint("LEFT", alert.icon, "RIGHT", 8, 0)
	end
	if #due == 0 then alert:Hide(); return end
	local names = {}
	for i, w in ipairs(due) do names[i] = w.spell end
	alert.icon:SetTexture(G.SpellIcon(due[1].spell, due[1].id) or QUESTION)
	alert.text:SetText("|cffff9933" .. table.concat(names, ", ") .. "|r")
	alert:Show()
end

-- ---------------------------------------------------------------- the window

local function line(i)
	local l = lines[i]
	if l then return l end
	l = CreateFrame("Frame", nil, content)
	l:SetSize(520, 22)
	l:EnableMouse(true)
	l:SetScript("OnEnter", function(self)
		if self.talent then UI.ShowTalent(self, self.talent) elseif self.option then UI.ShowHow(self, self.option, self.extra) end
	end)
	l:SetScript("OnLeave", hideTip)
	l.icon = l:CreateTexture(nil, "ARTWORK")
	l.icon:SetSize(18, 18)
	l.icon:SetPoint("LEFT", 2, 0)
	l.text = l:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
	l.text:SetPoint("LEFT", l.icon, "RIGHT", 6, 0)
	l.text:SetWidth(430)
	l.text:SetJustifyH("LEFT")
	l.mute = CreateFrame("Button", nil, l, "UIPanelButtonTemplate")
	l.mute:SetSize(64, 18)
	l.mute:SetPoint("RIGHT", -4, 0)
	l.mute:SetScript("OnClick", function(self)
		local key = self.key
		ns.db.muted[key] = (not ns.db.muted[key]) or nil
		ns.Refresh()
	end)
	lines[i] = l
	return l
end

local function check(label, key, y, after)
	local c = CreateFrame("CheckButton", nil, win, "UICheckButtonTemplate")
	c:SetSize(22, 22)
	c:SetPoint("BOTTOMLEFT", 12 + (after or 0), y)
	c.text = c:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
	c.text:SetPoint("LEFT", c, "RIGHT", 2, 0)
	c.text:SetText(label)
	c.key = key
	c:SetScript("OnClick", function(self)
		ns.db.settings[key] = self:GetChecked() and true or false
		ns.Refresh()
	end)
	return c
end

local function buildWindow()
	win = CreateFrame("Frame", "WoWCRMBuffsFrame", UIParent)
	win:SetSize(580, 520)
	win:SetPoint("CENTER")
	win:SetFrameStrata("DIALOG")
	win:SetMovable(true)
	win:EnableMouse(true)
	win:RegisterForDrag("LeftButton")
	win:SetScript("OnDragStart", win.StartMoving)
	win:SetScript("OnDragStop", win.StopMovingOrSizing)
	local bg = win:CreateTexture(nil, "BACKGROUND")
	bg:SetAllPoints()
	bg:SetColorTexture(0.05, 0.05, 0.08, 0.94)
	local title = win:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
	title:SetPoint("TOPLEFT", 14, -12)
	title:SetText("WoW CRM's buff reminders - Buff manager")
	local steps = CreateFrame("Button", "WoWCRMBuffsSteps", win, "UIPanelButtonTemplate")
	steps:SetSize(150, 22)
	steps:SetPoint("TOPRIGHT", -40, -8)
	steps:SetText("Dungeon guide")
	steps:SetScript("OnClick", function()
		local run = ns.Run()
		if run.part then run.closed = nil; UI.Guide() else ns.StartGuide() end
		win:Hide()
	end)
	local close = CreateFrame("Button", nil, win, "UIPanelCloseButton")
	close:SetPoint("TOPRIGHT", -2, -2)
	win.place = win:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
	win.place:SetPoint("TOPLEFT", 14, -36)
	win.place:SetWidth(550)
	win.place:SetJustifyH("LEFT")

	-- which spec the picks are for: one click to change it
	local playing = win:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
	playing:SetPoint("TOPLEFT", 14, -61)
	playing:SetText("I play:")
	win.specs = {}
	for i = 1, 5 do
		local b = CreateFrame("Button", "WoWCRMBuffsSpec" .. i, win, "UIPanelButtonTemplate")
		b:SetSize(98, 20)
		b:SetPoint("TOPLEFT", 58 + (i - 1) * 101, -56)
		b:SetScript("OnClick", function(self) ns.SetSpec(self.spec) end)
		b:Hide()
		win.specs[i] = b
	end
	local aim = win:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
	aim:SetPoint("TOPLEFT", 14, -85)
	aim:SetText("Goal:")
	win.goals = {}
	for i, goal in ipairs({ { nil, "Automatic" }, { "quest", "Questing" }, { "dungeon", "Dungeons" }, { "raid", "Raids" } }) do
		local b = CreateFrame("Button", "WoWCRMBuffsGoal" .. i, win, "UIPanelButtonTemplate")
		b:SetSize(98, 20)
		b:SetPoint("TOPLEFT", 58 + (i - 1) * 101, -80)
		b.goal, b.name = goal[1], goal[2]
		b:SetScript("OnClick", function(self) ns.SetGoal(self.goal) end)
		win.goals[i] = b
	end
	win.source = win:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
	win.source:SetPoint("TOPLEFT", 14, -106)
	win.source:SetWidth(550)
	win.source:SetJustifyH("LEFT")

	local scroll = CreateFrame("ScrollFrame", "WoWCRMBuffsScroll", win, "UIPanelScrollFrameTemplate")
	scroll:SetPoint("TOPLEFT", 10, -124)
	scroll:SetPoint("BOTTOMRIGHT", -30, 58)
	content = CreateFrame("Frame", nil, scroll)
	content:SetSize(530, 10)
	scroll:SetScrollChild(content)

	win.checks = {
		check("Show reminders", "strip", 12),
		check("Worth getting on the strip", "stripGet", 12, 120),
		check("Elixirs and scrolls", "extras", 12, 300),
		check("Lock in place", "locked", 12, 440),
		check("Log dungeons and raids", "autoLog", 30),
		check("Raid logs", "logs", 12),
	}
	local logs = win.checks[#win.checks] -- next to the goals, which use them
	logs:ClearAllPoints()
	logs:SetPoint("TOPLEFT", 468, -79)
	tinsert(UISpecialFrames, "WoWCRMBuffsFrame")
	win:Hide()
end

local function header(i, text, y)
	local l = line(i)
	l:ClearAllPoints()
	l:SetPoint("TOPLEFT", 0, y)
	l.icon:Hide()
	l.mute:Hide()
	l.option, l.extra = nil, nil
	l.text:SetText("|cffffd100" .. text .. "|r")
	l:Show()
	return i + 1, y - 24
end

local function placeText(state)
	if not state then return "" end
	local bits = {}
	if G.Resting() then bits[#bits + 1] = "|cff33ff33Resting|r (inn, city or camp): you are earning rested XP" end
	local xp, max = G.RestedXP()
	if xp > 0 and max > 0 then bits[#bits + 1] = ("rested XP %d (%d%% of a level)"):format(xp, math.floor(xp * 100 / max)) end
	for _, n in ipairs(D.PLACE_AURAS) do
		if state.auras[n] then bits[#bits + 1] = "zone bonus: |cff33ff33" .. n .. "|r" end
	end
	if #bits == 0 then return "|cffaaaaaaNot resting: no rested XP being earned here.|r" end
	return table.concat(bits, "; ")
end

-- Talents: what to spend now, points outside the build, then the whole build to tick off.
local function talentLines(i, y)
	local a = ns.db.settings.talents and ns.talents
	if not a then return i, y end
	local function plain(text, t)
		local l = line(i)
		l:ClearAllPoints()
		l:SetPoint("TOPLEFT", 0, y)
		l.mute:Hide()
		l.option, l.extra, l.talent = nil, nil, t
		if t then l.icon:SetTexture(G.SpellIcon(t.name, t.spell) or QUESTION); l.icon:Show() else l.icon:Hide() end
		l.text:SetText(text)
		l:Show()
		i, y = i + 1, y - 22
	end
	local function share(t) return math.floor(t.used * 100 / a.build.n + 0.5) end
	local names = ns.Spec.TREES[a.build.class]
	y = y - 8
	i, y = header(i, ("Talents: %d of the build's %d points in place%s"):format(a.matched, a.total, a.unspent > 0 and (", %d to spend"):format(a.unspent) or ""), y)
	local trees = ns.Talents.InTrees(a.build.class, a.build.ranks)
	plain(("|cffaaaaaaThe build closest to what %d %s take: %d / %d / %d (Warcraft Logs, %s)|r"):format(
		a.build.n, ns.Spec.WHO[a.where], trees[1] or 0, trees[2] or 0, trees[3] or 0, D.BUILDS.read))
	if a.matched == a.total then
		plain("|cff40ff40You have the whole build.|r")
	elseif a.all then
		plain("|cff40ff40You have points for all of it. Fill in the yellow ones below, from the top down.|r")
	elseif a.unspent > 0 then
		plain("|cff40ff40Spend now, in this order:|r")
		local left = a.unspent
		for n, s in ipairs(a.next) do
			if left < 1 then break end
			local take = math.min(left, s.to - s.from + 1)
			plain(("|cff40ff40%d. %s|r  |cffcccccc%s|r"):format(n, ns.Talents.StepText({ name = s.name, from = s.from, to = s.from + take - 1, max = s.max }), names[s.tree]), s)
			left = left - take
		end
	end
	for _, e in ipairs(a.extra) do
		plain(("|cffff9933Not in the build:|r %s, %d point%s  |cffcccccc%d%% take it|r"):format(e.name, e.n, e.n == 1 and "" or "s", share(e)), e)
	end
	if #a.extra > 0 then plain("|cffaaaaaaTo move those points, reset your talents at your class trainer (costs gold). A few points off is fine.|r") end
	for _, s in ipairs(a.sheet) do
		plain(("|cffffd100%s: %d of %d points|r"):format(names[s.tree], s.have, s.want))
		for _, t in ipairs(s.rows) do
			if t.have >= t.want then
				plain(("|cff40ff40%s %d/%d|r  |cffcccccc%d%% take it|r"):format(t.name, t.want, t.max, share(t)), t)
			else
				plain(("|cffffff00%s: make it %d/%d|r (you have %d)  |cffcccccc%d%% take it|r"):format(t.name, t.want, t.max, t.have, share(t)), t)
			end
		end
	end
	return i, y
end

local GOAL = { quest = "questing", dungeon = "endgame dungeons", raid = "raids" }

local function updateWindow(results, state)
	if not win or not win:IsShown() then return end
	win.place:SetText(placeText(state))
	if state then
		local choices = ns.SpecChoices()
		table.insert(choices, 1, { nil, "From talents" })
		for i, b in ipairs(win.specs) do
			local c = choices[i]
			if c then
				b.spec = c[1]
				b:SetText(c[1] == state.specChoice and "|cff40ff40" .. c[2] .. "|r" or c[2])
				b:Show()
			else
				b:Hide()
			end
		end
		for _, b in ipairs(win.goals) do b:SetText(b.goal == state.goalChoice and "|cff40ff40" .. b.name .. "|r" or b.name) end
		win.source:SetText(("|cffaaaaaaPicks for %s. Item stats read from Wowhead, %s; spec advice from its guides, November 2026.|r"):format(
			state.spec and state.spec.label or "?", D.READ))
	end
	for _, c in ipairs(win.checks) do c:SetChecked(ns.db.settings[c.key]) end
	for _, l in ipairs(lines) do l.talent = nil; l:Hide() end
	local i, y = 1, 0
	i, y = header(i, "Your buffs", y)
	for _, r in ipairs(results) do
		local l = line(i)
		l:ClearAllPoints()
		l:SetPoint("TOPLEFT", 0, y)
		l.icon:SetTexture(icon(r))
		l.icon:Show()
		local text = COLORS[r.status] .. STATUS[r.status] .. "|r  " .. B.Describe(r)
		l.text:SetText(text)
		l.option = (r.pick and r.pick.option) or r.get
		l.extra = withChoices(r, { { B.Describe(r), "info" } })
		l.mute.key = r.group.key
		l.mute:SetText(ns.db.muted[r.group.key] and "Unmute" or "Mute")
		l.mute:Show()
		l:Show()
		i, y = i + 1, y - 22
	end
	if state then
		local path = B.Path(state)
		y = y - 8
		i, y = header(i, ("Full set for %s: %d of %d ready"):format(GOAL[path.goal], path.ready, #path.list), y)
		local src = line(i)
		src:ClearAllPoints(); src:SetPoint("TOPLEFT", 0, y); src.icon:Hide(); src.mute:Hide(); src.option = nil
		src.text:SetText("|cffaaaaaa" .. (path.of and ("What %s %s have on (%d players at level 60, Warcraft Logs, %s)"):format(
			ns.Spec.WHO[path.goal], path.whose, path.of, D.TOP.read)
			or path.goal == "quest" and "Best for your level that your characters have or can make. Nobody logs questing, so this goes by stats."
			or ns.Spec.logs and "No logs for this yet: the basics, by stats." or "Warcraft Logs numbers are off (/crm buffs logs): the basics, by stats.") .. "|r")
		src:Show()
		i, y = i + 1, y - 22
		for _, e in ipairs(path.list) do
			local l = line(i)
			l:ClearAllPoints()
			l:SetPoint("TOPLEFT", 0, y)
			l.icon:SetTexture(e.option and G.ItemIcon(e.option.item) or QUESTION)
			l.icon:Show()
			l.mute:Hide()
			l.option, l.extra = e.option, nil
			local color = (e.status == "have" or e.status == "make") and "|cff40ff40" or (e.status == "buy" and "|cffffd100" or "|cffff9933")
			l.text:SetText(("%s%s|r%s  |cffcccccc%s|r"):format(color, e.name, e.n and (" (%d%%)"):format(math.floor(e.n * 100 / path.of + 0.5)) or "",
				B.PathText(e, state.level, moneyFor)))
			l:Show()
			i, y = i + 1, y - 22
		end
	end
	i, y = talentLines(i, y)
	if ns.cures then
		y = y - 8
		i, y = header(i, "Cures: what you carry, and what to make or learn with First Aid", y)
		for _, e in ipairs(ns.cures) do
			local l = line(i)
			local o = e.have or e.make or e.learn or e.cure.items[1]
			l:ClearAllPoints()
			l:SetPoint("TOPLEFT", 0, y)
			l.icon:SetTexture(o.spell and G.SpellIcon(o.spell, o.id) or o.item and G.ItemIcon(o.item) or QUESTION)
			l.icon:Show()
			l.mute:Hide()
			l.option, l.extra = e.make or e.learn or o, nil
			l.text:SetText(("%s%s|r  |cffcccccc%s|r"):format(e.have and "|cff40ff40" or "|cffff9933", e.cure.label, B.CureText(e)))
			l:Show()
			i, y = i + 1, y - 22
		end
	end
	local camp = ns.camp
	if camp then
		y = y - 8
		i, y = header(i, ("Camp buffs, best first for %s (hover one for how to get it)"):format(camp.label), y)
		local src = line(i)
		src:ClearAllPoints(); src:SetPoint("TOPLEFT", 0, y); src.icon:Hide(); src.mute:Hide(); src.option = nil
		src.text:SetText("|cffaaaaaaRanking from " .. (camp.source or "?") .. " (Nov 2026). Hover the strip's camp line for its advice.|r")
		src:Show()
		i, y = i + 1, y - 22
		for n, r in ipairs(camp.list) do
			local l = line(i)
			l:ClearAllPoints()
			l:SetPoint("TOPLEFT", 0, y)
			l.icon:SetTexture(G.ItemIcon(r.feature.items[1]) or QUESTION)
			l.icon:Show()
			l.mute:Hide()
			local color = (r.status == "active" or r.status == "covered") and COLORS.active or (r.top and COLORS.elsewhere or COLORS.muted)
			l.text:SetText(("%s%d. %s|r  %s"):format(color, n, CAMP_WORD[r.status], ns.Camp.Describe(r, camp.level)))
			l.option, l.extra = { item = r.feature.items[1], name = r.feature.name }, campExtra(r)
			l:Show()
			i, y = i + 1, y - 22
		end
	end
	local shop = B.Shopping(results)
	y = y - 8
	i, y = header(i, "What to go and get (hover one for what it is and how to get it)", y)
	if #shop == 0 then
		local l = line(i)
		l:ClearAllPoints(); l:SetPoint("TOPLEFT", 0, y); l.icon:Hide(); l.mute:Hide(); l.option = nil
		l.text:SetText("|cffaaaaaaNothing: you have the best you can use for your level.|r")
		l:Show()
		i, y = i + 1, y - 22
	end
	for _, r in ipairs(shop) do
		local l = line(i)
		l:ClearAllPoints()
		l:SetPoint("TOPLEFT", 0, y)
		local o = r.get
		l.icon:SetTexture(o.spell and (G.SpellIcon(o.spell, o.id) or QUESTION) or G.ItemIcon(o.item) or QUESTION)
		l.icon:Show()
		l.mute:Hide()
		l.option, l.extra = o, withChoices(r, { { "Worth getting for: " .. r.group.label, "info" } })
		l.text:SetText(getText(r))
		l:Show()
		i, y = i + 1, y - 22
	end
	content:SetHeight(-y + 10)
	win.shown = i - 1
end

-- ---------------------------------------------------------------- shared
function UI.Init()
	if not strip then buildStrip() end
	if not win then buildWindow() end
end

function UI.Update(results, state)
	if G.InCombat() then return end
	updateStrip(results)
	updateWindow(results, state)
	UI.Guide()
end

function UI.Toggle()
	UI.Init()
	if win:IsShown() then win:Hide() else win:Show(); ns.Refresh() end
end

-- Hover tooltips report their errors instead of stopping (see ns.Safe in Core.lua).
local showHow, showCamp, showTalent = UI.ShowHow, UI.ShowCamp, UI.ShowTalent
function UI.ShowTalent(...) ns.Safe("tooltip", showTalent, ...) end
function UI.ShowHow(...) ns.Safe("tooltip", showHow, ...) end
function UI.ShowCamp(...) ns.Safe("tooltip", showCamp, ...) end
