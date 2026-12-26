"""What players of each spec have on when a fight starts, from Warcraft Logs: top raiders, and
everyone in recent endgame dungeon runs (the site has no dungeon rankings to pick the best from).

Used by update_data.py once warcraftlogs.py has stored a key. For each spec it takes the best few
players on one boss of each current Forever raid, and counts their elixirs, food, flasks and weapon
buffs. Only counts are kept: no player names.
"""
import collections
import re
import time

import talents
import warcraftlogs as wcl

HOST = wcl.HOSTS[0]
PER_RAID = 4   # players per spec and raid; a free key has 1,000 points an hour
RUNS = 90      # dungeon runs
SPARE = 80     # stop and wait for the next hour with this many points left; one request costs up to 40
DUNGEONS = 3000
# Blackrock Depths and Spire, Dire Maul, Scholomance, Stratholme, Blackmaw Hold, The Shaper's Terrace
ENDGAME = {10230, 10250, 10255, 10235, 10236, 10239, 10289, 10329, 12974, 13001}
BATCH = 15     # logs asked for at once
HEALERS = {("Priest", "Holy"), ("Priest", "Discipline"), ("Paladin", "Holy"), ("Druid", "Restoration"), ("Shaman", "Restoration")}
# Warcraft Logs' class and spec -> the add-on's class and talent tree
SPECS = {c: s for c, s in (
    ("Druid", (("Balance", 1), ("Feral", 2), ("Guardian", "tank"), ("Restoration", 3))),
    ("Hunter", (("BeastMastery", 1), ("Marksmanship", 2), ("Survival", 3))),
    ("Mage", (("Arcane", 1), ("Fire", 2), ("Frost", 3))),
    ("Paladin", (("Holy", 1), ("Protection", 2), ("Retribution", 3))),
    ("Priest", (("Discipline", 1), ("Holy", 2), ("Shadow", 3))),
    ("Rogue", (("Assassination", 1), ("Combat", 2), ("Subtlety", 3))),
    ("Shaman", (("Elemental", 1), ("Enhancement", 2), ("Restoration", 3))),
    ("Warlock", (("Affliction", 1), ("Demonology", 2), ("Destruction", 3))),
    ("Warrior", (("Arms", 1), ("Fury", 2), ("Protection", 3))))}
# temporary weapon enchants -> the item that gives them
ENCHANT = {40: 2862, 13: 2863, 14: 2871, 483: 7964, 1643: 12404, 2506: 18262, 19: 3239, 20: 3240, 21: 3241, 484: 7965, 1703: 12643,
           2623: 20744, 2624: 20745, 2625: 20747, 2626: 20746, 2627: 20750, 2628: 20749, 2629: 20748}
NAMES = {17626: "Flask of the Titans", 17627: "Flask of Distilled Wisdom", 17628: "Flask of Supreme Power"}
POTIONS = ("inv_potion", "inv_drink", "inv_misc_monsterscales", "trade_alchemy")


