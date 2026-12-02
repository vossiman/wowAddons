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
MARKUPS = (0.08, 0.12, 0.16, 0.20, 0.25, 0.30, 0.40)
ADDONS = Path.home() / "Games/battlenet/drive_c/Program Files (x86)/World of Warcraft/_forever_/Interface/AddOns"
GATHER_SUBS = ("Herb", "Metal & Stone", "Leather", "Cloth", "Elemental", "Cooking")
DAY_MS = 24 * 3600 * 1000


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


def market(house, max_age_s=1800):
    d = fetch(f"m/{house}", max_age_s)
    rows = []
    for it in d["items"]:
        row = dict(zip(d["f"], it["o"]))
        row.update(id=it["id"], name=it["name"], cls=it.get("cls"), sub=it.get("sub"), lvl=it.get("lvl") or 0,
                   commodity=it.get("nc") != 1, sell=it.get("sell") or 0, s=it.get("s"))
        rows.append(row)
    return d["house"], rows


def gold(copper):
    return f"{copper / 10000:.2f}g"


def week_change(row):
    return f"{(row['ask'] / row['open7d'] - 1) * 100:+.0f}%" if row.get("open7d") and row.get("ask") else ""


def cmd_collect(args):
    house, rows = market(args.house, max_age_s=0)
    db = sqlite3.connect(data_dir() / "ah.sqlite")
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


def backtest(series, buy_hours):
    """Buy at the evening lowest price, post once at a fixed markup for 24 hours, dump at market if unsold."""
    pts = [(t, a, s or 0, d) for t, a, s, d in zip(series["t"], series["ask"], series["sold"], series["depth5"]) if a]
    nights = {}
    for i, (t, a, _, d) in enumerate(pts):
        local = dt.datetime.fromtimestamp(t / 1000, TZ)
        if local.hour in buy_hours:
            key = (local - dt.timedelta(hours=12)).date()
            nights.setdefault(key, []).append((i, a, d))
    best = None
    for markup in MARKUPS:
        rets = []
        for buys in nights.values():
            last_i = buys[-1][0]
            buy = statistics.mean(a for _, a, _ in buys) * 1.025
            window = [p for p in pts[last_i + 1:] if p[0] - pts[last_i][0] <= DAY_MS]
            if len(window) < 18:
                continue
            target = buy * (1 + markup)
            if any(price >= target and sold > 0 for _, price, sold, _ in window):
                rets.append(CUT * (1 + markup) - 1)
            else:
                rets.append(window[-1][1] * CUT / buy - 1)
        if len(rets) >= 8 and (best is None or statistics.mean(rets) > best["mean"]):
            best = dict(markup=markup, mean=statistics.mean(rets), wins=sum(r > 0 for r in rets), n=len(rets),
                        worst=min(rets))
    if best:
        depths = [d for buys in nights.values() for _, _, d in buys if d]
        best["depth"] = statistics.median(depths) if depths else 0
        best["usual_buy"] = statistics.median(a for buys in list(nights.values())[-7:] for _, a, _ in buys)
    return best


