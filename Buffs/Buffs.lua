-- Bundled from WoW Utils by tools/sync_buffs.py. Edit WoW Utils, then sync; changes made here are overwritten.
-- The buff manager's thinking: for each buff group, are you covered, and if not, what is the
-- best thing you could use, and where is it? No game API in this file: Game.lua gathers the
-- state below and the UI shows the answer.
--
-- state:
--   class, level       "MAGE", 40
--   auras              { ["Arcane Intellect"] = true, ... }   buffs on you now
--   weapons            { [16] = { id, subclass, enchanted }, [17] = ... }   equipped weapons
--   tracking           { ["Find Herbs"] = true }   tracking that is on
--   known(name, id)    true when you have learned that spell
--   itemLevel(id)      the item's required level, or nil if the game has not said
--   itemSpell(id)      the buff name the item gives, or nil
--   stock              from Stock.Collect
--   recipe(id)         this character's own recipe for an item, { prof, reagents = { { id, n } } }, or nil
--   muted              { [groupKey] = true }
--   extras             include elixirs and scrolls
--
-- Each result: { group, status, pick, better, get, where }
--   status  "active"   you have it
--           "covered"  a buff that does the same job is on you
--           "ready"    missing, and you can fix it now (in your bags, or a spell you know)
--           "make"     missing, and you know the recipe and have the materials for the best you can have
--           "elsewhere" missing, and the best you own is in your bank or on another character
--           "get"      missing, and you own nothing for it: see .get for what to go and get
--           "muted"    you asked not to be reminded
local _, crm = ...
local ns = crm.BuffTool or { crm = crm }
crm.BuffTool = ns
local D, Stock, Spec = ns.Data, ns.Stock, ns.Spec
local B = {}
ns.Buffs = B

-- What an option is worth to you. Options with stats are scored with your spec's weights
-- (Spec.lua); every Well Fed food is worth a little even with no useful stat, for its 5% more
-- experience from kills. Others (class spells, tracking) rank by their tier or level.
local function raw(o, state)
	if o.stats and state.weights then return Spec.Score(o.stats, state.weights) end
	return nil
end
local function value(o, g, state)
	local v = raw(o, state)
	if v == nil then return o.tier or o.level or 0 end
	if g.food then v = v + 0.5 end
	return v
end
B.Value = value

-- Does this option suit this character at all (ignoring level and whether it is owned)?
local function suits(o, g, state)
	if o.classes and not o.classes[state.class] then return false end
	if not g.food then
		local v = raw(o, state)
		if v ~= nil and v <= 0 then return false end -- a stat your spec has no use for
	end
	if g.kind == "weapon" and o.weapon then
		local w = state.weapons and state.weapons[g.slot]
		local edge = w and w.subclass and D.WEAPON[w.subclass]
		if edge and edge ~= o.weapon then return false end
	end
	return true
end

local function levelOf(o, state)
	if o.item and state.itemLevel then
		local ok, v = pcall(state.itemLevel, o.item)
		if ok and tonumber(v) then return tonumber(v) end
	end
	return o.level or 1
end

-- The buff names that count for this group: its own, its spells', its items' use effects.
function B.AuraNames(g, state)
	local names = {}
	for _, n in ipairs(g.auras or {}) do names[n] = true end
	for _, o in ipairs(g.options) do
		if o.spell then names[o.spell] = true end
		if o.item and not g.food and state.itemSpell then
			local ok, n = pcall(state.itemSpell, o.item)
			if ok and type(n) == "string" and n ~= "" then names[n] = true end
		end
	end
	return names
end

local function anyAura(names, auras)
	for n in pairs(names) do if auras[n] then return n end end
end

-- Is this group relevant to this character at all? Returns false to leave it out entirely.
B.RELEVANT = 10 -- an extra must be worth this much to your spec (its best version) to be listed

