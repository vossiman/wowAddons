#!/usr/bin/env python3
"""Auction house helper for WoW Forever, built on the free auctionhouse.tk.gg API."""
import argparse
import datetime as dt
import gzip
import zlib
from http.client import HTTPException
import math
import json
import os
import re
import sqlite3
import statistics
import time
import urllib.request
from pathlib import Path
from zoneinfo import ZoneInfo

from wowhead_fetch import atomic_json

API = "https://auctionhouse.tk.gg/api"
CUT = 0.95
TZ = ZoneInfo("Europe/Vienna")
ADDONS = Path.home() / "Games/battlenet/drive_c/Program Files (x86)/World of Warcraft/_forever_/Interface/AddOns"
GATHER_SUBS = ("Herb", "Metal & Stone", "Leather", "Cloth", "Elemental", "Cooking")
DAY_MS = 24 * 3600 * 1000
HOUR_MS = 3600 * 1000
FLIP_HOLD_HOURS = 48
RECENT_HOURS = 72


def data_dir():
    base = os.environ.get("AHGOLD_DATA") or Path(os.environ.get("XDG_DATA_HOME", Path.home() / ".local/share")) / "ahgold"
    path = Path(base)
    (path / "cache").mkdir(parents=True, exist_ok=True)
    return path


def fetch(path, max_age_s, *, timeout=60):
    cache = data_dir() / "cache" / (path.strip("/").replace("/", "_").replace("?", "_") + ".json")
    if cache.exists() and time.time() - cache.stat().st_mtime < max_age_s:
        try:
            return json.loads(cache.read_text())
        except (ValueError, UnicodeError):
            pass
    req = urllib.request.Request(f"{API}/{path}", headers={"User-Agent": "ahgold/0.1", "Accept-Encoding": "gzip"})
    with urllib.request.urlopen(req, timeout=timeout) as resp:
        raw = resp.read()
        if resp.headers.get("Content-Encoding") == "gzip":
            raw = gzip.decompress(raw)
    parsed = json.loads(raw)
    atomic_json(cache, parsed)
    time.sleep(0.5)
    return parsed


