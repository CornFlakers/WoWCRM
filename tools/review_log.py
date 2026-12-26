"""Reviews one of your Warcraft Logs reports: how you played each boss or dungeon, next to good players
of your spec on the same one, and what to change first.

    python tools/review_log.py <report link> [--name "Your Character"] [--fights 5,7]
Upload the log with the Archon App first ("Public" or "Unlisted"; a private report cannot be read).
It needs your own Warcraft Logs key (python tools/warcraftlogs.py), sends only log and fight numbers,
and writes a page into the reviews folder on this PC. Nothing is uploaded.
"""
import collections
import glob
import html
import os
import re
import statistics
import sys
import urllib.error

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import talents  # noqa: E402
import top_players as top  # noqa: E402
import warcraftlogs  # noqa: E402

ADDONS = r"C:\Program Files (x86)\World of Warcraft\_forever_\Interface\AddOns"
OUT = os.path.join(ROOT, "reviews")
PEERS = 6       # players to compare with, per fight
FIGHTS = 5      # fights reviewed when you do not say which
MOST = 0.6      # "most of them": this share of the players compared with
MELEE = 1       # Warcraft Logs' number for plain weapon swings
SLOTS = {0: "head", 2: "shoulder", 4: "chest", 6: "legs", 7: "feet", 8: "wrist", 9: "hands", 14: "back", 15: "main hand", 16: "off hand"}
NOT_A_CHOICE = re.compile(r"^\d|Item - |Stance$|^Focused Rage$|Well Fed XP|Aura$")


def report_code(text):
    m = re.search(r"reports/(?:a:)?(\w{16})", text) or re.fullmatch(r"\s*(\w{16})\s*", text)
    return m[1] if m else None


def plain(name):
    return re.sub(r" \(Rank \d+\)$", "", name or "?")


def my_characters(addons):
    """The characters that have played on this PC, from the game's settings folders."""
    found = glob.glob(os.path.join(addons, "..", "..", "WTF", "Account", "*", "*", "*", "AddOns.txt"))
    return {os.path.basename(os.path.dirname(p)).lower().replace("-", " ") for p in found}  # "First-Last" is "First Last" in a log


def table(alias, kind, fight, player, more=""):
    return "%s: table(fightIDs: [%d], sourceID: %d, dataType: %s%s)" % (alias, fight, player, kind, more)


def everything(fight, player):
    return " ".join((table("casts", "Casts", fight, player), table("buffs", "Buffs", fight, player), table("damage", "DamageDone", fight, player),
                     table("healing", "Healing", fight, player), table("taken", "DamageTaken", fight, player), table("deaths", "Deaths", fight, player),
                     table("debuffs", "Debuffs", fight, player, ", hostilityType: Enemies")))


def measure(log, seconds):
    """One player's fight as numbers per minute, per second and in percent."""
    def rows(kind, what):
        return ((log.get(kind) or {}).get("data") or {}).get(what) or []

    def added(kind):
        out = collections.Counter()
        for e in rows(kind, "entries"):
            out[plain(e.get("name"))] += e.get("total") or 0
        return out

    def uptime(kind):
        out = {}
        for a in rows(kind, "auras"):
            name = plain(a.get("name"))
            out[name] = max(out.get(name, 0), min(100, a.get("totalUptime", 0) / 10 / seconds))
        return out
    casts = collections.Counter()
    for e in rows("casts", "entries"):
        if e.get("guid") != MELEE:
            casts[plain(e.get("name"))] += e.get("total") or 0
    damage, healing, taken = added("damage"), added("healing"), added("taken")
    return {"seconds": seconds, "casts": {k: v * 60 / seconds for k, v in casts.items()}, "buffs": uptime("buffs"), "debuffs": uptime("debuffs"),
            "damage": {k: v / seconds for k, v in damage.items()}, "taken": {k: v / seconds for k, v in taken.items()},
            "dps": sum(damage.values()) / seconds, "hps": sum(healing.values()) / seconds,
            "deaths": [plain((d.get("killingBlow") or {}).get("name")) for d in rows("deaths", "entries")]}