def cmd_flips(args):
    bankroll = args.gold * 10000
    slot = bankroll / args.slots
    _, rows = market(args.house)
    cands = [r for r in rows if r["commodity"] and r["ask"] and (r["value24"] or 0) >= args.min_traded * 10000
             and r["ask"] * 5 <= slot]
    cands.sort(key=lambda r: -r["value24"])
    results = []
    for r in cands[:args.scan]:
        hist = fetch(f"m/{args.house}/item/{r['id']}?hours=720", 6 * 3600)
        bt = backtest(hist["series"], set(args.buy_hours))
        if not bt or bt["mean"] < 0.05 or bt["wins"] / bt["n"] < 0.6:
            continue
        capacity = bt["depth"] * r["ask"] * 0.25
        bt.update(row=r, stake=min(slot, capacity))
        results.append(bt)
    for b in results:
        b["dear"] = b["row"]["ask"] > b["usual_buy"] * 1.1
    results.sort(key=lambda b: (b["dear"], -b["mean"] * b["stake"]))
    print(f"Bankroll {args.gold}g in {args.slots} slots, buy hours {sorted(args.buy_hours)} (Vienna time), "
          f"{len(cands[:args.scan])} items tested, {len(results)} passed.")
    print("Rule: buy near the lowest price, post once for 24h at the post price, dump at market if unsold.\n")
    print(f"{'item':28} {'now':>8} {'buy below':>9} {'units':>6} {'post at':>8} {'markup':>6} {'avg net':>7} "
          f"{'wins':>6} {'worst':>6} {'exp. profit':>11}")
    left, total = bankroll, 0
    for b in results[:args.top]:
        r = b["row"]
        stake = 0 if b["dear"] else min(b["stake"], max(left, 0))
        units = int(stake // (r["ask"] * 1.025))
        profit = units * r["ask"] * 1.025 * b["mean"]
        left -= units * r["ask"] * 1.025
        total += profit
        flag = " (dear tonight, skip)" if b["dear"] else ""
        print(f"{r['name'][:28]:28} {gold(r['ask']):>8} {gold(b['usual_buy'] * 1.1):>9} {units:>6} "
              f"{gold(r['ask'] * 1.025 * (1 + b['markup'])):>8} {b['markup'] * 100:>5.0f}% {b['mean'] * 100:>6.1f}% "
              f"{b['wins']:>3}/{b['n']:<2} {b['worst'] * 100:>5.0f}% {gold(profit):>11}{flag}")
    print(f"\nExpected profit if history repeats: {gold(total)} on {gold(bankroll - left)} deployed.")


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
    """Compare liquid, discounted commodities with the preceding week's hourly asks."""
    candidates = []
    for row in rows:
        day = [price for price in row.get("s") or [] if price and price > 0]
        if (row["commodity"] and (row.get("ask") or 0) > 0 and (row.get("vol24") or 0) >= 100
                and len(day) >= 18 and statistics.median(day) >= 100 and row["ask"] <= statistics.median(day) * 0.92):
            candidates.append(row)
    flips, missed = [], 0
    shortlist = sorted(candidates, key=lambda r: (-(r.get("value24") or r["vol24"] * r["ask"]), r["id"]))[:50]
    deadline = time.monotonic() + 90
    for index, row in enumerate(shortlist):
        if time.monotonic() >= deadline:
            missed += len(shortlist) - index
            break
        try:
            series = history(row["id"])["series"]
            hours = [(ask, sold or 0) for t, ask, sold in zip(series["t"], series["ask"], series["sold"])
                     if snapshot_ms - 7 * DAY_MS <= t < snapshot_ms and ask and ask > 0]
        except (OSError, HTTPException, EOFError, zlib.error, ValueError, KeyError, TypeError):
            missed += 1
            continue
        if len(hours) < 96:
            continue
        prices = sorted(ask for ask, _ in hours)
        typical = int(statistics.median(prices))
        recent = statistics.median(p for p in row["s"] if p and p > 0)
        target = int(min(typical, recent)) // 100 * 100  # AHGold lists commodities at whole silver.
        ceiling = min(prices[len(prices) // 4], target * 95 // 110)
        support = sum(ask >= target and sold > 0 for ask, sold in hours)
        if row["ask"] > ceiling or support < len(hours) / 5:
            continue
        lower = min(ceiling, prices[len(prices) // 10])
        aligned = hourly_prices(series, snapshot_ms)
        if charts is not None:
            charts[row["id"]] = [aligned.get(i, 0) for i in range(23, 0, -1)] + [row["ask"]]
        flips.append([row["id"], row["name"], row["ask"], lower, ceiling, target, typical,
                      row["vol24"], support, len(hours), row.get("depth5") or 0]
                     + forecast_from_hours(aligned, row["ask"]))
    flips.sort(key=lambda f: (f[2] / f[6], -f[7], f[0]))
    return flips, missed


def cmd_export(args):
    import dropdb
    import export
    drops_path, skills_path = data_dir() / "drops.json", data_dir() / "recipe_skill.json"
    drops = json.loads(drops_path.read_text()) if drops_path.exists() else dropdb.build(data_dir())
    zone_path = data_dir() / "src" / "pf_zones.lua"
    if zone_path.exists() and any(not m.get("zone_id") for m in drops["mobs"]):
        ids = {name: zone_id for zone_id, name in dropdb.read_zones(zone_path).items()}
        for mob in drops["mobs"]:
            if not mob.get("zone_id"):
                mob["zone_id"] = ids.get(mob["zone"].replace("\\'", "'"), 0)
    skills = json.loads(skills_path.read_text()) if skills_path.exists() else {}
    house, rows = market(args.house, max_age_s=1800)
    faction = "H" if house["faction"] == "horde" else "A"
    charts = {}
    flips, missed = flip_shortlist(rows, house["snapshot"],
                                   lambda item: fetch(f"m/{args.house}/item/{item}?hours=720", 6 * 3600, timeout=8), charts=charts)
    target, prices, farms, crafts = export.write_addon(
        Path(args.addons), args.house, house["snapshot"], rows, drops, fetch("recipes", 24 * 3600), skills,
        faction, args.kph, flips=flips, flip_misses=missed, charts=charts)
    print(f"{prices} prices, {farms} farm spots, {crafts} recipes and {len(flips)} flips written to {target}")


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--house", default="eu-2-113", help="market key, default EU PvP Horde")
    sub = ap.add_subparsers(dest="cmd", required=True)
    sub.add_parser("collect", help="store the current hourly snapshot in SQLite").set_defaults(fn=cmd_collect)
    p = sub.add_parser("flips", help="overnight flip shortlist sized to a bankroll")
    p.add_argument("--gold", type=float, required=True)
    p.add_argument("--slots", type=int, default=4, help="split the bankroll over this many items")
    p.add_argument("--buy-hours", type=int, nargs="+", default=[22, 23, 0])
    p.add_argument("--min-traded", type=float, default=300, help="minimum gold traded per day")
    p.add_argument("--scan", type=int, default=150, help="how many candidates to backtest")
    p.add_argument("--top", type=int, default=12)
    p.set_defaults(fn=cmd_flips)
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
    p = sub.add_parser("export", help="write prices, farm spots and recipes into the AHGoldData addon")
    p.add_argument("--addons", default=os.environ.get("AHGOLD_ADDONS", str(ADDONS)))
    p.add_argument("--kph", type=int, default=80, help="kills per hour used to rank farm spots")
    p.set_defaults(fn=cmd_export)
    args = ap.parse_args()
    args.fn(args)


if __name__ == "__main__":
    main()