def bosses(ask):
    zones = ask("{ worldData { zones { frozen partitions { id } difficulties { id } encounters { id } } } }")["worldData"]["zones"]
    out = []
    for z in zones:
        if z["encounters"] and z["partitions"] and not z["frozen"]:
            out.append(z["encounters"][len(z["encounters"]) // 2]["id"])
    return out[:3]


def players(ask, cls, spec, boss):
    metric = ", metric: hps" if (cls, spec) in HEALERS else ""
    r = ask('{ worldData { encounter(id: %d) { characterRankings(className: "%s", specName: "%s"%s) } } }' % (boss, cls, spec, metric))
    found = r["worldData"]["encounter"]["characterRankings"].get("rankings") or []
    return [p for p in found if re.fullmatch(r"\w+", str(p["report"].get("code") or ""))]


def count(auras, gear, me, by_spell, food_of):
    """What one player has on: (items, foods, others) as sets."""
    items, foods, others = set(), set(), set()
    for a in auras:
        if a.get("source") != me:
            continue
        spell, name = a["ability"], a.get("name") or ""
        if spell in by_spell:
            items.add(by_spell[spell])
        elif name == "Well Fed":
            foods.add(food_of(spell))
        elif str(a.get("icon")).startswith(POTIONS):
            others.add(re.sub(r" \(Rank \d+\)$", "", NAMES.get(spell, name)))
    for g in gear:
        if g.get("temporaryEnchant") in ENCHANT:
            items.add(ENCHANT[g["temporaryEnchant"]])
    return items, foods, others


def dungeon_runs(ask, want):
    """Recent finished runs of the endgame dungeons: [(log, fight)], two per log at most."""
    out, page = [], 1
    while len(out) < want and page <= 14:
        got = ask("{ reportData { reports(zoneID: %d, limit: 12, page: %d) { data { code fights(killType: Kills) { id encounterID kill } } } } }"
                  % (DUNGEONS, page))["reportData"]["reports"]["data"]
        for r in got:
            done = [f["id"] for f in r["fights"] or [] if f["kill"] and f["encounterID"] in ENDGAME]
            out += [(r["code"], f) for f in done[:2] if re.fullmatch(r"\w+", r["code"])]
        page += 1
        if not got:
            break
    return out[:want]


# The site calls every warrior and paladin who tanks "Protection". These are talents deep in that tree which
# every real Protection tank had (34 warriors and 18 paladins in 38 raid fights, December 2026).
DEEP = {"WARRIOR": {105962, 105976}, "PALADIN": {105626, 105627}}


def really(who, talents):
    """who = (name, CLASS, tree), with "tank" for someone tanking without Protection talents."""
    deep, nodes = DEEP.get(who[1]), {t.get("nodeID") for t in talents or []}
    if deep and nodes and who[2] == {"WARRIOR": 3, "PALADIN": 2}[who[1]] and not deep & nodes:
        return who[0], who[1], "tank"
    return who


def who_is_who(details):
    """{ player id in the log: (name, CLASS, tree) }. Someone tanking in a spec not made for it gets "tank"."""
    out = {}
    d = (details or {}).get("data", {}).get("playerDetails", {})
    for role, people in (d.items() if isinstance(d, dict) else ()):
        for p in people:
            specs = p.get("specs") or []
            tree = dict(SPECS.get(p.get("type"), ())).get(specs[0]["spec"].replace(" ", "")) if specs else None
            if tree is None:
                continue
            if role == "tanks" and not ((p["type"], tree) in (("Warrior", 3), ("Paladin", 2))):
                tree = "tank"
            out[p["id"]] = (p["name"], p["type"].upper(), tree)
    return out


def read(ask, fights, visit, say):
    """Calls visit(fight, player's (name, CLASS, tree), aura list, gear, id, { talent: rank }) for everyone in each fight."""
    for at in range(0, len(fights), BATCH):
        part = fights[at:at + BATCH]
        data = ask("{ reportData { " + " ".join(
            'r%d: report(code: "%s") { playerDetails(fightIDs: [%d]) events(fightIDs: [%d], dataType: CombatantInfo, limit: 100) { data } }'
            % (i, code, fight, fight) for i, (code, fight) in enumerate(part)) + " } }")["reportData"]
        for i, fight in enumerate(part):
            log = data.get("r%d" % i)
            if not log:
                continue
            names = who_is_who(log["playerDetails"])
            for e in log["events"]["data"]:
                if e.get("sourceID") in names:
                    visit(fight, really(names[e["sourceID"]], e.get("talentTree")), e.get("auras") or [], e.get("gear") or [], e["sourceID"],
                          talents.ranks(e.get("talentTree")))
        say(f"  read {min(at + BATCH, len(fights))} of {len(fights)} fights")


def asker(key, say=print):
    """ask(query): Warcraft Logs' answer. Waits for the next hour when this one's points run low."""
    tok = wcl.token(key)

    def ask(text):
        got = wcl.query(HOST, tok, "{ rateLimitData { limitPerHour pointsSpentThisHour pointsResetIn } " + text.strip()[1:])
        rate = got["rateLimitData"]
        if rate["pointsSpentThisHour"] > rate["limitPerHour"] - SPARE:
            say(f"  this hour's Warcraft Logs allowance is used up: going on in {rate['pointsResetIn'] // 60 + 1} minutes (leave this open)")
            time.sleep(rate["pointsResetIn"] + 10)
        return got
    return ask


def collect(key, by_spell, food_of, say=print, raids=True):
    """{ (where, CLASS, tree): { "n", "items", "food", "other", "builds" } }, where "raid" (the best few of each
    spec, and everyone tanking off-spec in the same fights) or "dungeon" (everyone in recent runs)."""
    ask, out = asker(key, say), {}

    def add(key, auras, gear, me, build):
        s = out.setdefault(key, {"n": 0, "items": collections.Counter(), "food": collections.Counter(), "other": collections.Counter(), "builds": []})
        s["n"] += 1
        s["builds"].append(build)
        for bucket, got in zip(("items", "food", "other"), count(auras, gear, me, by_spell, food_of)):
            s[bucket].update(got)

    met = set()

    def in_dungeon(fight, who, auras, gear, me, build):
        if who not in met:
            met.add(who)
            add(("dungeon", who[1], who[2]), auras, gear, me, build)
    say("  endgame dungeons:")
    read(ask, dungeon_runs(ask, RUNS), in_dungeon, say)
    if not raids:
        return out

    chosen, wanted = bosses(ask), {}
    for cls, specs in SPECS.items():
        for spec, tree in specs:
            seen = set()
            for boss in chosen:
                n = 0
                for p in players(ask, cls, spec, boss):
                    who = (p["name"], (p.get("server") or {}).get("name"))
                    if who not in seen and n < PER_RAID:
                        seen.add(who)
                        n += 1
                        wanted.setdefault((p["report"]["code"], int(p["report"]["fightID"])), {})[p["name"], cls.upper()] = tree
        say(f"  found the top {cls}s")
    tanks = set()

    def in_raid(fight, who, auras, gear, me, build):
        tree = wanted[fight].get(who[:2])
        if tree is not None:
            if who[2] == "tank" and who[1] != "DRUID":
                tree = "tank"
            add(("raid", who[1], tree), auras, gear, me, build)
        elif who[2] == "tank" and who[1] != "DRUID" and who not in tanks:
            tanks.add(who)
            add(("raid", who[1], "tank"), auras, gear, me, build)
    read(ask, list(wanted), in_raid, say)
    return out


def lua(found, read):
    """Usage.lua. Things only one player used are left out."""
    def text(s):
        return '"' + re.sub(r'[^\w \'.,:()-]', "", s) + '"'
    lines = []
    for (where, cls, tree), s in sorted(found.items(), key=lambda kv: str(kv[0])):
        keep = {b: sorted(((k, n) for k, n in s[b].items() if n > 1), key=lambda kn: (-kn[1], str(kn[0]))) for b in ("items", "food", "other")}
        lines.append("\t{ where = %s, class = %s, tree = %s, n = %d, items = { %s }, food = { %s }, other = { %s } },\n" % (
            text(where), text(cls), text(tree) if isinstance(tree, str) else tree, s["n"],
            ", ".join("[%d] = %d" % kn for kn in keep["items"]),
            ", ".join("%s = %d" % kn for kn in keep["food"]),
            ", ".join("{ %s, %d }" % (text(k), n) for k, n in keep["other"])))
    return ("-- Written by tools/update_data.py: what players have on when a fight starts, counted from Warcraft Logs.\n"
            "local _, ns = ...\n"
            'ns.Data.TOP = { read = "%s", specs = {\n%s} }\n' % (read, "".join(lines)))
