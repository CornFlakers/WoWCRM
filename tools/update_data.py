"""Brings the add-on's item data up to date with Wowhead's WoW: Forever tooltips.

An add-on cannot go online, so this runs on your PC:
    python tools/update_data.py [--logs] [--yes] [--addons "path to Interface/AddOns"]
It reads the public tooltip of every item in Data.lua, lists what differs, and asks before writing
Live.lua. It then re-bundles WoW CRM's copy, if that project is next to this one, and puts Live.lua
into the game's add-on folders. /reload in the game to use it.
With --logs, and your own Warcraft Logs key, it also counts what players use (Usage.lua)
and which talents they take (Builds.lua).
It sends nothing but item and log numbers, and the key to Warcraft Logs. Spec weights and camp rankings are not changed by this.
"""
import datetime
import html
import json
import os
import re
import shutil
import subprocess
import sys
import time
import urllib.error
import urllib.request
from concurrent.futures import ThreadPoolExecutor

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BUNDLED = not os.path.exists(os.path.join(ROOT, "Data.lua"))  # the copy inside WoW CRM
LUA = os.path.join(ROOT, "Buffs") if BUNDLED else ROOT
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import talents  # noqa: E402
import top_players  # noqa: E402
import warcraftlogs  # noqa: E402

URL = "https://nether.wowhead.com/forever/tooltip/%s/%d"
ADDONS = r"C:\Program Files (x86)\World of Warcraft\_forever_\Interface\AddOns"
CRIT = ("crit", "scrit", "acrit", "mcrit")
SKIP = ("poison", "imbue")  # ranks, not numbers from the tooltip

STAT = {"strength": "str", "agility": "agi", "stamina": "sta", "intellect": "int", "spirit": "spi", "attack power": "ap",
        "spell damage": "sd", "spell power": "sd", "healing power": "heal", "critical strike chance": "CRIT", "armor": "armor"}


def read_stats(text):
    return {k: float(v) if "." in v else int(v) for k, v in re.findall(r"(\w+) = ([\d.]+)", text)}


def catalog(text):
    """{ id: (name, level, stats) } from Data.lua's three ways of listing items."""
    out = {}
    for m in re.finditer(r'\{ item = (\d+), name = "([^"]*)", level = (\d+),.*?stats = \{([^}]*)\}', text):
        out[int(m[1])] = (m[2], int(m[3]), read_stats(m[4]))
    for m in re.finditer(r'\{ item = (\d+), name = "([^"]*)", level = (\d+) \}', text):
        out[int(m[1])] = (m[2], int(m[3]), {})  # nothing we can weigh, but the logs count it
    for m in re.finditer(r'\{ (\d+), "([^"]*)", (\d+), \{([^}]*)\}', text):
        out[int(m[1])] = (m[2], int(m[3]), read_stats(m[4]))
    for m in re.finditer(r'\tscrolls\("\w+", "(\w+)", "(\w+)", \{ (\{.*?\}) \}', text):
        for i, level, n in re.findall(r"\{ (\d+), (\d+), (\d+) \}", m[3]):
            out[int(i)] = ("Scroll of " + m[1], int(level), {m[2]: int(n)})
    return out