local function applies(g, state)
	if g.classes and not g.classes[state.class] then return false end
	if g.logsOnly or g.optional and not state.extras then return false end
	if g.combat and state.resting then return false end
	if g.goals and not g.goals[state.goal or "raid"] then return false end
	if g.optional and state.weights then
		local best = 0
		for _, o in ipairs(g.options) do
			if not (o.classes and not o.classes[state.class]) and (o.level or 1) <= (state.level or 1) then
				best = math.max(best, raw(o, state) or 0)
			end
		end
		if best < B.RELEVANT then return false end
	end
	if g.kind == "weapon" then
		local w = state.weapons and state.weapons[g.slot]
		if not w or not w.id then return false end
		-- ranged weapons, wands and fishing poles take no stone or oil; unknown kinds get the benefit of the doubt
		if w.subclass ~= nil and not D.WEAPON[w.subclass] then return false end
	end
	if g.kind == "tracking" then
		for _, o in ipairs(g.options) do if state.known(o.spell, o.id) then return true end end
		return false
	end
	return true
end

local function isActive(g, state)
	if g.kind == "weapon" then
		return state.weapons[g.slot].enchanted and true or false
	end
	if g.kind == "tracking" then
		for _, o in ipairs(g.options) do
			if state.tracking[o.spell] or state.auras[o.spell] then return true end
		end
		return false
	end
	return anyAura(B.AuraNames(g, state), state.auras) ~= nil
end

