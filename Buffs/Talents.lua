-- Bundled from WoW Utils by tools/sync_buffs.py. Edit WoW Utils, then sync; changes made here are overwritten.
-- Which talents to take next, from what players of your spec take (Builds.lua, from Warcraft Logs).
-- No game API in this file.
local _, crm = ...
local ns = crm.BuffTool or { crm = crm }
crm.BuffTool = ns
local T = {}
ns.Talents = T

T.ENOUGH = 8 -- players; with fewer, the other goal's build is used when more players took it
T.FIRST = 10 -- the level of your first talent point

function T.Points(level) return math.max(0, (level or 1) - T.FIRST + 1) end

-- { [node] = { tree, row, max, name, spell, need, needRank } } for a class.
local maps = {}
function T.Nodes(class)
	local trees = ns.Data.TALENTS and ns.Data.TALENTS[class]
	if not trees then return nil end
	if not maps[class] then
		local map = {}
		for tree, list in ipairs(trees) do
			for _, t in ipairs(list) do
				map[t[1]] = { node = t[1], tree = tree, row = t[2], col = t[3], max = t[4], name = t[5], spell = t[6], need = t[7], needRank = t[8] }
			end
		end
		maps[class] = map
	end
	return maps[class]
end

-- Points in each tree: { [tree] = points }.
function T.InTrees(class, ranks)
	local out, nodes = {}, T.Nodes(class) or {}
	for node, rank in pairs(ranks or {}) do
		local t = nodes[node]
		if t then out[t.tree] = (out[t.tree] or 0) + rank end
	end
	return out
end

-- The build to aim for. Returns it and where it was seen ("raid" or "dungeon"), or nil.
function T.Target(class, tree, goal)
	local all = ns.Data.BUILDS and ns.Data.BUILDS.list or {}
	local want = goal == "raid" and "raid" or "dungeon"
	local here, other
	for _, b in ipairs(all) do
		if b.class == class and b.tree == tree then
			if b.where == want then here = b else other = b end
		end
	end
	if not here or (here.n < T.ENOUGH and other and other.n > here.n) then here = other or here end
	return here, here and here.where
end

-- The order to put points in: the spec's own tree first, always the deepest talent open to you, since
-- that is where a spec's strongest talents are. Follows the game's rules: five points per row, and
-- talents that need another one. Returns { { node, rank }, ... }.
function T.Order(class, tree, have, want)
	local nodes = T.Nodes(class) or {}
	local now, spent, out = {}, T.InTrees(class, have), {}
	for n, r in pairs(have) do now[n] = r end
	local first = type(tree) == "number" and tree or nil
	if not first then
		local most = 0
		for t, p in pairs(T.InTrees(class, want)) do if p > most then first, most = t, p end end
	end
	while true do
		local best
		for n, r in pairs(want) do
			local t = nodes[n]
			if t and (now[n] or 0) < r and (spent[t.tree] or 0) >= t.row * 5 and (not t.need or (now[t.need] or 0) >= t.needRank) then
				local better = not best
				if best then
					local a, b = t.tree == first, best.tree == first
					if a ~= b then better = a
					elseif t.tree ~= best.tree then better = t.tree < best.tree
					elseif (now[n] or 0) > 0 ~= ((now[best.node] or 0) > 0) and t.row == best.row then better = (now[n] or 0) > 0
					elseif t.row ~= best.row then better = t.row > best.row
					elseif t.max ~= best.max then better = t.max > best.max
					else better = t.col < best.col end
				end
				if better then best = t end
			end
		end
		if not best then return out end
		now[best.node] = (now[best.node] or 0) + 1
		spent[best.tree] = (spent[best.tree] or 0) + 1
		out[#out + 1] = { node = best.node, rank = now[best.node] }
	end
end

-- state: { class, level, goal, spec, ranks }
-- Returns nil without data, else { build, where, unspent, matched, total, next = { { name, from, to, max, used, spell } }, extra = { ... } }.
-- next groups the order into talents: "Flurry 2 to 5".
function T.Advise(state)
	local spec, nodes = state.spec, T.Nodes(state.class)
	if not (spec and nodes and state.ranks) then return nil end
	local tree = spec.override == "tank" and spec.class == "DRUID" and "tank" or spec.override == "offtank" and "tank" or spec.tree
	local build, where = T.Target(state.class, tree, state.goal)
	if not build and tree == "tank" then build, where = T.Target(state.class, spec.tree, state.goal) end
	if not build then return nil end
	local out = { build = build, where = where, next = {}, extra = {}, matched = 0, total = 0, spent = 0 }
	for n, r in pairs(state.ranks) do
		if nodes[n] then
			out.spent = out.spent + r
			local over = r - (build.ranks[n] or 0)
			if over > 0 then
				out.extra[#out.extra + 1] = { name = nodes[n].name, spell = nodes[n].spell, n = over, used = build.used[n] or 0, row = nodes[n].row, tree = nodes[n].tree }
			end
			out.matched = out.matched + math.min(r, build.ranks[n] or 0)
		end
	end
	table.sort(out.extra, function(a, b) if a.used ~= b.used then return a.used < b.used end return a.name < b.name end)
	for _, r in pairs(build.ranks) do out.total = out.total + r end
	out.unspent = math.max(0, T.Points(state.level) - out.spent)
	for _, step in ipairs(T.Order(state.class, build.tree, state.ranks, build.ranks)) do
		local last = out.next[#out.next]
		if last and last.node == step.node then
			last.to = step.rank
		else
			local t = nodes[step.node]
			out.next[#out.next + 1] = { node = step.node, name = t.name, spell = t.spell, tree = t.tree, from = step.rank, to = step.rank, max = t.max, used = build.used[step.node] or 0 }
		end
	end
	return out
end

-- "Flurry 2-5 of 5"
function T.StepText(s)
	return ("%s %s of %d"):format(s.name, s.from == s.to and tostring(s.to) or (s.from .. "-" .. s.to), s.max)
end

-- One line for chat when there are points to spend, or nil.
function T.SpendText(advice)
	if not advice or advice.unspent < 1 then return nil end
	local left, bits = advice.unspent, {}
	for _, s in ipairs(advice.next) do
		if left < 1 then break end
		local n = math.min(left, s.to - s.from + 1)
		bits[#bits + 1] = T.StepText({ name = s.name, from = s.from, to = s.from + n - 1, max = s.max })
		left = left - n
	end
	if #bits == 0 then return nil end
	return ("%d talent point%s to spend: %s."):format(advice.unspent, advice.unspent == 1 and "" or "s", table.concat(bits, ", then "))
end
