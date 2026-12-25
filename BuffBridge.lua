-- Buff reminders, bundled from the WoW Utils add-on (the files in Buffs/, see tools/sync_buffs.py).
-- This file decides whether they run, tells people once that they are there and can be switched
-- off, and connects them to WoW CRM's Options tab and /crm buffs.
local _, ns = ...
local DB = ns.DB
local BT = ns.BuffTool

local function loaded(name)
	local f = (C_AddOns and C_AddOns.IsAddOnLoaded) or rawget(_G, "IsAddOnLoaded")
	if type(f) ~= "function" then return false end
	local ok, yes = pcall(f, name)
	return ok and yes and true or false
end

-- The standalone WoW Utils add-on does the same job; when it is on, this copy stays quiet so
-- reminders do not show twice.
function ns.StandaloneBuffTool() return loaded("WoWUtils") end

-- On unless switched off in Options. Read from the saved data directly: this is asked at login,
-- possibly before WoW CRM has set up its own settings.
function ns.BuffToolEnabled()
	if not BT or ns.StandaloneBuffTool() then return false end
	local db = rawget(_G, "WoWCRMDB")
	local s = type(db) == "table" and db.settings
	return not (type(s) == "table" and s.buffTool == false)
end

-- What the buff tool knows about this character right now, for the Restock tab. Works even while
-- its reminders are off or left to the standalone add-on, whose settings are used then.
function ns.BuffState()
	if not (BT and BT.State and BT.Buffs) then return nil end
	if not BT.db then BT.db = BT.InitDB(rawget(_G, ns.StandaloneBuffTool() and "WoWUtilsDB" or "WoWCRMBuffsDB")) end
	return BT.State()
end

local function hideAll()
	for _, n in ipairs({ "WoWCRMBuffsReminders", "WoWCRMBuffsFrame", "WoWCRMBuffsAlert" }) do
		local f = rawget(_G, n)
		if f and f.Hide then f:Hide() end
	end
end

local pendingStop = false

-- Starts or stops the reminders to match the setting.
function ns.BuffToolApply()
	if not BT then return end
	if ns.BuffToolEnabled() then
		pendingStop = false
		if BT.ready then BT.Refresh() else BT.Start() end
		return
	end
	if not BT.ready then return end
	BT.ready = false
	if InCombatLockdown and InCombatLockdown() then
		pendingStop = true -- the reminder buttons cannot be hidden in combat
		ns.Print("buff reminders switch off when you leave combat.")
	else
		hideAll()
	end
end

ns.On("PLAYER_REGEN_ENABLED", function()
	if pendingStop then pendingStop = false; hideAll() end
end)

-- /crm buffs [what]: the buff tool's own commands.
function ns.BuffToolSlash(rest)
	if not BT then ns.Print("the buff reminders are not part of this copy of WoW CRM.") return end
	if ns.StandaloneBuffTool() then ns.Print("the WoW Utils add-on is on, so use /wu there. Its reminders and these are the same.") return end
	if not ns.BuffToolEnabled() then
		ns.Print("buff reminders are off. Switch them on in WoW CRM > Options > Buff reminders.")
		return
	end
	if not BT.ready then BT.Start() end
	BT.Safe("/crm buffs", BT.Slash, rest or "")
end

StaticPopupDialogs["WOWCRM_BUFFTOOL"] = {
	text = "%s",
	button1 = "Keep it on",
	button2 = "Turn it off",
	OnAccept = function() end,
	OnCancel = function(_, _, reason)
		if reason == "clicked" then
			DB.settings.buffTool = false
			ns.BuffToolApply()
			ns.Print("buff reminders off. Options > Buff reminders switches them back on.")
			ns.Changed()
		end
	end,
	timeout = 0,
	whileDead = true,
	hideOnEscape = false,
	preferredIndex = 3,
}

-- ---------------------------------------------------------------- Warcraft Logs (optional)
-- Shown once, the first time WoW CRM's window opens, and by /crm logs. An add-on cannot go online:
-- the key is only kept in your saved settings, where tools/update_data.py on your PC reads it.
-- WoW CRM comes without a key.
local setup

local function buffSettings()
	if not BT or not BT.InitDB then return nil end
	if not BT.db then BT.db = BT.InitDB(rawget(_G, ns.StandaloneBuffTool() and "WoWUtilsDB" or "WoWCRMBuffsDB")) end
	return BT.db.settings
end

local function clean(text) return ((text or ""):gsub("[^%w%-_]", "")) end