def at_pull(event):
    """What a player had on when the fight started: own buffs, enchanted slots, a weapon stone or oil, talents."""
    me, gear = event.get("sourceID"), event.get("gear") or []
    worn = {i for i, g in enumerate(gear) if g.get("id")}
    return {"own": {plain(a.get("name")) for a in event.get("auras") or [] if a.get("source") == me and a.get("name")},
            "worn": worn, "enchanted": {i for i in worn if gear[i].get("permanentEnchant")},
            "weapon": any(g.get("temporaryEnchant") for g in gear), "talents": talents.ranks(event.get("talentTree"))}


def middle(values):
    return statistics.median(values) if values else 0


def compare(me, others, role, trees=None):
    """What to change, most useful first: [(weight, heading, detail)]. me and others: measure() plus at_pull()."""
    out, n = [], len(others)
    if n < 3:
        return out
    need = n * MOST

    def per(kind, name):
        return [o[kind].get(name, 0) for o in others]

    for blow in me["deaths"]:
        dead = sum(1 for o in others if o["deaths"])
        out.append((100, "You died", f"to {blow}. {dead or 'None'} of the {n} compared players died in theirs. Staying alive is worth more than anything below."))
    names = collections.Counter(b for o in others for b in o["own"])
    missing = [(c, b) for b, c in names.items() if c >= need and b not in me["own"] and not NOT_A_CHOICE.search(b)]
    if missing:
        out.append((80 + len(missing), "Not on you at the pull", ", ".join(f"{b} ({c} of {n} had it)" for c, b in sorted(missing, reverse=True))))
    if not me["weapon"] and sum(o["weapon"] for o in others) >= need:
        out.append((78, "No sharpening stone, weightstone, oil or poison", f"{sum(o['weapon'] for o in others)} of {n} had one on their weapon."))
    bare = [SLOTS[s] for s in sorted(me["worn"] - me["enchanted"]) if s in SLOTS and sum(s in o["enchanted"] for o in others) >= need]
    if bare:
        out.append((60 + len(bare), "Gear without an enchant", ", ".join(bare) + ". Most compared players have these enchanted."))
    total, theirs = sum(me["casts"].values()), middle([sum(o["casts"].values()) for o in others])
    if theirs and total < theirs * 0.85:
        out.append((75, "Gaps between abilities", f"You used {total:.0f} abilities a minute, they used {theirs:.0f}. Always have the next one ready; keep hitting while you move."))
    less, more = [], []
    for name in {k for o in others for k in o["casts"]} | set(me["casts"]):
        used, got, mine = sum(v > 0 for v in per("casts", name)), middle(per("casts", name)), me["casts"].get(name, 0)
        if used >= need and (got - mine) * me["seconds"] / 60 >= 1 and mine < got * 0.7:
            less.append((got - mine, f"{name}: {mine:.1f} a minute, they {got:.1f}" if mine else f"{name}: never, they {got:.1f} a minute"))
        elif used <= n * 0.34 and mine >= 0.5 and mine * me["seconds"] / 60 >= 3 and not NOT_A_CHOICE.search(name):
            more.append((mine, f"{name} ({mine:.1f} a minute; {used} of {n} used it)"))
    if less:
        out.append((70, "Use these more", "; ".join(t for _, t in sorted(less, reverse=True)[:6])))
    if more:
        out.append((35, "They hardly use these", "; ".join(t for _, t in sorted(more, reverse=True)[:4])))
    # only what is yours to keep up: your spells, what you walked in with, and what your talents give
    yours = {k for o in others + [me] for k in o["casts"]} | names.keys() | {v["name"] for t in trees or [] for v in t.values()}
    for kind, heading, weight in (("debuffs", "Keep these up on the enemy", 65), ("buffs", "Buffs you had less of during the fight", 50)):
        low = []
        for name in {k for o in others for k in o[kind]}:
            if NOT_A_CHOICE.search(name) or (kind == "buffs" and name not in yours) or sum(v > 0 for v in per(kind, name)) < need:
                continue
            got, mine = middle(per(kind, name)), me[kind].get(name, 0)
            if got >= 25 and mine < got - 20 and name not in {b for _, b in missing}:
                low.append((got - mine, f"{name}: {mine:.0f}% of the fight, they {got:.0f}%"))
        if low:
            out.append((weight, heading, "; ".join(t for _, t in sorted(low, reverse=True)[:6]) + "."))
    if role != "tank":
        hurt = []
        for name, mine in me["taken"].items():
            got = middle(per("taken", name))
            if name != "Melee" and mine > 2 * got and mine > 0.25 * sum(me["taken"].values()):
                hurt.append((mine, f"{name}: {mine:.0f} a second, they {got:.0f}"))
        if hurt:
            out.append((55, "Damage they mostly avoided", "; ".join(t for _, t in sorted(hurt, reverse=True)[:4])))
    builds = [o["talents"] for o in others if o["talents"]]
    if trees and me["talents"] and len(builds) >= 3:
        aim, nodes = talents.typical(builds), {k: v for t in trees for k, v in t.items()}
        take = [f"{nodes[k]['name']} {me['talents'].get(k, 0)} -> {r}" for k, r in sorted(aim.items()) if k in nodes and me["talents"].get(k, 0) < r]
        drop = [f"{nodes[k]['name']} {r} -> {aim.get(k, 0)}" for k, r in sorted(me["talents"].items()) if k in nodes and r > aim.get(k, 0)]
        if sum(me["talents"].values()) >= sum(aim.values()) and talents.distance(me["talents"], aim) >= 6:
            out.append((45, "Talents that differ from the typical build", "More in: " + ", ".join(take) + ". Less in: " + ", ".join(drop) + "."))
    return sorted(out, key=lambda x: -x[0])