-- The best option for your spec and level, and the best one a tier below it: usually far
-- cheaper and easier to get for nearly the same benefit. fits: options that suit you, best first.
-- Options worth exactly the same are one tier; within it, what your own characters have or can
-- make comes first (state.access: lower is easier), then the lower price (state.price).
local function pickTiers(fits, g, state)
	local tiers = {}
	for _, o in ipairs(fits) do
		local v = raw(o, state)
		if (v == nil or v > 0) and not o.bop then
			v = value(o, g, state)
			local t = tiers[#tiers]
			if not t or t.v ~= v then
				if #tiers == 2 then break end
				t = { v = v }
				tiers[#tiers + 1] = t
			end
			t[#t + 1] = o
		end
	end
	local function easiest(t)
		if not t then return nil end
		local best, ba, bp
		for _, o in ipairs(t) do
			local a = o.item and state.access and state.access(o.item) or 0
			local p = o.item and #t > 1 and state.price and state.price(o.item) or math.huge
			if not best or a < ba or (a == ba and p < bp) then best, ba, bp = o, a, p end
		end
		return best
	end
	return easiest(tiers[1]), easiest(tiers[2])
end

local function fitting(options, g, state)
	local fits = {}
	for _, o in ipairs(options) do
		if suits(o, g, state) and levelOf(o, state) <= (state.level or 1) then fits[#fits + 1] = o end
	end
	table.sort(fits, function(a, b)
		local ta, tb = value(a, g, state), value(b, g, state)
		if ta ~= tb then return ta > tb end
		if (a.level or 0) ~= (b.level or 0) then return (a.level or 0) > (b.level or 0) end
		return (a.item or 0) < (b.item or 0)
	end)
	return fits
end

-- Best and one tier below for a group, whatever is on you now. nil when it is not for you.
function B.Picks(g, state)
	if not state.spec then state.spec = Spec.Resolve(state) end
	if not state.weights then state.weights = state.spec.weights end
	if not applies(g, state) then return nil end
	return pickTiers(fitting(g.options, g, state), g, state)
end

-- Can this character craft it now? Returns a pick whose where is the materials: { option, prof, mats, rank,
-- where }, or nil. rank: Stock.BAGS when all of it is in your bags, Stock.BANK when some is in your bank.
function B.Craft(o, state)
	local rec = o.item and state.recipe and state.recipe(o.item)
	if not rec or #rec.reagents == 0 then return nil end
	local c = { option = o, prof = rec.prof, mats = {}, rank = Stock.BAGS, craft = true }
	for _, m in ipairs(rec.reagents) do
		local bags, all = 0, 0
		for _, f in ipairs(Stock.Find(state.stock, m[1])) do
			if f.rank == Stock.BAGS then bags = bags + f.n end
			if f.rank <= Stock.BANK then all = all + f.n end
		end
		if all < m[2] then return nil end
		if bags < m[2] then c.rank = Stock.BANK end
		local name = state.itemName and state.itemName(m[1])
		if type(name) ~= "string" or name == "" then name = D.MATS[m[1]] and D.MATS[m[1]].name or "item " .. m[1] end
		c.mats[#c.mats + 1] = ("%d %s"):format(m[2], name)
	end
	return c
end

-- "1 Dense Stone, in your bags"
function B.CraftText(c)
	return table.concat(c.mats, ", ") .. (c.rank == Stock.BAGS and ", in your bags" or ", from your bank")
end

function B.EvaluateGroup(g, state)
	if not applies(g, state) then return nil end
	local r = { group = g }
	if isActive(g, state) then r.status = "active"; return r end
	for _, n in ipairs(g.blockedBy or {}) do
		if state.auras[n] then r.status = "covered"; r.coveredBy = n; return r end
	end

	-- every option that suits you and your level, best first; for food, also any other
	-- Well Fed food in your bags that the catalog does not know
	local options = g.options
	if g.food and state.extraFoods and #state.extraFoods > 0 then
		local known, all = {}, {}
		for _, o in ipairs(g.options) do known[o.item] = true; all[#all + 1] = o end
		for _, o in ipairs(state.extraFoods) do if not known[o.item] then all[#all + 1] = o end end
		options = all
	end
	local fits = fitting(options, g, state)
	local function tier(o) return value(o, g, state) end
	r.best, r.budget = pickTiers(fits, g, state)

	-- the best one you can use right now, and the best one you own anywhere
	local now, owned
	for _, o in ipairs(fits) do
		local cand
		if o.spell then
			if state.known(o.spell, o.id) then cand = { option = o, rank = Stock.BAGS, spell = true } end
		else
			local found = Stock.Find(state.stock, o.item)
			if #found > 0 then
				table.sort(found, function(a, b) if a.rank ~= b.rank then return a.rank < b.rank end return a.n > b.n end)
				cand = { option = o, rank = found[1].rank, where = found }
			end
		end
		if cand then
			if not owned then owned = cand end
			if cand.rank == Stock.BAGS and not now then now = cand end
		end
	end

	if now then
		r.status, r.pick = "ready", now
		if owned ~= now and tier(owned.option) > tier(now.option) then r.better = owned end
	elseif owned then
		-- nothing usable now: the nearest place first, then the best item there
		local best = owned
		for _, o in ipairs(fits) do
			local found = (not o.spell) and Stock.Find(state.stock, o.item) or {}
			for _, f in ipairs(found) do
				if f.rank < best.rank then
					table.sort(found, function(a, b) if a.rank ~= b.rank then return a.rank < b.rank end return a.n > b.n end)
					best = { option = o, rank = f.rank, where = found }
					break
				end
			end
		end
		r.status, r.pick = "elsewhere", best
		if best ~= owned and tier(owned.option) > tier(best.option) then r.better = owned end
	else
		r.status = "get"
	end
	-- the best you can craft yourself, when that beats what you hold
	local craft
	for _, o in ipairs(fits) do craft = craft or B.Craft(o, state) end
	if craft then
		local v = tier(craft.option)
		if r.status == "ready" then
			-- a stone or oil takes a moment to make; food needs a fire, so what is in your bags stays the pick
			if v > tier(r.pick.option) * 1.1 then
				if g.kind == "weapon" and craft.rank == Stock.BAGS then r.status, r.pick, r.better = "make", craft, nil
				elseif not r.better or v > tier(r.better.option) then r.better = craft end
			end
		elseif r.status == "get" and g.optional then
			r.get, r.verb = craft.option, "Make" -- extras belong on the "worth getting" list
		elseif r.status == "get" or v > tier(r.pick.option) or v == tier(r.pick.option) and craft.rank < r.pick.rank then
			if r.better and tier(r.better.option) <= v then r.better = nil end
			r.status, r.pick = "make", craft
		end
	end
	-- what to go and get: the best thing for your level that you do not have
	if not r.get and (r.status == "get" or r.better == nil) then
		-- for food, the dishes your spec's guide names come first, best of them first
		local order = fits
		local listed = g.food and state.spec and state.spec.foods
		if listed then
			local named = {}
			for _, id in ipairs(listed) do named[id] = true end
			order = {}
			for _, o in ipairs(fits) do if named[o.item] then order[#order + 1] = o end end
			for _, o in ipairs(fits) do if not named[o.item] then order[#order + 1] = o end end
		end
		for _, o in ipairs(order) do
			if not (r.pick and r.pick.option == o) and not o.bop then
				local mine = o.spell and state.known(o.spell, o.id) or (o.item and #Stock.Find(state.stock, o.item) > 0)
				-- an upgrade is only worth going for when it is clearly better (10% or more)
				if not mine and not o.talent and (not r.pick or tier(o) > tier(r.pick.option) * 1.1) then
					r.get = o
					break
				end
			end
		end
	end
	if state.muted and state.muted[g.key] then r.status = "muted" end
	return r
end

-- Two groups that cannot be combined (a Strength elixir and a Strength scroll). With one on, the
-- other counts as covered. With neither, only the better choice is suggested: what you can use
-- now before what is elsewhere, before what you would have to get; then whichever gives more.
local NEAR = { ready = 4, make = 3, elsewhere = 2, get = 1 }
local function eitherOr(a, b, state)
	if a.status == "muted" or b.status == "muted" then return end
	if a.status == "active" or b.status == "active" then
		local on, off = a, b
		if a.status ~= "active" then on, off = b, a end
		if off.status ~= "active" then off.status, off.coveredBy, off.get, off.better = "covered", on.group.label, nil, nil end
		return
	end
	local na, nb = NEAR[a.status], NEAR[b.status]
	if not na or not nb then return end -- one is covered by a class buff: the other stands alone
	local function best(r)
		local o = r.pick and r.pick.option or r.get
		return o and value(o, r.group, state) or 0
	end
	local win, lose = a, b
	if nb > na or (nb == na and best(b) > best(a)) then win, lose = b, a end
	-- something clearly better to go and get may stay on the shopping list
	if lose.status == "get" and win.status ~= "get" and best(lose) > best(win) * 1.1 then return end
	lose.status, lose.insteadUse, lose.get, lose.better = "covered", win.group.label, nil, nil
end

-- The keys of the groups that o (from g) cannot be combined with.
function B.Conflicts(g, o)
	local out = {}
	for _, k in ipairs(g.eitherOr or {}) do out[#out + 1] = k end
	for _, k in ipairs(o and o.eitherOr or {}) do out[#out + 1] = k end
	return out
end

function B.Evaluate(state, groups)
	if not state.spec then state.spec = Spec.Resolve(state) end
	if not state.weights then state.weights = state.spec.weights end
	local out, byKey = {}, {}
	for _, g in ipairs(groups or D.GROUPS) do
		local r = B.EvaluateGroup(g, state)
		if r then out[#out + 1] = r; byKey[g.key] = r end
	end
	-- questing: an extra that nobody of yours has or can make is not worth chasing
	if state.goal == "quest" and state.access then
		for _, r in ipairs(out) do
			if r.group.optional and r.get and r.get.item and state.access(r.get.item) > 1 then r.get = nil end
		end
	end
	for _, r in ipairs(out) do
		for _, k in ipairs(B.Conflicts(r.group, r.pick and r.pick.option or r.get)) do
			if byKey[k] then eitherOr(r, byKey[k], state) end
		end
	end
	return out
end

-- ---------------------------------------------------------------- cures
-- What you have against disease, poison, bleeds and curses, and what to make or learn next.
-- state also has: learned(id) (this character knows the recipe), maker(id), firstAid (skill, or nil when unknown),
-- debuffs = { { name, type, left (seconds, nil when unknown) }, ... }
-- Returns { { cure, have = option, where, spell, now = result while you are afflicted,
--             make = option you can craft that beats what you have, learn = option, need = skill still missing }, ... }
B.WORTH = 15 -- seconds: shorter ones are gone before you have found the button
function B.Cures(state)
	local out, level = {}, state.level or 1
	for _, c in ipairs(D.CURES) do
		local e = { cure = c }
		local function usable(o)
			if (o.level or 1) > level then return false end
			return not (o.skill and state.firstAid and state.firstAid < o.skill)
		end
		for _, s in ipairs(c.spells or {}) do
			if state.known(s[1], s[2]) then e.have = e.have or { spell = s[1], id = s[2], upto = 99 }; e.spell = true end
		end
		-- the strongest one in your bags, leaving the costly potions for last
		local away
		for _, o in ipairs(c.items) do
			local found = usable(o) and Stock.Find(state.stock, o.item) or {}
			if #found > 0 then
				if found[1].rank == Stock.BAGS then
					if not e.have then e.have, e.where = o, found end
				elseif not away then away = { option = o, where = found } end
			end
		end
		e.away = not e.have and away or nil
		local cover = e.have and e.have.upto or 0
		for _, o in ipairs(c.items) do
			local how = D.HOW[o.item]
			if how and how.prof == "First Aid" and o.upto > cover and cover < level + 3 and usable(o) then
				if state.learned and state.learned(o.item) then
					e.make = e.make or o
				elseif not e.make then
					-- the weakest that covers enemies of your level, or the strongest there is
					if not e.learn or o.upto >= level then e.learn = o end
				end
			end
		end
		e.firstAid = state.firstAid
		e.need = e.learn and state.firstAid and state.firstAid < D.HOW[e.learn.item].skill and D.HOW[e.learn.item].skill or nil
		e.from = e.learn and state.maker and state.maker(e.learn.item) or nil

		for _, d in ipairs(state.debuffs or {}) do
			if d.type == c.type and not e.now and (d.left == nil or d.left > B.WORTH) then
				local r = { group = { key = c.key, label = c.type .. ": " .. d.name, kind = "cure", options = c.items } }
				if e.have then r.status, r.pick = "ready", { option = e.have, where = e.where, spell = e.spell }
				elseif e.away then r.status, r.pick = "elsewhere", e.away
				else r.status, r.get, r.verb = "get", e.make or e.learn or c.items[#c.items], e.make and "Make" or e.learn and "Learn" or "Get" end
				e.now = r
			end
		end
		out[#out + 1] = e
	end
	return out
end

-- What to keep in stock against one kind (an entry of D.CURES): best = the weakest that covers enemies of
-- your level; budget = the strongest that one of yours can make, when it still covers most of them.
-- Nothing when you have a spell for it.
B.COVERS = 15 -- levels an item may fall short and still be worth carrying
function B.CureStock(c, state, canMake)
	for _, s in ipairs(c.spells or {}) do if state.known(s[1], s[2]) then return nil end end
	local level, best, budget = state.level or 1, nil, nil
	for _, o in ipairs(c.items) do
		if (o.level or 1) <= level and not (o.skill and (state.firstAid or 0) < o.skill) then
			local aid = D.HOW[o.item] and D.HOW[o.item].prof == "First Aid"
			if aid and (not best or o.upto >= level) then best = o end
			if not budget and o.upto >= level - B.COVERS and canMake(o.item) then budget = o end
		end
	end
	return best or budget, budget ~= best and budget or nil
end

-- What of that belongs with the reminders: what is on you now, first; and, last, a cure to make or
-- learn when you carry none at all.
function B.CureResults(cures, state)
	local first, last = {}, {}
	local muted = state.muted or {}
	for _, e in ipairs(cures) do
		if not muted[e.cure.key] then
			if e.now then first[#first + 1] = e.now
			elseif e.cure.nag and state.extras and not e.have and (e.make or e.learn) then
				last[#last + 1] = { group = { key = e.cure.key, label = e.cure.label, kind = "cure", optional = true, options = e.cure.items },
					status = "get", get = e.make or e.learn, verb = e.make and "Make" or "Learn" }
			end
		end
	end
	return first, last
end

function B.CureText(e)
	local s
	local function upto(o) return o.upto < 99 and (" (up to level %d)"):format(o.upto) or "" end
	if e.spell then s = "you can cast " .. e.have.spell
	elseif e.have then s = ("%s in your bags%s"):format(e.have.name, upto(e.have))
	elseif e.away then s = ("%s is in %s"):format(e.away.option.name, Stock.Describe(e.away.where, 1))
	else s = "nothing" end
	if e.make then s = s .. (". Make: %s%s"):format(e.make.name, upto(e.make)) end
	if e.learn then
		s = s .. (". Learn: %s%s, First Aid %d%s"):format(e.learn.name, upto(e.learn), D.HOW[e.learn.item].skill,
			e.need and (", you have %d"):format(math.floor(e.firstAid or 0)) or "")
		if e.from then s = s .. "; " .. e.from .. " can make it" end
	end
	return s
end

-- ---------------------------------------------------------------- your own buffs in a fight
-- The game can hide which buffs are on you during a fight. So what was on as it began, and until
-- when, is remembered, and your own casts after that are counted.
-- Returns { { spell, id, names, on, ends, lasts, must }, ... }. lasts: { [spell] = seconds }, kept between looks.
function B.Watch(results, state, lasts)
	local out, times = {}, state.auraTimes or {}
	for _, r in ipairs(results) do
		local g = r.group
		if g.classes and g.kind == "aura" and (r.status == "active" or r.status == "ready") then
			local spell
			for _, o in ipairs(g.options) do
				if o.spell and state.known(o.spell, o.id) and (state.auras[o.spell] or not spell) then spell = o end
			end
			if spell and (r.status == "active" or g.combat) then
				local w = { spell = spell.spell, id = spell.id, names = B.AuraNames(g, state), must = g.combat }
				B.WatchAuras({ w }, state.auras, times, lasts)
				w.lasts = lasts[w.spell] or g.lasts
				if w.must or w.ends then out[#out + 1] = w end
			end
		end
	end
	return out
end

-- The buffs could be read: take them as they are.
function B.WatchAuras(watch, auras, times, lasts)
	for _, w in ipairs(watch) do
		w.on, w.ends = false, nil
		for n in pairs(w.names) do
			if auras[n] then
				w.on = true
				local t = times[n]
				if t then w.ends = math.max(w.ends or 0, t.ends); lasts[n] = t.lasts; w.lasts = t.lasts end
			end
		end
		if not w.on and w.seen then w.ends = 0 end -- it was on and is not now
		w.seen = w.seen or w.on
	end
end

-- You cast something.
function B.WatchCast(watch, name, now)
	for _, w in ipairs(watch) do
		if w.names[name] then w.on, w.seen, w.ends = true, true, w.lasts and now + w.lasts or nil end
	end
end

-- What to put back up now.
function B.Due(watch, now)
	local out = {}
	for _, w in ipairs(watch) do
		if (w.must and not w.on) or (w.ends and now >= w.ends) then out[#out + 1] = w end
	end
	return out
end

-- The reminders that belong on screen: missing buffs you can fix now, and missing core buffs
-- that you can craft or whose item is in your bank or on another character. Extras only when in your bags.
function B.Reminders(results)
	local out = {}
	for _, r in ipairs(results) do
		if r.status == "ready" or ((r.status == "elsewhere" or r.status == "make") and not r.group.optional) then out[#out + 1] = r end
	end
	return out
end

-- The "what to go and get" list.
function B.Shopping(results)
	local out = {}
	for _, r in ipairs(results) do
		if r.get and r.status ~= "muted" and r.status ~= "covered" then out[#out + 1] = r end
	end
	return out
end

-- "Mithril Head Trout (+20 Attack Power)"
local function optionName(o)
	if o.spell then return o.spell end
	local stats = o.stats and Spec.StatText(o.stats) or ""
	if stats ~= "" and not (o.stats.wdmg and o.stats.wdmg < 1) and not o.stats.poison and not o.stats.imbue then
		return o.name .. " (" .. stats .. ")"
	end
	if o.stats and o.stats.mcrit then return o.name .. " (+" .. o.stats.mcrit .. "% melee crit)" end
	return o.name
end
B.OptionName = optionName

-- One line of text for a result.
function B.Describe(r)
	local g, p = r.group, r.pick
	if r.status == "active" then return g.label .. ": active" end
	if r.verb and r.get and r.status == "get" then return ("%s: %s %s"):format(g.label, r.verb:lower(), optionName(r.get)) end
	if r.insteadUse then return g.label .. ": does not combine with " .. r.insteadUse .. ", the better choice now" end
	if r.status == "covered" then return g.label .. ": covered by " .. r.coveredBy end
	if r.status == "muted" then return g.label .. ": muted" end
	if r.status == "ready" then
		local s
		if p.spell then s = "cast " .. optionName(p.option)
		else s = "use " .. optionName(p.option) .. " (" .. Stock.Describe(p.where, 2) .. ")" end
		if r.better and r.better.craft then s = s .. "; better: make " .. optionName(r.better.option) .. " (" .. B.CraftText(r.better) .. ")"
		elseif r.better then s = s .. "; better: " .. optionName(r.better.option) .. (r.better.where and (" in " .. Stock.Describe(r.better.where, 1)) or "") end
		return g.label .. " missing: " .. s
	end
	if r.status == "make" then
		return ("%s missing: make %s with %s (%s)"):format(g.label, optionName(p.option), p.prof, B.CraftText(p))
	end
	if r.status == "elsewhere" then
		return g.label .. " missing: " .. optionName(p.option) .. " is in " .. Stock.Describe(p.where, 2)
	end
	return g.label .. " missing: nothing for it in your bags, bank or other characters"
end

-- "Best: X (about 12g); one tier below: Y (about 3g)", or nil when there is nothing to choose.
-- money(id) gives a price as text, or nil when it is not known.
function B.Choices(r, money)
	if not r.best or r.best.spell then return nil end
	local function one(o)
		local m = money and o.item and money(o.item)
		return optionName(o) .. (m and (", about " .. m) or "")
	end
	local s = "Best: " .. one(r.best)
	if r.budget and not r.budget.spell then s = s .. ". One tier below: " .. one(r.budget) end
	return s .. "."
end

-- ---------------------------------------------------------------- the path to a full set
-- Everything worth having for your goal, and how close you are.
-- state also has: goal ("quest", "dungeon" or "raid"), maxLevel, maker(id) (who of yours can make it), price(id)
-- Raids and dungeons follow the logs: what at least a third (raids) or a fifth (dungeons, where
-- people use far less) of the players like you have on. Questing has no logs, so it is the best for your
-- level by stats, leaving out extras that nobody of yours has or can make.
-- Returns { goal, of, whose, ready, list = { { option, name, n, status, who, level, alts = { names } } } }
--   status: "have", "make" (who), "level" (at which level), "earn" (binds to you), "buy", "other" (not in the catalog)
function B.Path(state)
	if not state.spec then state.spec = Spec.Resolve(state) end
	if not state.weights then state.weights = state.spec.weights end
	local goal = state.goal or "quest"
	local out = { goal = goal, ready = 0, list = {} }
	local byKey = {}
	local function add(key, o, n, name)
		local e = byKey[key]
		if e then
			if o ~= e.option then e.alts[#e.alts + 1] = name or o.name end
			return
		end
		e = { option = o, name = name or o.name, n = n, alts = {} }
		byKey[key] = e
		out.list[#out.list + 1] = e
		if not o then e.status = "other"; return end
		if #Stock.Find(state.stock, o.item) > 0 then e.status = "have"
		else
			local who = state.maker and state.maker(o.item)
			if who then e.status, e.who = "make", who
			elseif o.bop then e.status = "earn"
			else e.status = "buy" end
		end
		if levelOf(o, state) > (state.level or 1) then e.level = levelOf(o, state) end
		if e.status == "have" or e.status == "make" then out.ready = out.ready + 1 end
	end

	-- the best food giving that stat, easiest to come by first
	local atMax = setmetatable({ level = math.max(state.maxLevel or 60, state.level or 1) }, { __index = state })
	local foodGroup = D.Group("food")
	local function food(stat)
		local list = {}
		for _, o in ipairs(foodGroup.options) do if o.stats[stat] then list[#list + 1] = o end end
		return (pickTiers(fitting(list, foodGroup, atMax), foodGroup, atMax))
	end

	if goal ~= "quest" then
		local s, whose = Spec.Top(state.spec, goal)
		if s then
			out.of, out.whose = s.n, whose
			local share = goal == "raid" and 3 or 5
			local rows = {}
			for id, n in pairs(s.items) do
				local g, o = D.GroupOf(id)
				if g and n * share >= s.n and suits(o, g, state) then
					rows[#rows + 1] = { key = g.key == "offhand" and "weapon" or g.key, o = o, n = n, name = o.name }
				end
			end
			local ate, most = 0, nil
			for k, n in pairs(s.food) do
				ate = ate + n
				if food(k) and (not most or n > s.food[most] or (n == s.food[most] and k < most)) then most = k end
			end
			-- the food most of your spec eats; when the numbers are other specs' too, your own best
			local o = most and (whose == "of your spec" and food(most) or (B.Picks(foodGroup, atMax)))
			if o and ate * share >= s.n then rows[#rows + 1] = { key = "food", o = o, n = ate, name = o.name } end
			for _, x in ipairs(s.other) do if x[2] * share >= s.n then rows[#rows + 1] = { key = x[1], n = x[2], name = x[1] } end end
			table.sort(rows, function(a, b) if a.n ~= b.n then return a.n > b.n end return a.name < b.name end)
			for _, r in ipairs(rows) do add(r.key, r.o, r.n, r.name) end
		end
	end
	-- what is worth having everywhere, and all there is for questing
	for _, g in ipairs(D.GROUPS) do
		local basic = g.key == "weapon" or g.key == "food"
		if basic and not byKey[g.key] or goal == "quest" and g.optional then
			local st = goal == "quest" and state or atMax
			local best, budget = B.Picks(g, st)
			local function near(o) return o and o.item and (not state.access or state.access(o.item) < 2) end
			if best and best.item then
				if not near(best) then best = near(budget) and budget or basic and (budget and budget.item and budget or best) or nil end
				local clash = false
				for _, k in ipairs(best and B.Conflicts(g, best) or {}) do if byKey[k] then clash = true end end
				for k in pairs(byKey) do
					local other = D.Group(k)
					for _, c in ipairs(other and B.Conflicts(other, byKey[k].option) or {}) do if c == g.key then clash = true end end
				end
				if best and not clash then add(g.key, best) end
			end
		end
	end
	return out
end

-- "one of yours can make it: Eila Ments", with a price where that helps
function B.PathText(e, level, money)
	local s
	if e.status == "have" then s = "you have it"
	elseif e.status == "make" then s = e.who .. " can make it"
	elseif e.status == "earn" then s = "earn it yourself (it binds to you)"
	elseif e.status == "buy" then
		local m = money and money(e.option.item)
		s = m and ("buy it, about " .. m) or "buy it, or learn to make it"
	else s = "not in this list's catalog yet" end
	if e.level then s = s .. ("; usable at level %d"):format(e.level) end
	if #e.alts > 0 then s = s .. ". Or: " .. table.concat(e.alts, ", ", 1, math.min(2, #e.alts)) end
	return s
end

-- One line for the shopping list: what, and roughly where to get it.
function B.DescribeGet(r)
	local o = r.get
	if o.spell then
		return ("%s: train %s at your class trainer (from about level %d)"):format(r.group.label, o.spell, o.level or 1)
	end
	return ("%s: %s - %s"):format(r.group.label, optionName(o), o.source or "Auction House")
end

-- The slash text a secure button runs for a result, or nil when nothing can be clicked.
-- Items go through /use with the item id; weapon items are then put on the weapon slot.
-- For something to make, it opens that profession's window.
function B.Macro(r)
	if r.status == "make" and r.pick then return "/cast " .. r.pick.prof end
	if r.status ~= "ready" or not r.pick then return nil end
	local o = r.pick.option
	if o.spell then
		if r.group.kind == "tracking" then return "/cast " .. o.spell end
		return "/cast [target=player] " .. o.spell
	end
	if r.group.kind == "cure" then return ("/use [target=player] item:%d"):format(o.item) end
	if r.group.kind == "weapon" then
		return ("/use item:%d\n/use %d"):format(o.item, r.group.slot)
	end
	return ("/use item:%d"):format(o.item)
end