local function buildSetup()
	local f = CreateFrame("Frame", "WoWCRMLogsSetup", UIParent, BackdropTemplateMixin and "BackdropTemplate" or nil)
	f:SetSize(460, 290)
	f:SetPoint("CENTER")
	f:SetFrameStrata("DIALOG")
	f:EnableMouse(true)
	if f.SetBackdrop then
		f:SetBackdrop({ bgFile = "Interface\\DialogFrame\\UI-DialogBox-Background-Dark", edgeFile = "Interface\\DialogFrame\\UI-DialogBox-Border",
			tile = true, tileSize = 32, edgeSize = 24, insets = { left = 6, right = 6, top = 6, bottom = 6 } })
	end
	local function label(text, x, y, font)
		local l = f:CreateFontString(nil, "OVERLAY", font or "GameFontHighlightSmall")
		l:SetPoint("TOPLEFT", x, y)
		l:SetJustifyH("LEFT")
		l:SetWidth(420)
		l:SetText(text)
		return l
	end
	label("Warcraft Logs (optional)", 20, -18, "GameFontNormalLarge")
	label("Buff reminders can show what players of your spec use in raids and dungeons. To fetch fresh numbers yourself, "
		.. "make a free key at warcraftlogs.com/api/clients and paste it here. You can skip this: everything else works without it.", 20, -44)
	f.use = CreateFrame("CheckButton", nil, f, "UICheckButtonTemplate")
	f.use:SetSize(22, 22)
	f.use:SetPoint("TOPLEFT", 18, -92)
	label("Show the Warcraft Logs numbers", 44, -97)
	local function box(text, y)
		label(text, 20, y - 4)
		local e = CreateFrame("EditBox", nil, f, "InputBoxTemplate")
		e:SetSize(310, 20)
		e:SetPoint("TOPLEFT", 120, y)
		e:SetAutoFocus(false)
		e:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
		return e
	end
	f.id, f.secret = box("Client ID", -124), box("Client secret", -150)
	if f.secret.SetPassword then f.secret:SetPassword(true) end
	f.note = label("", 20, -178)
	label("The key is saved as plain text in this game account's settings on your PC, and is not shared with anyone. "
		.. "To fetch: /reload, then run \"Fetch raid logs.bat\" from the tools folder of WoW CRM's GitHub page.", 20, -200, "GameFontDisableSmall")
	local function button(text, x, w, click)
		local b = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
		b:SetSize(w, 22)
		b:SetPoint("BOTTOMLEFT", x, 18)
		b:SetText(text)
		b:SetScript("OnClick", click)
		return b
	end
	local function close()
		f.id:SetText(""); f.secret:SetText("")
		f:Hide()
	end
	f.save = button("Save", 20, 110, function()
		local id, secret = clean(f.id:GetText()), clean(f.secret:GetText())
		if (id == "") ~= (secret == "") then f.note:SetText("|cffff9933Paste both the client ID and the client secret.|r"); return end
		local s = buffSettings()
		if s then s.logs = f.use:GetChecked() and true or false end
		if id ~= "" then
			DB.db.logsKey = { id = id, secret = secret }
			ns.Print("Warcraft Logs key saved. It is written to disk at your next /reload or logout.")
		end
		close()
		if BT and BT.ready then BT.Refresh() end
	end)
	f.skip = button("Skip", 140, 110, close)
	f.forget = button("Forget my key", 310, 130, function()
		DB.db.logsKey = nil
		f.note:SetText("Key removed. It leaves the disk at your next /reload or logout.")
		f.forget:Hide()
	end)
	f:Hide()
	return f
end

function ns.LogsSetup()
	setup = setup or buildSetup()
	DB.settings.logsAsked = true
	local s = buffSettings()
	setup.use:SetChecked(not s or s.logs ~= false)
	setup.id:SetText(""); setup.secret:SetText("")
	local have = type(DB.db.logsKey) == "table"
	setup.note:SetText(have and "|cff40ff40A key is saved.|r Paste a new one to replace it." or "")
	if have then setup.forget:Show() else setup.forget:Hide() end
	setup:Show()
end

-- Once per account: say what the reminders are and that they can be switched off.
ns.On("PLAYER_LOGIN", function()
	if not BT or not DB.settings or DB.settings.buffToolAsked then return end
	if ns.StandaloneBuffTool() then return end
	DB.settings.buffToolAsked = true
	local function ask()
		StaticPopup_Show("WOWCRM_BUFFTOOL",
			"WoW CRM - new: buff reminders\n\n"
			.. "This is a tool the creator of WoW CRM found helpful: it reminds you of a missing weapon stone, food, "
			.. "tracking, elixirs and camp buffs, and says where to find them in your bags, bank or on your other characters.\n\n"
			.. "There are surely other add-ons that do this. You can switch it on or off any time under "
			.. "Options > Buff reminders. No big deal either way.")
	end
	if C_Timer and C_Timer.After then C_Timer.After(6, ask) else ask() end
end)