def peers_for(ask, boss, cls, tree, seconds, own):
    """[(log, fight, name)] of good players of this spec: from the rankings, those whose fight lasted about as
    long; for a dungeon, which has no rankings, from recent finished runs of the same one."""
    site = {"HUNTER": "Hunter"}.get(cls, cls.title())
    want = 2 if (cls, tree) in (("WARRIOR", "tank"), ("PALADIN", "tank")) else tree
    want = "tank" if cls == "DRUID" and tree == "tank" else want
    spec = next((s for s, t in top.SPECS[site] if t == want), None)
    try:
        ranked = [p for p in top.players(ask, site, spec, boss) if p["report"]["code"] != own]
    except (KeyError, TypeError, ValueError):
        ranked = []
    if ranked:
        near = sorted(ranked[:100], key=lambda p: abs(p.get("duration", 0) / 1000 - seconds) > seconds * 0.25)
        return [(p["report"]["code"], int(p["report"]["fightID"]), p["name"]) for p in near[:PEERS + 2]], "ranked"
    runs = []
    for page in range(1, 7):
        got = ask("{ reportData { reports(zoneID: %d, limit: 25, page: %d) { data { code fights(killType: Kills) { id encounterID } } } } }"
                  % (top.DUNGEONS, page))["reportData"]["reports"]["data"]
        runs += [(r["code"], f["id"], None) for r in got for f in r["fights"] or [] if f["encounterID"] == boss and r["code"] != own][:40]
        if len(runs) >= 24 or not got:
            break
    return runs[:24], "recent"


def look(ask, wanted, cls, tree, seconds_of=None):
    """measure() and at_pull() for each (log, fight, name); without a name, whoever plays this class and spec there."""
    chosen = []
    for at in range(0, len(wanted), top.BATCH):
        part = wanted[at:at + top.BATCH]
        got = ask("{ reportData { " + " ".join(
            'r%d: report(code: "%s") { fights(fightIDs: [%d]) { startTime endTime } playerDetails(fightIDs: [%d]) events(fightIDs: [%d], dataType: CombatantInfo, limit: 100) { data } }'
            % (i, code, f, f, f) for i, (code, f, _) in enumerate(part)) + " } }")["reportData"]
        for i, (code, f, name) in enumerate(part):
            log = got.get("r%d" % i)
            if not log or not log["fights"]:
                continue
            seconds = (log["fights"][0]["endTime"] - log["fights"][0]["startTime"]) / 1000
            who = top.who_is_who(log["playerDetails"])
            for e in log["events"]["data"]:
                p = who.get(e.get("sourceID"))
                if p and p[1] == cls and (p[0] == name if name else top.really(p, e.get("talentTree"))[2] == tree) and seconds > 20:
                    chosen.append((code, f, e, seconds))
                    break
        if len(chosen) >= PEERS:
            break
    chosen, out = chosen[:PEERS], []
    if chosen:
        got = ask("{ reportData { " + " ".join('r%d: report(code: "%s") { %s }' % (i, code, everything(f, e["sourceID"]))
                                               for i, (code, f, e, _) in enumerate(chosen)) + " } }")["reportData"]
        for i, (code, f, e, seconds) in enumerate(chosen):
            if got.get("r%d" % i):
                out.append(dict(measure(got["r%d" % i], seconds), **at_pull(e)))
    return out