def hour_key(ms):
    """The stored hour a timestamp belongs to. The feed publishes around minute 20, far from both edges of the
    clock hour, so two snapshots an hour apart never share a key."""
    return int(ms // HOUR_MS)


def whole(value):
    """A non-negative whole number from the feed, or None. Booleans and text never pass."""
    if type(value) is float and value.is_integer():
        value = int(value)
    return value if type(value) is int and value >= 0 else None


def market(house, max_age_s=1800):
    """Reads the market feed into typed rows. The export writes these values into Lua that the game executes."""
    d = fetch(f"m/{house}", max_age_s)
    record = d["house"]
    if (not whole(record.get("snapshot")) or record.get("faction") not in ("horde", "alliance", "neutral")
            or not re.fullmatch(r"[a-z]{2}", str(record.get("region")))):
        raise ValueError("market feed: malformed house record")
    rows, rejected = [], 0
    for it in d["items"]:
        values = it.get("o")
        hourly = [it.get("s"), it.get("v")]
        if (not whole(it.get("id")) or type(it.get("name")) is not str or type(values) is not list
                or any(h is not None and type(h) is not list for h in hourly)):
            rejected += 1
            continue
        row = {key: whole(value) for key, value in zip(d["f"], values)}
        # A missing price is a normal null. A price that is present but not a whole number is a broken feed.
        if any(raw is not None and whole(raw) is None
               for key, raw in zip(d["f"], values) if key in ("ask", "vol24", "depth5")):
            rejected += 1
            continue
        # The same holds for the hourly arrays: nulls are gaps, anything else must be a whole number.
        if any(p is not None and whole(p) is None for series in hourly for p in series or []):
            rejected += 1
            continue
        row.update(id=it["id"], name=it["name"], cls=it.get("cls"), sub=it.get("sub"), lvl=whole(it.get("lvl")) or 0,
                   commodity=it.get("nc") != 1, sell=whole(it.get("sell")) or 0, q=it.get("q"),
                   s=hourly[0] and [whole(p) for p in hourly[0]], v=hourly[1] and [whole(p) for p in hourly[1]])
        rows.append(row)
    if not rows or rejected > len(d["items"]) / 20:
        raise ValueError(f"market feed: {rejected} of {len(d['items'])} items malformed")
    return record, rows


def gold(copper):
    return f"{copper / 10000:.2f}g"


def week_change(row):
    return f"{(row['ask'] / row['open7d'] - 1) * 100:+.0f}%" if row.get("open7d") and row.get("ask") else ""


def cmd_collect(args):
    house, rows = market(args.house, max_age_s=0)
    db = open_db()
    store_hours(db, args.house, house["snapshot"], rows)
    db.execute("CREATE TABLE IF NOT EXISTS item(id INTEGER PRIMARY KEY, name TEXT, cls TEXT, sub TEXT, lvl INTEGER)")
    db.execute("CREATE TABLE IF NOT EXISTS snap(house TEXT, t INTEGER, id INTEGER, ask INTEGER, listed INTEGER,"
               " depth5 INTEGER, median INTEGER, vol24 INTEGER, value24 INTEGER, PRIMARY KEY(house, t, id)) WITHOUT ROWID")
    db.executemany("INSERT OR REPLACE INTO item VALUES (?,?,?,?,?)",
                   [(r["id"], r["name"], r["cls"], r["sub"], r["lvl"]) for r in rows])
    before = db.total_changes
    db.executemany("INSERT OR IGNORE INTO snap VALUES (?,?,?,?,?,?,?,?,?)",
                   [(args.house, house["snapshot"], r["id"], r["ask"], r["listed"], r["depth5"], r["median"],
                     r["vol24"], r["value24"]) for r in rows])
    added = db.total_changes - before
    db.commit()
    snaps = db.execute("SELECT COUNT(DISTINCT t) FROM snap WHERE house = ?", (args.house,)).fetchone()[0]
    stamp = dt.datetime.fromtimestamp(house["snapshot"] / 1000, TZ).strftime("%Y-%m-%d %H:%M")
    print(f"snapshot {stamp}: {added} new rows, {snaps} snapshots stored in {data_dir() / 'ah.sqlite'}")


def open_db():
    db = sqlite3.connect(data_dir() / "ah.sqlite", timeout=30)
    db.execute("CREATE TABLE IF NOT EXISTS hour(house TEXT, id INTEGER, h INTEGER, ask INTEGER, sold INTEGER,"
               " depth INTEGER, PRIMARY KEY(house, id, h)) WITHOUT ROWID")
    return db


def flip_candidate(row):
    """Liquid commodities only: gear prices by item ID ignore random suffixes."""
    day = [p for p in row.get("s") or [] if p and p > 0]
    return bool(row["commodity"] and (row.get("ask") or 0) > 0 and (row.get("vol24") or 0) >= 100
                and len(day) >= 18 and statistics.median(day) >= 100)


def store_hours(db, house, snapshot_ms, rows):
    """Every market row carries its last 24 hourly asks and sales, so one fetch a day keeps the store gap-free."""
    now = hour_key(snapshot_ms)
    points = []
    for r in rows:
        # Kept for every commodity: a good that is quiet today still needs these hours once it trades again.
        if not r["commodity"] or not r.get("s"):
            continue
        sold = r.get("v") or []
        for i, ask in enumerate(r["s"]):
            units = sold[i] if i < len(sold) else None
            # A sold-out hour has no lowest price but may have sales, which the volume gate needs.
            if ask or units:
                h = now - (len(r["s"]) - 1 - i)
                points.append((house, r["id"], h, ask or None, units, r.get("depth5") if h == now else None))
    db.executemany("INSERT INTO hour VALUES (?,?,?,?,?,?) ON CONFLICT(house, id, h) DO UPDATE SET"
                   " ask = COALESCE(excluded.ask, ask), sold = COALESCE(excluded.sold, sold),"
                   " depth = COALESCE(excluded.depth, depth)", points)
    db.execute("DELETE FROM hour WHERE house = ? AND h < ?", (house, now - 31 * 24))
    return len(points)


def local_series(db, house, item_id):
    rows = db.execute("SELECT h, ask, sold, depth FROM hour WHERE house = ? AND id = ? ORDER BY h",
                      (house, item_id)).fetchall()
    return {"t": [r[0] * HOUR_MS for r in rows], "ask": [r[1] for r in rows], "sold": [r[2] for r in rows],
            "depth5": [r[3] for r in rows]}


def week_of(snapshot_ms):
    """The stored hour keys one week covers: the 168 hours that end with the snapshot's own hour."""
    now = hour_key(snapshot_ms)
    return now - 167, now


def history_source(db, house, snapshot_ms, deadline):
    """Serves hourly prices from the local store and backfills an item from the API once, while time allows."""
    first, last = week_of(snapshot_ms)

    def history(item_id):
        have = db.execute("SELECT COUNT(ask) FROM hour WHERE house = ? AND id = ? AND h BETWEEN ? AND ?",
                          (house, item_id, first, last)).fetchone()[0]
        if have < 96:
            if time.monotonic() >= deadline:
                raise TimeoutError("history backfill budget spent")
            series = fetch(f"m/{house}/item/{item_id}?hours=720", 6 * 3600, timeout=8)["series"]
            depth = series.get("depth5") or [None] * len(series["t"])
            # Hours already stored from a market row lack depth. The item history supplies it.
            db.executemany("INSERT INTO hour VALUES (?,?,?,?,?,?) ON CONFLICT(house, id, h) DO UPDATE SET"
                           " sold = COALESCE(sold, excluded.sold), depth = COALESCE(depth, excluded.depth)",
                           [(house, item_id, hour_key(t), whole(ask) or None, whole(sold), whole(d))
                            for t, ask, sold, d in zip(series["t"], series["ask"], series["sold"], depth)
                            if whole(t) and (whole(ask) or whole(sold))])
            db.commit()
        return {"series": local_series(db, house, item_id)}
    return history


def flip_levels(hours, day, recent):
    """The one flip rule: typical price, resale target, buy ceiling, good-buy price and target support.

    `recent` holds the last three days of prices: a falling market pulls the target down with it."""
    prices = sorted(ask for ask, _ in hours)
    typical = int(statistics.median(prices))
    target = int(min(typical, *(statistics.median(x) for x in (day, recent) if x))) // 100 * 100  # Whole silver.
    ceiling = min(prices[len(prices) // 4], target * 95 // 110)
    support = sum(ask >= target and (sold or 0) > 0 for ask, sold in hours)
    return typical, target, ceiling, min(ceiling, prices[len(prices) // 10]), support


def backtest_rule(points, hold_hours=FLIP_HOLD_HOURS):
    """Replays the flip rule over one item's (hour, ask, sold, depth) rows, one open position at a time.

    Returns the closed trades and the set of hours the rule was evaluated on."""
    trades, tested, free_at = [], set(), 0
    last = points[-1][0] if points else 0
    for i, (h, ask, _, depth) in enumerate(points):
        # As in the export, the week and the day both end with the signal hour itself.
        stored = [p for p in points[max(0, i - 167):i + 1] if p[0] > h - 168]
        week = [p for p in stored if p[1]]
        asks = [p[1] for p in week if p[0] > h - 24]
        # A signal needs a price in its own hour, and a position needs its whole holding period in the store.
        if not ask or len(week) < 96 or len(asks) < 18 or h + hold_hours > last:
            continue
        tested.add(h)
        if (h < free_at or statistics.median(asks) < 100
                or sum(p[2] or 0 for p in stored if p[0] > h - 24) < 100):
            continue
        _, target, ceiling, _, support = flip_levels([(p[1], p[2]) for p in week], asks,
                                                     [p[1] for p in week if p[0] > h - RECENT_HOURS])
        if ceiling <= 0 or ask > ceiling or support < len(week) / 5:
            continue
        ahead = [p for p in points[i + 1:i + 1 + hold_hours] if p[0] - h <= hold_hours and p[1]]
        # A sale needs units sold in the same hour the lowest price stood at or above the target.
        sale = next((p for p in ahead if p[1] >= target and (p[2] or 0) > 0), None)
        held = sale[0] - h if sale else hold_hours
        # Without a sale and without a price near the end of the hold, the outcome is unknown. The position
        # still ties up the item for the whole hold, and it is reported apart from the settled trades.
        known = sale or (ahead and ahead[-1][0] - h >= hold_hours * 0.9)
        trades.append(dict(h=h, filled=sale is not None, hours=held, stake=(depth or 0) * ask,
                           ret=(target if sale else ahead[-1][1]) * CUT / ask - 1 if known else None))
        free_at = h + held + 1
    return trades, tested


def cmd_backtest(args):
    db = open_db()
    trades, tested, unresolved = [], set(), 0
    for (item_id,) in db.execute("SELECT DISTINCT id FROM hour WHERE house = ?", (args.house,)).fetchall():
        found, hours = backtest_rule(db.execute("SELECT h, ask, sold, depth FROM hour WHERE house = ? AND id = ? ORDER BY h",
                                                (args.house, item_id)).fetchall(), args.hold)
        trades += [t for t in found if t["ret"] is not None]
        unresolved += sum(t["ret"] is None for t in found)
        tested |= hours
    if not tested:
        print("Nothing to replay. The hourly store needs over a week of prices: run export a few times first.")
        return
    days = len(tested) / 24
    print(f"Flip rule replayed over {days:.1f} days of stored prices, hold up to {args.hold}h, buy at the lowest listing.")
    print("A sale counts only in an hour where the lowest price stood at or above the target and units sold."
          " Unsold stock exits at market.")
    print(f"{unresolved} more signals had no price near the end of their hold. Their outcome is unknown and they are"
          " not in the figures below.\n")
    for label, group in (("all signals", trades),
                         ("at least 5g of stock near the price", [t for t in trades if t["stake"] >= 50000]),
                         ("stock near the price unknown", [t for t in trades if not t["stake"]])):
        if group:
            rets = [t["ret"] for t in group]
            print(f"{label:38} {len(group):5} trades  {len(group) / days:5.1f}/day  sold {100 * sum(t['filled'] for t in group) / len(group):3.0f}%"
                  f"  mean {100 * statistics.mean(rets):+6.1f}%  median {100 * statistics.median(rets):+6.1f}%"
                  f"  losers {100 * sum(r < 0 for r in rets) / len(rets):3.0f}%  median hold {statistics.median(t['hours'] for t in group):.0f}h")


def positive_int(text):
    value = int(text)
    if value < 1:
        raise argparse.ArgumentTypeError("must be at least 1")
    return value


def gold_share(copper):
    """Share of the wallet for one item: a quarter while the bankroll is under 100g, a tenth above."""
    return copper / (4 if copper < 1000000 else 10)


def cmd_flips(args):
    house, rows = market(args.house)
    db = open_db()
    store_hours(db, args.house, house["snapshot"], rows)
    db.commit()
    flips, missed = flip_shortlist(rows, house["snapshot"],
                                   history_source(db, args.house, house["snapshot"], time.monotonic() + 90))
    slot = gold_share(args.gold * 10000)
    buys = []
    for f in flips:
        item, name, ask, _, ceiling, target, _, volume = f[:8]
        units = int(min(slot // ask, volume // 100, f[10]))
        if ask <= ceiling and units > 0:
            buys.append((units * (target * CUT - ask), name, ask, ceiling, target, units))
    stamp = dt.datetime.fromtimestamp(house["snapshot"] / 1000, TZ).strftime("%H:%M")
    print(f"{len(buys)} of {len(flips)} tracked goods were at or below their ceiling at {stamp}"
          f"{f' ({missed} without history yet)' if missed else ''}. Up to {gold(slot)} per item.\n")
    print(f"{'item':28} {'now':>8} {'buy up to':>9} {'sell at':>8} {'units':>6} {'profit if sold':>14}")
    for profit, name, ask, ceiling, target, units in sorted(buys, reverse=True)[:args.top]:
        print(f"{name[:28]:28} {gold(ask):>8} {gold(ceiling):>9} {gold(target):>8} {units:>6} {gold(profit):>14}")


def cmd_gather(args):
    _, rows = market(args.house)
    rows = [r for r in rows if r["cls"] == "Trade Goods" and r["sub"] in GATHER_SUBS and r["ask"]
            and r["lvl"] <= args.max_lvl and (r["vol24"] or 0) >= 200]
    rows.sort(key=lambda r: -r["ask"])
    print(f"Gathered materials up to item level {args.max_lvl}, at least 200 sold per day, by unit price.\n")
    print(f"{'item':26} {'type':14} {'lvl':>3} {'price':>8} {'sold/day':>9} {'gold/day':>9} {'7d':>6}")
    for r in rows[:args.top]:
        print(f"{r['name'][:26]:26} {r['sub']:14} {r['lvl']:>3} {gold(r['ask']):>8} {r['vol24']:>9} "
              f"{(r['value24'] or 0) // 10000:>8}g {week_change(r):>6}")


def cmd_crafts(args):
    recipes = fetch("recipes", 24 * 3600)
    _, rows = market(args.house)
    by_id = {r["id"]: r for r in rows}
    vendor = {int(k): v for k, v in recipes["vendor"].items()}
    out = []
    for rec in recipes["recipes"]:
        product = by_id.get(rec["item"])
        if not product or not product["ask"] or (args.prof and args.prof.lower() not in rec["prof"].lower()):
            continue
        costs = [min(p for p in (vendor.get(i), (by_id.get(i) or {}).get("ask")) if p) * q
                 if vendor.get(i) or (by_id.get(i) or {}).get("ask") else None for i, q in rec["r"]]
        if None in costs or not costs:
            continue
        cost = sum(costs)
        profit = product["ask"] * rec["qty"] * CUT - cost
        sold = (product["vol24"] or 0) / rec["qty"]
        if profit > 0 and sold >= args.min_sold and cost <= args.max_cost * 10000:
            out.append((profit, cost, sold, rec, product))
    out.sort(key=lambda o: -o[0] * min(o[2], 50))
    print(f"{'recipe':32} {'profession':14} {'cost':>8} {'profit':>8} {'margin':>7} {'sold/day':>9} {'7d':>6}")
    for profit, cost, sold, rec, product in out[:args.top]:
        print(f"{rec['name'][:32]:32} {rec['prof'][:14]:14} {gold(cost):>8} {gold(profit):>8} "
              f"{profit / cost * 100:>6.0f}% {sold:>9.0f} {week_change(product):>6}")


def cmd_dropdb(args):
    import dropdb
    out = dropdb.build(data_dir())
    print(f"{len(out['mobs'])} mobs and {len(out['items'])} items written to {data_dir() / 'drops.json'}")


def cmd_auctionator_snapshot(args):
    from auctionator_snapshots import capture
    count = capture(data_dir(), Path(args.addons))
    print(f"{count} new Auctionator price slices")


def cmd_wowhead(args):
    import wowhead
    try:
        report = wowhead.run(data_dir(), lambda: market(args.house),
                             lambda: fetch("recipes", 24 * 3600), args.pages)
    except ValueError as exc:
        raise SystemExit(f"Forever import stopped: {exc}. See {data_dir() / 'wowhead_report.json'}") from exc
    print(f"Imported {report['items']} item sources and {report['mobs']} mobs. "
          f"See {data_dir() / 'wowhead_report.json'} for recipe joins and coverage.")


def hourly_prices(series, snapshot_ms):
    hour = 3600000
    # Match the nearest observation to each hour relative to this snapshot.
    prices, closest = {}, {}
    for stamp, price in zip(series["t"], series["ask"]):
        age = snapshot_ms - stamp
        offset = (age + hour // 2) // hour
        if age <= 0 or offset <= 0 or type(price) not in (int, float) or not math.isfinite(price) or price <= 0:
            continue
        distance = (abs(age - offset * hour), -stamp)
        if offset not in closest or distance < closest[offset]:
            closest[offset], prices[offset] = distance, price
    return prices


def forecast_from_hours(prices, current_ask):
    forecast = []
    for horizon in (6, 24):
        outcomes = []
        for days_ago in range(1, 31):
            start = days_ago * 24
            past = prices.get(start)
            later = prices.get(start - horizon)
            if (start > horizon and past and later
                    and current_ask * 0.8 <= past <= current_ask * 1.2):
                outcomes.append(current_ask * later / past)
        if len(outcomes) >= 5:
            quartiles = statistics.quantiles(outcomes, n=4, method="inclusive")
            forecast.extend([len(outcomes), *(round(value) for value in quartiles)])
        else:
            forecast.extend([len(outcomes), 0, 0, 0])
    return forecast


def flip_forecast(series, snapshot_ms, current_ask):
    return forecast_from_hours(hourly_prices(series, snapshot_ms), current_ask)


def flip_shortlist(rows, snapshot_ms, history, *, charts=None):
    """Price levels for every liquid commodity. The game lists the ones priced at or below their ceiling."""
    flips, missed = [], 0
    candidates = sorted((r for r in rows if flip_candidate(r)),
                        key=lambda r: (-(r.get("value24") or r["vol24"] * r["ask"]), r["id"]))
    first, last = week_of(snapshot_ms)
    for row in candidates:
        try:
            series = history(row["id"])["series"]
            stamped = [(hour_key(t), ask, sold or 0) for t, ask, sold in zip(series["t"], series["ask"], series["sold"])
                       if first <= hour_key(t) <= last and ask and ask > 0]
        except (OSError, HTTPException, EOFError, zlib.error, ValueError, KeyError, TypeError):
            missed += 1
            continue
        hours = [(ask, sold) for _, ask, sold in stamped]
        if len(hours) < 96:
            continue
        typical, target, ceiling, lower, support = flip_levels(hours, [p for p in row["s"] if p and p > 0],
                                                               [ask for h, ask, _ in stamped if h > last - RECENT_HOURS])
        if ceiling <= 0 or support < len(hours) / 5:
            continue
        aligned = hourly_prices(series, snapshot_ms)
        if charts is not None:
            charts[row["id"]] = [aligned.get(i, 0) for i in range(23, 0, -1)] + [row["ask"]]
        flips.append([row["id"], row["name"], row["ask"], lower, ceiling, target, typical,
                      row["vol24"], support, len(hours), row.get("depth5") or 0]
                     + forecast_from_hours(aligned, row["ask"]))
    flips.sort(key=lambda f: (f[2] / f[6], -f[7], f[0]))
    return flips, missed


def cmd_export(args):
    import export
    # The choice is remembered, so the hourly timer keeps exporting what the owner last asked for.
    settings_path = data_dir() / "settings.json"
    settings = json.loads(settings_path.read_text()) if settings_path.exists() else {}
    if args.extras is not None and settings.get("extras") != args.extras:
        settings["extras"] = args.extras
        atomic_json(settings_path, settings)
    drops, recipes, skills = {"mobs": [], "items": {}}, {"recipes": [], "vendor": {}}, {}
    if settings.get("extras"):
        import dropdb
        drops_path, skills_path = data_dir() / "drops.json", data_dir() / "recipe_skill.json"
        drops = json.loads(drops_path.read_text()) if drops_path.exists() else dropdb.build(data_dir())
        zone_path = data_dir() / "src" / "pf_zones.lua"
        if zone_path.exists() and any(not m.get("zone_id") for m in drops["mobs"]):
            ids = {name: zone_id for zone_id, name in dropdb.read_zones(zone_path).items()}
            for mob in drops["mobs"]:
                if not mob.get("zone_id"):
                    mob["zone_id"] = ids.get(mob["zone"].replace("\\'", "'"), 0)
        skills = json.loads(skills_path.read_text()) if skills_path.exists() else {}
        recipes = fetch("recipes", 24 * 3600)
    house, rows = market(args.house, max_age_s=1800)
    faction = "H" if house["faction"] == "horde" else "A"
    db = open_db()
    store_hours(db, args.house, house["snapshot"], rows)
    db.commit()
    charts = {}
    flips, missed = flip_shortlist(rows, house["snapshot"],
                                   history_source(db, args.house, house["snapshot"], time.monotonic() + 90), charts=charts)
    target, prices, farms, crafts = export.write_addon(
        Path(args.addons), args.house, house["snapshot"], rows, drops, recipes, skills,
        faction, args.kph, flips=flips, flip_misses=missed, charts=charts,
        identity=dict(region=house["region"], faction=house["faction"].capitalize(),
                      # An unrecognised group gets a name no character matches, so the addon refuses to trade on it.
                      ruleset={1: "PvP", 2: "PvE", 4: "RP", 5: "RPPvP"}.get(house.get("grp"), "unknown")))
    print(f"{prices} prices and {len(flips)} flip goods ({missed} without history yet), "
          f"{farms} farm spots, {crafts} recipes written to {target}")


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--house", default="eu-2-113", help="market key, default EU PvP Horde")
    sub = ap.add_subparsers(dest="cmd", required=True)
    sub.add_parser("collect", help="store the current hourly snapshot in SQLite").set_defaults(fn=cmd_collect)
    p = sub.add_parser("flips", help="goods at or below their buy ceiling at the last snapshot")
    p.add_argument("--gold", type=float, required=True)
    p.add_argument("--top", type=int, default=20)
    p.set_defaults(fn=cmd_flips)
    p = sub.add_parser("backtest", help="replay the flip rule over the local hourly price store")
    p.add_argument("--hold", type=positive_int, default=FLIP_HOLD_HOURS, help="hours before unsold stock exits at market")
    p.set_defaults(fn=cmd_backtest)
    p = sub.add_parser("gather", help="what to farm at a given level")
    p.add_argument("--max-lvl", type=int, default=60)
    p.add_argument("--top", type=int, default=25)
    p.set_defaults(fn=cmd_gather)
    p = sub.add_parser("crafts", help="profitable recipes at current prices")
    p.add_argument("--prof")
    p.add_argument("--max-cost", type=float, default=1e9, help="maximum material cost in gold")
    p.add_argument("--min-sold", type=float, default=20)
    p.add_argument("--top", type=int, default=25)
    p.set_defaults(fn=cmd_crafts)
    sub.add_parser("dropdb", help="rebuild the drop table from the open vanilla databases").set_defaults(fn=cmd_dropdb)
    p = sub.add_parser("auctionator-snapshot", help="archive changed on-disk Auctionator prices in SQLite")
    p.add_argument("--addons", default=os.environ.get("AHGOLD_ADDONS", str(ADDONS)))
    p.set_defaults(fn=cmd_auctionator_snapshot)
    p = sub.add_parser("wowhead", help="import Forever recipe, item and NPC records")
    p.add_argument("--pages", type=Path, help="read saved pages by hostname/path, without remote Wowhead access")
    p.set_defaults(fn=cmd_wowhead)
    p = sub.add_parser("export", help="write prices and flip levels into the AHGoldData addon")
    p.add_argument("--addons", default=os.environ.get("AHGOLD_ADDONS", str(ADDONS)))
    p.add_argument("--kph", type=int, default=80, help="kills per hour used to rank farm spots")
    p.add_argument("--extras", action=argparse.BooleanOptionalAction,
                   help="export the parked farm and recipe data too; remembered until --no-extras")
    p.set_defaults(fn=cmd_export)
    args = ap.parse_args()
    args.fn(args)


if __name__ == "__main__":
    main()
