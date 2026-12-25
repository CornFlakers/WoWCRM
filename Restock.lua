-- Keeps your characters stocked with consumables: works out what each one is short of, and which
-- of your characters should mail, craft, gather or buy it. No game API in this file: Warband.lua
-- gathers what it needs.
--
-- Jobs are worked out afresh from what everyone holds, so nothing has to be ticked off: once an
-- item is crafted, the job becomes "mail it"; once it is mailed, the job is gone.
--
-- ctx:
--   chars    { [guid] = { name, skills = { [prof] = level }, learned = { [recipeID] = true }, stock = { [itemID] = n } } }
--   targets  { [guid] = { [itemID] = { qty } } }    what each character wants to hold
--   recipes  { [itemID] = { { id, prof, qty, reagents = { { id, n } } }, ... } }
--   gather(id)  the profession that gathers it and the skill it takes, or nil
--   vendor(id)  true when vendors sell it
--   profOf(id)  the profession that makes it, when known
-- A job: { id, who, kind, item, qty, dest, prof, recipe, mats, note }
--   kind  "mail" (who holds it, dest needs it), "craft", "gather", "vendor", "get" (farm or buy), "buy"
local _, ns = ...
local R = {}
ns.Restock = R

R.LOG_MAX = 50
R.CHOICES = { "auto", "best", "cheaper", "off" }

-- Skill needed to pick each herb, and to mine the stones and ores that recipes use.
R.GATHER_SKILL = {
	[765] = 1, [2447] = 1, [2449] = 15, [785] = 50, [2450] = 70, [2452] = 70, [3820] = 85, [2453] = 100, [3355] = 115,
	[3369] = 120, [3356] = 125, [3357] = 150, [3818] = 160, [3821] = 170, [3358] = 185, [3819] = 195, [4625] = 205,
	[8831] = 210, [8836] = 220, [8838] = 230, [8839] = 235, [8845] = 245, [8846] = 250, [13464] = 260, [13463] = 270,
	[13465] = 280, [13466] = 285, [13467] = 290,
	[2835] = 1, [2770] = 1, [2836] = 65, [2771] = 65, [2838] = 125, [2772] = 125, [7912] = 175, [3858] = 175,
	[12365] = 245, [10620] = 245,
}