def pick(fights, me, only):
    """The fights to review: the ones asked for, else your best try at each boss or dungeon (a kill, or the longest)."""
    mine = [f for f in fights if f["encounterID"] and me in (f.get("friendlyPlayers") or [])]
    if only:
        return [f for f in mine if f["id"] in only]
    best = {}
    for f in mine:
        old = best.get(f["encounterID"])
        if not old or (bool(f["kill"]), f["endTime"] - f["startTime"]) > (bool(old["kill"]), old["endTime"] - old["startTime"]):
            best[f["encounterID"]] = f
    return sorted(best.values(), key=lambda f: f["id"])[:FIGHTS]


STYLE = """body{font:16px/1.5 system-ui,sans-serif;max-width:860px;margin:0 auto;padding:24px 16px;background:#fbfaf7;color:#22211e}
h1{font-size:26px;margin:0}h2{font-size:20px;margin:36px 0 4px;border-top:1px solid #d9d5ca;padding-top:20px}.dim{color:#6a675f}
ol{padding-left:22px}li{margin:10px 0}table{border-collapse:collapse;width:100%;font-variant-numeric:tabular-nums}
td,th{text-align:left;padding:5px 10px 5px 0;border-bottom:1px solid #e6e2d8}td+td,th+th{text-align:right}
@media(prefers-color-scheme:dark){body{background:#1b1a18;color:#e9e6de}.dim{color:#a19d92}h2,td,th{border-color:#3a3833}}"""


def page(title, who, parts):
    e = html.escape
    out = [f"<!DOCTYPE html><html lang=en><meta charset=utf-8><meta name=viewport content='width=device-width'><title>{e(title)}</title><style>{STYLE}</style>",
           f"<h1>{e(title)}</h1><p class=dim>{e(who)}</p>"]
    for p in parts:
        out.append(f"<h2>{e(p['name'])}</h2><p class=dim>{e(p['about'])}</p>")
        if p["advice"]:
            out.append("<ol>" + "".join(f"<li><b>{e(h)}</b><br>{e(d)}</li>" for _, h, d in p["advice"]) + "</ol>")
        else:
            out.append(f"<p>{e(p['nothing'])}</p>")
        if p["rows"]:
            out.append("<table><tr><th>A minute</th><th>You</th><th>They</th></tr>" + "".join(
                f"<tr><td>{e(a)}</td><td>{x:.1f}</td><td>{y:.1f}</td></tr>" for a, x, y in p["rows"]) + "</table>")
    return "".join(out) + "</html>\n"


