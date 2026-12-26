"""Talent trees from Wowhead's WoW: Forever talent calculator, and the build each spec's players share.

Used by update_data.py (writes Builds.lua) and review_log.py. Warcraft Logs and the game number talents
the same way as Wowhead, so a player's logged talents can be named and compared.
"""
import json
import re
import urllib.request

URL = "https://nether.wowhead.com/forever/data/talents-classic"
# Wowhead's tree names, in the order of the talent window
TREES = {
    "WARRIOR": ("Arms", "Fury", "Protection"), "PALADIN": ("Holy", "Protection", "Combat|Retribution"),
    "HUNTER": ("BeastMastery", "Marksmanship", "Survival"), "ROGUE": ("Assassination", "Combat", "Subtlety"),
    "PRIEST": ("Discipline", "Holy", "Shadow"), "SHAMAN": ("Elemental|ElementalCombat", "Enhancement", "Restoration"),
    "MAGE": ("Arcane", "Fire", "Frost"), "WARLOCK": ("Curses|Affliction", "Summoning|Demonology", "Destruction"),
    "DRUID": ("Balance", "Feral|FeralCombat", "Restoration")}


def read_trees(text):
    """{ CLASS: [tree 1, tree 2, tree 3] }, each { node: { name, row, col, max, spell, needs: [(node, ranks)] } }."""
    data, _ = json.JSONDecoder().raw_decode(text[text.index("{"):])
    by_name = {re.sub(r"[^a-z]", "", t["description"].lower()): str(i) for i, t in data["trees"].items()}
    out = {}
    for cls, names in TREES.items():
        out[cls] = []
        for name in names:
            tree = next((by_name[k] for k in ((cls + n).lower() for n in name.split("|")) if k in by_name), None)
            if tree is None:
                raise ValueError(f"no {cls} {name} among {sorted(by_name)}")
            nodes = {}
            for node, t in data["talents"][tree].items():
                if t.get("requiredPoints", 0) != t["row"] * 5:
                    raise ValueError(f"{t['name']} needs {t.get('requiredPoints')} points in row {t['row']}")
                nodes[int(node)] = {"name": t["name"], "row": t["row"], "col": t["col"], "max": len(t["ranks"]), "spell": t["ranks"][0],
                                    "needs": [(r["id"], r["qty"]) for r in t["requires"]]}
            out[cls].append(nodes)
    return out


def fetch_trees():
    req = urllib.request.Request(URL, headers={"User-Agent": "addon-data-check/1.0"})
    with urllib.request.urlopen(req, timeout=20) as r:
        return read_trees(r.read().decode("utf-8"))


def ranks(talent_tree):
    """{ node: rank } from a log's talentTree."""
    return {t["nodeID"]: t["rank"] for t in talent_tree or [] if t.get("rank")}


def distance(a, b):
    return sum(abs(a.get(k, 0) - b.get(k, 0)) for k in a.keys() | b.keys())


def typical(builds):
    """The real build closest to all the others: an average would not be a build anyone can take."""
    return min(builds, key=lambda b: (sum(distance(b, o) for o in builds), sorted(b.items()))) if builds else None


def points(build, trees):
    """[points in tree 1, 2, 3]"""
    return [sum(r for n, r in build.items() if n in t) for t in trees]


FULL = 51  # talent points at level 60


def lua(trees, found, read, full=FULL):
    """Builds.lua, from players who have spent all their points. found: { (where, CLASS, tree): { "builds": [{ node: rank }] } }"""
    def text(s):
        return '"' + re.sub(r'[^\w \'.,:()!-]', "", s) + '"'
    out = ["-- Written by tools/update_data.py: the talent trees (Wowhead) and what players take (Warcraft Logs).\n",
           "local _, ns = ...\n",
           "-- [CLASS] = { tree 1, 2, 3 }, each { { node, row (from 0), column, ranks, name, spell, needed node, its ranks } }\n",
           "ns.Data.TALENTS = {\n"]
    for cls in sorted(trees):
        out.append(f"\t{cls} = {{\n")
        for t in trees[cls]:
            out.append("\t\t{ " + ", ".join("{ %d, %d, %d, %d, %s, %d%s }" % (
                n, v["row"], v["col"], v["max"], text(v["name"]), v["spell"], "".join(", %d, %d" % x for x in v["needs"][:1]))
                for n, v in sorted(t.items(), key=lambda kv: (kv[1]["row"], kv[1]["col"]))) + " },\n")
        out.append("\t},\n")
    out.append("}\n-- ranks: the build closest to everyone's; used: how many of the n players take each talent\n")
    out.append('ns.Data.BUILDS = { read = "%s", list = {\n' % read)
    for (where, cls, tree), s in sorted(found.items(), key=lambda kv: str(kv[0])):
        known = set().union(*trees[cls])
        builds = [b for b in s.get("builds", ()) if set(b) <= known and sum(b.values()) == full]
        if len(builds) < 3:
            continue
        used = {n: sum(1 for b in builds if n in b) for n in sorted(set().union(*builds))}
        out.append("\t{ where = %s, class = %s, tree = %s, n = %d, ranks = { %s }, used = { %s } },\n" % (
            text(where), text(cls), text(tree) if isinstance(tree, str) else tree, len(builds),
            ", ".join("[%d] = %d" % kv for kv in sorted(typical(builds).items())),
            ", ".join("[%d] = %d" % kv for kv in used.items() if kv[1] > 1)))
    out.append("} }\n")
    return "".join(out)