def parse(tip):
    """(level, stats) from a tooltip's HTML; stats is None when its effect could not be read."""
    text = re.sub(r"\s+", " ", html.unescape(re.sub(r"<[^>]+>", " ", tip))).replace("\xa0", " ")
    level = re.search(r"Requires Level (\d+)", text)
    level = int(level[1]) if level else 1
    s = {}
    fed = re.search(r"well fed and gain (.*?) for \d", text, re.I)
    if fed:
        last, found = None, []
        for part in fed[1].replace("%", "").split(" and "):
            m = re.match(r"\s*(\d*)\s*(.*?)\s*$", part)
            if m[2].lower() not in STAT:
                return level, None
            last = int(m[1]) if m[1] else last
            found.append([STAT[m[2].lower()], int(m[1]) if m[1] else None])
        for k, n in found:
            s[k] = n if n is not None else last or 1
        return level, s
    m = re.search(r"((?:(?:Strength|Agility|Stamina|Intellect|Spirit|armor)(?: and )?)+) by (\d+)", text, re.I)
    if m:
        for k in re.findall(r"\w+", m[1]):
            if k.lower() in STAT:
                s[STAT[k.lower()]] = int(m[2])
    for key, pattern in (
            ("hp", r"maximum health by (\d+)|(\d+) Maximum Health"),
            ("mana", r"maximum mana by (\d+)"),
            ("ap", r"attack power by (\d+)"),
            ("wdmg", r"(?:weapon damage|damage of a blunt weapon) by (\d+)"),
            ("sd", r"(?:damage done by magical spells and effects|spell damage|spell \w+ damage|\w+ spell damage)(?: and healing)? by up to (\d+)"),
            ("heal", r"healing (?:done |spells )?(?:by spells and effects )?by up to (\d+)"),
            ("mp5", r"(\d+) mana (?:to the caster )?(?:every|per) 5 sec"),
            ("CRIT", r"(?:critical hit|critically hit|critical chance on a melee weapon|critical chance) by (\d+)%|(\d+)% Critical Strike Chance")):
        m = re.search(pattern, text, re.I)
        if m:
            s[key] = int(next(g for g in m.groups() if g))
    # Data.lua's own rules: one school's damage counts as nine tenths, and health along with mana a little extra
    if re.search(r"spell (?!damage)\w+ damage|(?:nature|fire|frost|shadow|arcane|holy) spell damage", text, re.I):
        s["sd"] = s["sd"] * 9 // 10
    m = re.search(r"(\d+) health and \d+ mana every 5 sec", text, re.I)
    if m:
        s["mp5"] += round(int(m[1]) / 10)
    m = re.search(r" and (\d+) Armor", text)
    if m:
        s["armor"] = int(m[1])
    if "sd" in s and re.search(r"damage and healing by up to", text, re.I):
        s.pop("heal", None)
    return level, s or None


def compare(have, live):
    """What to correct in one item, as (fix, notes)."""
    name, level, stats = have
    now_level, now = live
    fix, notes = {}, []
    if now_level != level:
        fix["level"] = now_level
        notes.append(f"level {level} -> {now_level}")
    if not stats or any(k in stats for k in SKIP):
        return fix, notes
    if now is None:
        notes.append("its effect could not be read; left as it is")
        return fix, notes
    crit = next((k for k in CRIT if k in stats), "acrit")
    now = {(crit if k == "CRIT" else k): v for k, v in now.items()}
    # tiny made-up values only break ties
    now.update({k: v for k, v in stats.items() if 0 < v < 0.1})
    if now != stats:
        fix["stats"] = now
        for k in sorted(set(stats) | set(now)):
            if stats.get(k) != now.get(k):
                notes.append(f"{k} {stats.get(k, 0)} -> {now.get(k, 0)}")
    return fix, notes


def fetch(item, kind="item"):
    """The tooltip, "gone" when Wowhead says there is no such item, or None when it did not answer."""
    for wait in (0, 2):
        time.sleep(wait)
        try:
            req = urllib.request.Request(URL % (kind, item), headers={"User-Agent": "addon-data-check/1.0"})
            with urllib.request.urlopen(req, timeout=10) as r:
                d = json.load(r)
                return d.get("buff" if kind == "spell" else "tooltip") or None
        except urllib.error.HTTPError as e:
            if e.code == 404:
                return "gone"
        except (OSError, ValueError):
            pass
    return None


def lua(items, read):
    lines = []
    for i, fix in sorted(items.items()):
        parts = ["gone = true"] if fix.get("gone") else []
        if "level" in fix:
            parts.append("level = %d" % fix["level"])
        if "stats" in fix:
            parts.append("stats = { %s }" % ", ".join(f"{k} = {v}" for k, v in sorted(fix["stats"].items())))
        lines.append("\t[%d] = { %s }, -- %s\n" % (i, ", ".join(parts), fix["name"]))
    return ("-- Written by tools/update_data.py: what Wowhead's Forever tooltips say now, where it differs from Data.lua.\n"
            "local _, ns = ...\n"
            'ns.Data.ApplyLive({ read = "%s", items = {\n%s} })\n' % (read, "".join(lines)))