local function sortedKeys(t)
	local keys = {}
	for k in pairs(t) do keys[#keys + 1] = k end
	table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
	return keys
end

-- Which of the choices to stock. auto: the best when your characters have it or can make it, else
-- the cheaper one when they can, else the cheaper one from the auction house.
function R.Choose(choice, best, budget, canGet)
	if choice == "off" or not best then return nil end
	if choice == "best" or not budget then return best end
	if choice == "cheaper" then return budget end
	if canGet(best.item) then return best end
	return budget
end

-- Your characters in order of who should do a job that needs a profession: dest itself, then the most skilled.
local function bestAt(ctx, order, prof, dest, able)
	local pick, most
	for _, g in ipairs(order) do
		local c = ctx.chars[g]
		local skill = c.skills and c.skills[prof] or 0
		if able(c, skill) then
			if g == dest then return g, skill end
			if not pick or skill > most then pick, most = g, skill end
		end
	end
	return pick, most
end

function R.Plan(ctx)
	local order = sortedKeys(ctx.chars)
	local jobs, byKey, pool = {}, {}, {}

	local function job(who, kind, item, qty, dest, extra)
		local key = table.concat({ who, kind, item, dest }, "|")
		local j = byKey[key]
		if j then
			j.qty = j.qty + qty
		else
			j = { id = key, who = who, kind = kind, item = item, qty = qty, dest = dest }
			for k, v in pairs(extra or {}) do j[k] = v end
			byKey[key] = j
			jobs[#jobs + 1] = j
		end
		return j
	end

	-- What each character wants to keep is set aside first, so nobody gives away their own supply.
	local short = {}
	for _, g in ipairs(order) do
		pool[g] = {}
		for id, n in pairs(ctx.chars[g].stock or {}) do pool[g][id] = n end
	end
	for _, g in ipairs(order) do
		local want = ctx.targets[g] or {}
		for _, id in ipairs(sortedKeys(want)) do
			local target = want[id].qty
			local have = math.min(pool[g][id] or 0, target)
			pool[g][id] = (pool[g][id] or 0) - have
			-- top up at half or less, so that using one potion does not make a job
			if have <= target / 2 and target > 0 then short[#short + 1] = { who = g, item = id, qty = target - have } end
		end
	end

	local supply
	supply = function(dest, item, qty, depth, making)
		local own = math.min(pool[dest][item] or 0, qty)
		if own > 0 then pool[dest][item] = pool[dest][item] - own; qty = qty - own end
		if qty <= 0 then return end

		if ctx.vendor(item) then job(dest, "vendor", item, qty, dest); return end
		for _, g in ipairs(order) do
			local n = g ~= dest and math.min(pool[g][item] or 0, qty) or 0
			if n > 0 then
				pool[g][item] = pool[g][item] - n
				qty = qty - n
				job(g, "mail", item, n, dest)
				if qty <= 0 then return end
			end
		end

		-- someone who knows a recipe for it
		if depth < 3 and not making[item] then
			for _, rec in ipairs(ctx.recipes[item] or {}) do
				local maker = bestAt(ctx, order, rec.prof, dest, function(c) return c.learned and c.learned[rec.id] end)
				if maker then
					local times = math.ceil(qty / math.max(1, rec.qty or 1))
					local j = job(maker, "craft", item, qty, dest, { prof = rec.prof, recipe = rec.id, mats = {} })
					making[item] = true
					for _, m in ipairs(rec.reagents) do
						local need = m[2] * times
						local held = math.min(pool[maker][m[1]] or 0, need)
						local line
						for _, x in ipairs(j.mats) do if x.id == m[1] then line = x end end
						if not line then line = { id = m[1], need = 0, have = 0 }; j.mats[#j.mats + 1] = line end
						line.need, line.have = line.need + need, line.have + held
						supply(maker, m[1], need, depth + 1, making)
					end
					making[item] = nil
					return
				end
			end
		end

		-- a material someone can gather
		local prof, skill = ctx.gather(item)
		if prof then
			local who = bestAt(ctx, order, prof, dest, function(_, s) return s > 0 and s >= (skill or 0) end)
			if who then job(who, "gather", item, qty, dest, { prof = prof }); return end
			local near, has = bestAt(ctx, order, prof, nil, function(_, s) return s > 0 end)
			job(dest, "get", item, qty, dest, { prof = prof, note = near
				and ("%s has %s %d; this needs %d."):format(ctx.chars[near].name, prof, has, skill or 1)
				or ("None of your characters has %s."):format(prof) })
			return
		end
		if depth > 1 then job(dest, "get", item, qty, dest); return end

		-- a consumable nobody can make
		local makes = ctx.profOf(item)
		local near = makes and bestAt(ctx, order, makes, nil, function(_, s) return s > 0 end)
		job(dest, "buy", item, qty, dest, { prof = makes, note = near
			and ("%s has %s but does not know this recipe yet."):format(ctx.chars[near].name, makes)
			or makes and ("None of your characters has %s."):format(makes) or nil })
	end
	for _, s in ipairs(short) do supply(s.who, s.item, s.qty, 1, {}) end

	for _, j in ipairs(jobs) do
		if j.kind == "craft" then
			j.ready = true
			for _, m in ipairs(j.mats) do if m.have < m.need then j.ready = false end end
		end
	end
	local RANK = { mail = 1, craft = 2, gather = 3, vendor = 4, get = 5, buy = 6 }
	table.sort(jobs, function(a, b)
		if RANK[a.kind] ~= RANK[b.kind] then return RANK[a.kind] < RANK[b.kind] end
		if (a.ready or false) ~= (b.ready or false) then return a.ready or false end
		return a.id < b.id
	end)
	return jobs
end

-- Which bag stacks to attach for one item: whole stacks, as close to the amount as they allow.
-- Stacks are never split, so a little more than asked may go. stacks: { { bag, slot, n } }.
function R.PickStacks(stacks, qty)
	local left, out, rest = qty, {}, {}
	table.sort(stacks, function(a, b)
		if a.n ~= b.n then return a.n > b.n end
		if a.bag ~= b.bag then return a.bag < b.bag end
		return a.slot < b.slot
	end)
	for _, s in ipairs(stacks) do
		if s.n <= left then out[#out + 1] = s; left = left - s.n else rest[#rest + 1] = s end
	end
	if left > 0 and #rest > 0 then out[#out + 1] = rest[#rest]; left = left - rest[#rest].n end
	return out, qty - left
end

-- The saved part: one small record per character, overwritten each time, and a short log of
-- what was sent.
function R.Book(db)
	local b = type(db.restock) == "table" and db.restock or {}
	db.restock = b
	for _, k in ipairs({ "chars", "targets", "prefs", "log" }) do b[k] = type(b[k]) == "table" and b[k] or {} end
	return b
end

function R.Log(book, entry)
	table.insert(book.log, 1, entry)
	while #book.log > R.LOG_MAX do table.remove(book.log) end
end
