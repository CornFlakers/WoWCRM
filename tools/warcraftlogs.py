"""Stores your own Warcraft Logs API key and checks what the API offers for WoW: Forever.

    python tools/warcraftlogs.py          asks for the key the first time, then checks it
    python tools/warcraftlogs.py --new    asks for a new key
The key is kept in your Windows user folder, outside this project, and is sent only to Warcraft Logs.
A key pasted into WoW CRM in the game (/crm logs) is used first. No key comes with the add-ons.
"""
import base64
import getpass
import glob
import json
import os
import re
import sys
import urllib.error
import urllib.request

KEY = os.path.join(os.path.expanduser("~"), ".wowutils-warcraftlogs.json")
HOSTS = ("https://forever.warcraftlogs.com",)
LOGIN = "https://www.warcraftlogs.com/oauth/token"
AGENT = "addon-data-check/1.0"


def post(url, body, headers):
    req = urllib.request.Request(url, data=body, headers=dict(headers, Accept="application/json", **{"User-Agent": AGENT}))  # without Accept, the Forever site answers 404
    with urllib.request.urlopen(req, timeout=20) as r:
        return json.load(r)


def from_game(text):
    """The key someone pasted into WoW CRM, from its saved settings; None when there is none."""
    m = re.search(r'\["logsKey"\] = \{(.*?)\}', text, re.S)
    got = dict(re.findall(r'\["(id|secret)"\] = "([^"\\]+)"', m[1])) if m else {}
    return got if len(got) == 2 else None


def load(addons=None):
    """Your key: the one pasted in the game, else the one stored by this script, else None."""
    saved = glob.glob(os.path.join(addons, "..", "..", "WTF", "Account", "*", "SavedVariables", "WoWCRM.lua")) if addons else []
    for path in sorted(saved, key=os.path.getmtime, reverse=True):
        with open(path, encoding="utf-8", errors="replace") as f:
            key = from_game(f.read())
        if key:
            return key
    if os.path.exists(KEY):
        with open(KEY, encoding="utf-8") as f:
            return json.load(f)
    return None


def token(key):
    basic = base64.b64encode(f"{key['id']}:{key['secret']}".encode()).decode()
    return post(LOGIN, b"grant_type=client_credentials",
                {"Authorization": "Basic " + basic, "Content-Type": "application/x-www-form-urlencoded"})["access_token"]


def query(host, tok, text):
    answer = post(host + "/api/v2/client", json.dumps({"query": text}).encode(),
                  {"Authorization": "Bearer " + tok, "Content-Type": "application/json"})
    if answer.get("errors"):
        raise ValueError(answer["errors"][0].get("message", "unknown error"))
    return answer["data"]


def main(argv):
    key, asked = None, False
    if "--new" not in argv and os.path.exists(KEY):
        key = load()
    if not key:
        asked = True
        key = {"id": input("Client ID: ").strip(), "secret": getpass.getpass("Client secret (stays hidden while you paste): ").strip()}
    try:
        tok = token(key)
    except urllib.error.HTTPError as e:
        raise SystemExit(f"Warcraft Logs did not accept that key (error {e.code}). Nothing was saved. Try again with --new.")
    except (OSError, ValueError, KeyError) as e:
        raise SystemExit(f"Could not reach Warcraft Logs: {type(e).__name__}. Nothing was saved.")
    if asked:
        with open(KEY, "w", encoding="utf-8") as f:
            json.dump(key, f)
        print("Key accepted and saved to " + KEY)
    for host in HOSTS:
        print("\n" + host)
        try:
            data = query(host, tok, "{ rateLimitData { limitPerHour } worldData { expansions { id name zones { id name encounters { id name } } } } }")
            print("  points per hour:", data["rateLimitData"]["limitPerHour"])
            boss = None
            for x in data["worldData"]["expansions"]:
                print(f"  {x['name']} ({x['id']}): " + ", ".join(f"{z['name']} ({z['id']})" for z in x["zones"][:12]))
                for z in x["zones"]:
                    if z["encounters"] and not boss:
                        boss = z["encounters"][0]
            if boss:
                r = query(host, tok, '{ worldData { encounter(id: %d) { characterRankings(className: "Warrior", specName: "Fury", includeCombatantInfo: true) } } }' % boss["id"])
                ranks = r["worldData"]["encounter"]["characterRankings"]
                rows = ranks.get("rankings") or []
                print(f"  {boss['name']}, Fury Warrior: {len(rows)} rankings; {ranks.get('error', '')}")
                if rows:
                    print("  each has:", ", ".join(sorted(rows[0])))
        except urllib.error.HTTPError as e:
            print(f"  error {e.code}")
        except (OSError, ValueError, KeyError, TypeError, AttributeError) as e:
            print("  no answer:", str(e)[:200] or type(e).__name__)


if __name__ == "__main__":
    main(sys.argv[1:])