def top_raiders(tips, key):
    """Usage.lua's and Builds.lua's text, or None when Warcraft Logs did not answer."""
    by_spell = {}
    for item, tip in tips.items():
        m = re.search(r"/forever/spell=(\d+)", tip or "")
        if m:
            by_spell[int(m[1])] = item
    foods = {}

    def food_of(spell):
        if spell not in foods:
            m = re.search(r"Your ([A-Za-z ]+?)(?: and [A-Za-z ]+)? (?:is|are) increased", re.sub(r"\s+", " ", re.sub(r"<[^>]+>", " ", fetch(spell, "spell") or "")))
            foods[spell] = STAT.get(m[1].lower(), "other").replace("CRIT", "acrit") if m else "other"
        return foods[spell]
    print("Reading talent trees, top raiders and dungeon runs from Warcraft Logs...")
    try:
        trees = talents.fetch_trees()
        found = top_players.collect(key, by_spell, food_of)
    except urllib.error.HTTPError as e:
        why = "this hour's points are used up; try again in an hour" if e.code == 429 else f"error {e.code}"
        print(f"  Warcraft Logs: {why}. The last counts are kept.")
        return None
    except (OSError, ValueError, KeyError, TypeError) as e:
        print(f"  Warcraft Logs did not answer as expected ({type(e).__name__}). The last counts are kept.")
        return None
    if len(found) < 15:
        print(f"  Only {len(found)} specs were found. The last counts are kept.")
        return None
    return {"Usage.lua": top_players.lua(found, today()), "Builds.lua": talents.lua(trees, found, today())}


def today():
    d = datetime.date.today()
    return f"{d:%B} {d.day}, {d.year}"


def fit(text):
    """Inside WoW CRM the buff tool's files start differently (see its tools/sync_buffs.py)."""
    return text.replace("local _, ns = ...", "local _, crm = ...\nlocal ns = crm.BuffTool or { crm = crm }\ncrm.BuffTool = ns") if BUNDLED else text


def main(argv):
    addons = argv[argv.index("--addons") + 1] if "--addons" in argv else ADDONS
    key = None
    if "--logs" in argv:  # only when asked for: slow, and it needs your own key
        key = warcraftlogs.load(addons)
        if not key:
            raise SystemExit("No Warcraft Logs key yet. Paste yours in the game (/crm logs, then /reload), or run: python tools/warcraftlogs.py")
    with open(os.path.join(LUA, "Data.lua"), encoding="utf-8") as f:
        have = catalog(f.read())
    path = os.path.join(LUA, "Live.lua")
    before = open(path, encoding="utf-8").read() if os.path.exists(path) else ""
    print(f"Reading {len(have)} items from Wowhead...")
    with ThreadPoolExecutor(4) as pool:
        tips = dict(zip(have, pool.map(fetch, have)))
    failed = [i for i in have if tips[i] is None]
    gone = [i for i in have if tips[i] == "gone"]
    if len(failed) > 5 or len(gone) > 10:
        raise SystemExit(f"{len(failed)} items did not load and {len(gone)} were not found: Wowhead may be down or changed. Nothing was written.")
    items = {}
    for i in have:
        if tips[i] is None:
            print(f"  {have[i][0]} ({i}): did not load; its built-in values are used")
            continue
        fix, notes = ({"gone": True}, ["no longer exists"]) if tips[i] == "gone" else compare(have[i], parse(tips[i]))
        if fix:
            items[i] = dict(fix, name=have[i][0])
        if notes:
            old = i in items and lua({i: items[i]}, "").splitlines()[3] in before
            print(f"  {have[i][0]} ({i}): {', '.join(notes)}{' (already in use)' if old else ''}")
    print(f"{len(items)} of {len(have)} items differ from the built-in data.")
    usage = top_raiders(tips, key) if key else None
    if "--yes" not in argv and input("Use these? [y/N] ").strip().lower() != "y":
        print("Nothing was written.")
        return
    with open(path, "w", encoding="utf-8", newline="\n") as f:
        f.write(fit(lua(items, today())))
    for name, text in (usage or {}).items():
        with open(os.path.join(LUA, name), "w", encoding="utf-8", newline="\n") as f:
            f.write(fit(text))
    names = ("Live.lua", "Usage.lua", "Builds.lua")
    copies = [(os.path.join(LUA, n), os.path.join(addons, *(("WoWCRM", "Buffs") if BUNDLED else ("WoWUtils",)), n)) for n in names]
    crm = os.path.join(os.path.dirname(ROOT), "WoWCRM")
    sync = os.path.join(crm, "tools", "sync_buffs.py")
    if not BUNDLED and os.path.exists(sync):
        subprocess.run([sys.executable, sync, ROOT], check=True)
        copies += [(os.path.join(crm, "Buffs", n), os.path.join(addons, "WoWCRM", "Buffs", n)) for n in names]
    for src, dest in copies:
        if os.path.exists(dest):  # only where this version of the add-on is installed
            shutil.copyfile(src, dest)
            print("Updated " + dest)
    print("Done. /reload in the game to use it.")


if __name__ == "__main__":
    main(sys.argv[1:])