def main(argv):
    if hasattr(sys.stdout, "reconfigure"):
        sys.stdout.reconfigure(errors="replace")  # a Windows console cannot show every letter in a name
    def option(name):
        return argv.pop(argv.index(name) + 1) if name in argv and argv.index(name) + 1 < len(argv) else None
    name, only, addons = option("--name"), option("--fights"), option("--addons") or ADDONS
    given = [a for a in argv if not a.startswith("--")]
    code = report_code(given[0] if given else input("Paste the link of your Warcraft Logs report: "))
    if not code:
        raise SystemExit("That is not a report link. It looks like https://forever.warcraftlogs.com/reports/ and 16 letters and numbers.")
    key = warcraftlogs.load(addons)
    if not key:
        raise SystemExit("No Warcraft Logs key yet. Run: python tools/warcraftlogs.py")
    try:
        ask = top.asker(key)
        log = ask('{ reportData { report(code: "%s") { title fights(killType: Encounters) { id name encounterID kill startTime endTime friendlyPlayers }'
                  ' masterData { actors(type: "Player") { id name subType } } } } }' % code)["reportData"]["report"]
        if not log:
            raise SystemExit("That report cannot be read. Set it to Public or Unlisted on Warcraft Logs, then try again.")
        fought = {i for f in log["fights"] or [] if f["encounterID"] for i in f.get("friendlyPlayers") or []}
        actors = [a for a in log["masterData"]["actors"] if a["id"] in fought]
        mine = my_characters(addons)
        me = [a for a in actors if (a["name"].lower() == name.lower() if name else a["name"].lower().replace("-", " ") in mine)]
        if not me:
            print("In this report: " + ", ".join(sorted(a["name"] for a in actors)))
            raise SystemExit("None of those is a character from this PC. Add --name and the character's name.")
        parts, who = [], None
        trees = talents.fetch_trees()
        for a in me:
            for f in pick(log["fights"], a["id"], {int(x) for x in only.split(",")} if only else None):
                seconds = (f["endTime"] - f["startTime"]) / 1000
                print(f"Reading {f['name']}...")
                got = ask('{ reportData { report(code: "%s") { playerDetails(fightIDs: [%d]) events(fightIDs: [%d], dataType: CombatantInfo, limit: 100) { data } %s } } }'
                          % (code, f["id"], f["id"], everything(f["id"], a["id"])))["reportData"]["report"]
                event = next((e for e in got["events"]["data"] if e.get("sourceID") == a["id"]), {"sourceID": a["id"]})
                p = top.who_is_who(got["playerDetails"]).get(a["id"])
                if not p or seconds < 20:
                    print("  skipped: too short, or the log does not say which spec you played")
                    continue
                _, cls, tree = top.really(p, event.get("talentTree"))
                healer = (cls, tree) in {("PRIEST", 1), ("PRIEST", 2), ("PALADIN", 1), ("DRUID", 3), ("SHAMAN", 3)}
                tank = tree == "tank" or (cls, tree) in {("WARRIOR", 3), ("PALADIN", 2)}
                spec = "off-spec tank" if tree == "tank" else next(s for s, t in top.SPECS[cls.title()] if t == tree)
                who = f"{a['name']}, {spec} {cls.title()}"
                you = dict(measure(got, seconds), **at_pull(event))
                wanted, kind = peers_for(ask, f["encounterID"], cls, tree, seconds, code)
                others = look(ask, wanted, cls, tree)
                advice = compare(you, others, "healer" if healer else "tank" if tank else "damage", trees[cls])
                unit, word = ("hps", "healing") if healer else ("dps", "damage")
                about = f"{who}. {'Killed' if f['kill'] else 'Not killed'}, {int(seconds // 60)}:{int(seconds % 60):02d}. You did {you[unit]:.0f} {word} a second"
                if len(others) >= 3:
                    group = "top-ranked players of your spec, in fights about as long where possible" if kind == "ranked" else \
                        "players of your spec in recent runs (dungeons have no rankings, so these are typical, not the best)"
                    about += f"; {len(others)} {group}, did {middle([o[unit] for o in others]):.0f}. Gear and level explain part of that gap."
                    common = {k for o in others for k in o["casts"]} | set(you["casts"])
                    rows = sorted(((k, you["casts"].get(k, 0), middle([o["casts"].get(k, 0) for o in others])) for k in common), key=lambda r: -max(r[1:]))[:12]
                    nothing = "Nothing stands out: you played this much as they did."
                else:
                    about += "."
                    rows, nothing = [], "Too few players of your spec on this one to compare with."
                parts.append({"name": f["name"], "about": about, "advice": advice, "nothing": nothing, "rows": rows})
    except urllib.error.HTTPError as e:
        raise SystemExit("This hour's Warcraft Logs points are used up; try again in an hour." if e.code == 429 else f"Warcraft Logs answered with error {e.code}.")
    except ValueError as e:
        raise SystemExit(f"Warcraft Logs could not read that report: {str(e)[:150]}. A private report must be set to Public or Unlisted.")
    if not parts:
        raise SystemExit("No boss fight or finished dungeon of yours was found in that report.")
    for p in parts:
        print(f"\n{p['name']}\n  {p['about']}")
        for i, (_, h, d) in enumerate(p["advice"] or [(0, p["nothing"], "")]):
            print(f"  {i + 1}. {h}{': ' if d else ''}{d}")
    os.makedirs(OUT, exist_ok=True)
    path = os.path.join(OUT, code + ".html")
    with open(path, "w", encoding="utf-8") as f:
        f.write(page(log["title"] or "Log review", "Compared fight by fight; the first item in each list matters most.", parts))
    print("\nSaved as " + path)
    if "--open" in argv and hasattr(os, "startfile"):
        os.startfile(path)


if __name__ == "__main__":
    main(sys.argv[1:])
