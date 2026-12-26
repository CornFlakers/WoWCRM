-- Bundled from WoW Utils by tools/sync_buffs.py. Edit WoW Utils, then sync; changes made here are overwritten.
-- The dungeon guide: what to do before, during and after a run, one step at a time.
-- No game API in this file.
local _, crm = ...
local ns = crm.BuffTool or { crm = crm }
crm.BuffTool = ns
local P = {}
ns.Steps = P

P.TITLE = { before = "Get ready", inside = "In the dungeon", after = "After the run" }
P.PART = { before = 1, inside = 2, after = 3 }
P.REPAIR = 50 -- percent: below this, repair first

-- Each step: key, title, text(s) (what to do now), done(s) (true when it is finished; nil for a step
-- only you can tick off). s: { missing = { names }, spend = text or nil, durability = percent or nil,
-- logging = true/false/nil, autoLog, logged }
P.LIST = {
	before = {
		{ key = "repair", title = "Repair your gear",
			text = function(s) return ("Your most worn item is at %d%%. Talk to a vendor with an anvil and click the repair button."):format(s.durability or 0) end,
			done = function(s) return not s.durability or s.durability >= P.REPAIR end },
		{ key = "talents", title = "Spend your talent points",
			text = function(s) return (s.spend or "") .. " Open your talent window to place them." end,
			done = function(s) return not s.spend end },
		{ key = "buffs", title = "Put your buffs on",
			text = function(s) return "Still missing: " .. table.concat(s.missing, ", ") .. ". Click their icons under \"buffs missing\". You can do this at the entrance, so they last longer." end,
			done = function(s) return #s.missing == 0 end },
		{ key = "enter", title = "Go into the dungeon", text = function(s)
			return s.autoLog and "Walk in. This guide goes on by itself, and the game starts recording your run."
				or "Walk in. Recording is off, so this run cannot be reviewed; type /crm buffs autolog to turn it on." end },
	},
	inside = {
		{ key = "recording", title = "Record the run",
			text = function(s) return s.autoLog and "The game is not recording. Type /combatlog." or "Recording is off. Type /crm buffs autolog if you want to review this run later." end,
			done = function(s) return s.logging ~= false end },
		{ key = "rebuff", title = "Keep your buffs on",
			text = function(s) return "Between fights, put these back on: " .. table.concat(s.missing, ", ") .. "." end,
			done = function(s) return #s.missing == 0 end },
		{ key = "finish", title = "Finish and leave", text = function(s)
			return s.logged and "Nothing else to do: play. When you walk out, the recording stops and the guide shows how to upload it." or "Nothing else to do: play." end },
	},
	after = {
		{ key = "upload", title = "Upload the recording", manual = true,
			text = function() return "On your PC, open the Archon App and choose \"Upload a Log\". Pick the newest WoWCombatLog file in World of Warcraft\\_forever_\\Logs, set it to Public or Unlisted, and upload. Then click Done here." end },
		{ key = "copy", title = "Copy the report's link", manual = true,
			text = function() return "The app opens your report when it is finished. Copy its web address. Then click Done here." end },
		{ key = "review", title = "See what to improve", manual = true,
			text = function() return "On your PC, double-click \"Review my log\", paste the address and press Enter. A page opens: start with number 1 on it. Then click Done here." end },
	},
}

-- Where you are. run: { part, ticked = { [key] = true } }. Returns { part, title, number, steps = { { key, title, state, text, manual } } },
-- state "done", "now" or "later"; .current is the step to do now, nil when all are done.
function P.Look(run, s)
	local list = P.LIST[run.part]
	if not list then return nil end
	local out = { part = run.part, title = P.TITLE[run.part], number = P.PART[run.part], steps = {} }
	for i, step in ipairs(list) do
		local done = run.ticked[step.key] or (step.done and step.done(s)) or false
		local e = { key = step.key, title = step.title, manual = step.manual, state = done and "done" or out.current and "later" or "now" }
		if e.state == "now" then e.text = step.text(s); out.current = e; out.at = i end
		out.steps[i] = e
	end
	return out
end

-- The next part when you go in or out. Coming out of a run that was not recorded leaves nothing to upload.
function P.Move(run, inside, logged)
	if inside then
		if run.part ~= "inside" then return { part = "inside", ticked = {} } end
	elseif run.part == "inside" then
		return logged and { part = "after", ticked = {} } or { part = nil, ticked = {} }
	end
	return run
end
