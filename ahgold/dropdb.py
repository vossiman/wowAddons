"""Builds expected loot per kill for every vanilla creature from open databases.

Sources: the cmangos classic world database (loot tables, coin, vendor prices) and
pfQuest (spawn points with zone and respawn time). Both are vanilla 1.12 data, so
mobs and rates that WoW Forever changed or added are missing or approximate.
"""
import gzip
from wowhead_fetch import atomic_json
import re
import statistics
import urllib.request
from collections import Counter, defaultdict

SOURCES = {
    "classicdb.sql.gz": "https://raw.githubusercontent.com/cmangos/classic-db/master/Full_DB/ClassicDB_1_12_1_z2815.sql.gz",
    "pf_units.lua": "https://raw.githubusercontent.com/shagu/pfQuest/master/db/units.lua",
    "pf_zones.lua": "https://raw.githubusercontent.com/shagu/pfQuest/master/db/enUS/zones.lua",
}
LOOT_TABLES = ("creature_loot_template", "skinning_loot_template", "reference_loot_template")
VALUE = re.compile(r"'((?:[^'\\]|\\.)*)'|(NULL)|(-?[0-9.eE+-]+)")


def download(src_dir):
    src_dir.mkdir(parents=True, exist_ok=True)
    for name, url in SOURCES.items():
        path = src_dir / name
        if not path.exists():
            print(f"downloading {name}")
            with urllib.request.urlopen(urllib.request.Request(url, headers={"User-Agent": "ahgold/0.1"}), timeout=180) as r:
                path.write_bytes(r.read())


def sql_rows(line):
    """Yields each tuple of one INSERT statement as a list of Python values."""
    pos = line.index(" VALUES ") + 8
    while pos < len(line) and line[pos] == "(":
        pos += 1
        row = []
        while True:
            m = VALUE.match(line, pos)
            if m.group(1) is not None:
                row.append(m.group(1).replace("\\'", "'"))
            elif m.group(2):
                row.append(None)
            else:
                row.append(float(m.group(3)) if any(c in m.group(3) for c in ".eE") else int(m.group(3)))
            pos = m.end()
            if line[pos] == ")":
                break
            pos += 1
        yield row
        pos += 2


def read_sql(path):
    loot = {t: defaultdict(list) for t in LOOT_TABLES}
    creatures, items = {}, {}
    with gzip.open(path, "rt", encoding="utf-8", errors="replace") as f:
        for line in f:
            if not line.startswith("INSERT INTO `"):
                continue
            table = line[13:line.index("`", 13)]
            if table in LOOT_TABLES:
                for entry, item, chance, group, min_or_ref, maxcount, *_ in sql_rows(line):
                    loot[table][entry].append((item, chance, group, min_or_ref, maxcount))
            elif table == "creature_template":
                for r in sql_rows(line):
                    creatures[r[0]] = dict(name=r[1], lo=r[3], hi=r[4], type=r[12], rank=r[33],
                                           coin=(r[54] + r[55]) / 2, loot=r[56], skin=r[58])
            elif table == "item_template":
                for r in sql_rows(line):
                    items[r[0]] = dict(name=r[3], cls=r[1], quality=r[5], sell=r[9])
    return loot, creatures, items


def expected(rows, refs, memo, depth=0):
    """Expected item counts for one roll of a mangos loot template."""
    out = Counter()
    groups = defaultdict(list)
    for row in rows:
        groups[row[2]].append(row)
    for group, members in groups.items():
        chances = [abs(c) / 100 for _, c, *_ in members]
        if group:
            equal = [i for i, c in enumerate(chances) if c == 0]
            share = max(0.0, 1 - sum(chances)) / len(equal) if equal else 0
            chances = [share if c == 0 else c for c in chances]
        for (item, chance, _, min_or_ref, maxcount), p in zip(members, chances):
            if chance < 0 or p <= 0:
                continue
            if min_or_ref < 0:
                ref = -min_or_ref
                if ref not in memo and depth < 6:
                    memo[ref] = expected(refs.get(ref, []), refs, memo, depth + 1)
                for sub_item, n in memo.get(ref, {}).items():
                    out[sub_item] += p * maxcount * n
            else:
                out[item] += p * (min_or_ref + maxcount) / 2
    return out


def read_units(path):
    units, cur = {}, None
    for line in path.read_text(encoding="utf-8").splitlines():
        if line.startswith("  [") and line.endswith("= {"):
            cur = units[int(line[3:line.index("]")])] = dict(spawns=[], fac="")
        elif cur is not None and line.startswith("      ["):
            nums = re.findall(r"-?[0-9.]+", line[line.index("{"):])
            if len(nums) == 4:
                cur["spawns"].append((int(nums[2]), float(nums[3])))
        elif cur is not None and '["fac"]' in line:
            cur["fac"] = line.split('"')[3]
    return units


def read_zones(path):
    return {int(i): name.replace("\\'", "'") for i, name in re.findall(r'\[(\d+)\] = "([^"]*)"', path.read_text(encoding="utf-8"))}


def build(data_dir, *, publish=True):
    src = data_dir / "src"
    download(src)
    loot, creatures, items = read_sql(src / "classicdb.sql.gz")
    units, zones = read_units(src / "pf_units.lua"), read_zones(src / "pf_zones.lua")
    refs, memo = loot["reference_loot_template"], {}
    mobs = []
    for entry, c in creatures.items():
        unit = units.get(entry)
        if not unit or not unit["spawns"] or c["rank"] != 0 or c["type"] == 8 or c["hi"] > 60:
            continue
        by_zone = Counter(z for z, _ in unit["spawns"])
        zone, spawns = by_zone.most_common(1)[0]
        respawn = statistics.median(r for z, r in unit["spawns"] if z == zone)
        drops = expected(loot["creature_loot_template"].get(c["loot"], []), refs, memo)
        skin = expected(loot["skinning_loot_template"].get(c["skin"], []), refs, memo)
        if not drops and not skin:
            continue
        mobs.append(dict(id=entry, name=c["name"], lo=c["lo"], hi=c["hi"], coin=c["coin"], fac=unit["fac"],
                         zone=zones.get(zone, str(zone)), zone_id=zone, spawns=spawns, respawn=respawn,
                         loot=[[i, round(n, 5)] for i, n in drops.items() if n >= 0.0005],
                         skin=[[i, round(n, 5)] for i, n in skin.items() if n >= 0.0005]))
    used = {i for m in mobs for i, _ in m["loot"] + m["skin"]}
    out = dict(mobs=mobs, items={str(i): items[i] for i in used if i in items})
    if publish:
        atomic_json(data_dir / "drops.json", out)
    return out
