-- Bundled from WoW Utils by tools/sync_buffs.py. Edit WoW Utils, then sync; changes made here are overwritten.
-- Written by tools/update_data.py: what Wowhead's Forever tooltips say now, where it differs from Data.lua.
local _, crm = ...
local ns = crm.BuffTool or { crm = crm }
crm.BuffTool = ns
ns.Data.ApplyLive({ read = "December 25, 2026", items = {
	[3663] = { stats = { sta = 3 } }, -- Murloc Fin Soup
	[5527] = { stats = { sta = 5 } }, -- Goblin Deviled Clams
	[12451] = { level = 1 }, -- Juju Power
	[12460] = { level = 1 }, -- Juju Might
	[20748] = { stats = { heal = 30, mp5 = 15 } }, -- Brilliant Mana Oil
} })
