from http.client import IncompleteRead
import importlib.util
import sys
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
spec = importlib.util.spec_from_file_location("ahgold_cli", ROOT / "ahgold.py")
cli = importlib.util.module_from_spec(spec)
spec.loader.exec_module(cli)
sys.path.remove(str(ROOT))


class FlipTests(unittest.TestCase):
    def test_weekly_limits_exclude_ineligible_rows(self):
        snapshot = 100 * cli.DAY_MS
        history = {"series": {"t": [snapshot - hour * 3600000 for hour in range(1, 169)],
                              "ask": [500] * 23 + [400] * 45 + [500] * 100, "sold": [2] * 168}}
        row = dict(id=4371, name="Bronze Tube", ask=390, commodity=True, vol24=800, s=[500] * 24)
        rows = [row, dict(row, id=1, ask=401), dict(row, id=2, commodity=False),
                dict(row, id=3, vol24=99)]
        charts = {}
        flips, misses = cli.flip_shortlist(rows, snapshot, lambda _: history, charts=charts)
        self.assertEqual(charts[4371], [500]*23 + [390])
        # 45 hours at 400 before a rebound day pull the target down to 400, though the week and the day sit at 500.
        # A good priced above its ceiling stays in the export: a later scan in game may find it cheaper.
        self.assertEqual(([f[:10] for f in flips], misses),
                         ([[4371, "Bronze Tube", 390, 345, 345, 400, 500, 800, 167, 167],
                           [1, "Bronze Tube", 401, 345, 345, 400, 500, 800, 167, 167]], 0))
        # The week is the 168 stored hours that end with the snapshot's own hour, as in the backtest.
        self.assertEqual(cli.week_of(snapshot), (100 * 24 - 167, 100 * 24))
        # A hole in the timestamped history stays at that hour; a future price cannot fill it.
        history["series"]["t"][4] = snapshot + 3600000
        cli.flip_shortlist(rows, snapshot, lambda _: history, charts=charts)
        self.assertEqual(charts[4371][-6], 0)
        self.assertEqual(charts[4371][-1], 390)
        history["series"]["t"] = [snapshot - 8 * cli.DAY_MS] * 168
        self.assertEqual(cli.flip_shortlist([row], snapshot, lambda _: history), ([], 0))


    def test_forecast_uses_only_completed_horizons_and_shows_losses(self):
        hour = 3600000
        anchor = 800
        prices = {anchor - d*24: 100 for d in range(1, 11)}
        prices.update({anchor - d*24 + 6: 70 for d in range(1, 11)})
        prices[anchor] = prices[anchor + 6] = 9000
        series = {"t": [t*hour for t in prices], "ask": list(prices.values())}
        self.assertEqual(cli.flip_forecast(series, anchor*hour, 100),
                         [10, 70, 70, 70, 9, 100, 100, 100])
        self.assertEqual(cli.flip_forecast(series, anchor*hour, 20),
                         [0]*8)
        self.assertEqual(cli.flip_forecast({"t": [], "ask": []}, anchor*hour, 100), [0]*8)

    def test_hour_alignment_handles_jitter_and_duplicate_observations(self):
        hour = 3600000
        stamp = 800 * hour - 5000
        points = []
        for day in range(1, 11):
            start = stamp - day * 24 * hour
            points.extend([(start + 5000, 100), (start + 6*hour - 5000, 80),
                           (start + 6*hour + 15000, 300)])
        series = {"t": [t for t, _ in points], "ask": [p for _, p in points]}
        self.assertEqual(cli.flip_forecast(series, stamp, 100), [10, 80, 80, 80, 9, 100, 100, 100])

    def test_hourly_store_fills_from_market_rows_and_serves_history_without_the_api(self):
        import sqlite3
        db = sqlite3.connect(":memory:")
        db.execute("CREATE TABLE hour(house TEXT, id INTEGER, h INTEGER, ask INTEGER, sold INTEGER, depth INTEGER,"
                   " PRIMARY KEY(house, id, h)) WITHOUT ROWID")
        hour = cli.HOUR_MS
        row = dict(id=7, name="Tin Bar", ask=450, commodity=True, vol24=800, depth5=40,
                   s=[500] * 23 + [450], v=[3] * 24)
        quiet = dict(row, id=8, vol24=10)  # too quiet to flip today, but its hours are kept for later
        gear = dict(row, id=9, commodity=False)
        for day in range(8, 0, -1):  # one fetch a day, each carrying 24 hourly points
            snapshot = (1000 - (day - 1) * 24) * hour + 23 * 60000
            cli.store_hours(db, "h", snapshot, [row, quiet, gear])
        self.assertEqual(db.execute("SELECT COUNT(*), COUNT(DISTINCT id) FROM hour").fetchone(), (384, 2))
        self.assertEqual(db.execute("SELECT COUNT(*) FROM hour WHERE id = 9").fetchone(), (0,))
        self.assertEqual(db.execute("SELECT ask, sold, depth FROM hour WHERE h = 1000").fetchone(), (450, 3, 40))
        calls = []
        original, cli.fetch = cli.fetch, lambda *a, **k: calls.append(a) or {"series": {"t": [], "ask": [], "sold": []}}
        try:
            history = cli.history_source(db, "h", snapshot, deadline=float("inf"))
            flips, misses = cli.flip_shortlist([row, quiet, gear], snapshot, history)
            self.assertEqual((calls, misses, [f[:7] for f in flips]), ([], 0, [[7, "Tin Bar", 450, 431, 431, 500, 500]]))
            history(99)  # an unknown item is backfilled from the API
            self.assertEqual(len(calls), 1)
            # A backfill adds depth to hours that a market row stored without it, and keeps known values.
            db.execute("INSERT INTO hour VALUES ('h', 50, 990, 500, NULL, NULL), ('h', 50, 991, 500, 4, 7)")
            cli.fetch = lambda *a, **k: {"series": {"t": [990 * hour, 991 * hour, "bad"], "ask": [480, 480, 480],
                                                    "sold": [2, 9, 1], "depth5": [30, 99, 1]}}
            history(50)
            self.assertEqual(db.execute("SELECT h, ask, sold, depth FROM hour WHERE id = 50 ORDER BY h").fetchall(),
                             [(990, 500, 2, 30), (991, 500, 4, 7)])
            with self.assertRaises(TimeoutError):
                cli.history_source(db, "h", snapshot, deadline=0)(98)
        finally:
            cli.fetch = original

    def test_backtest_buys_at_the_ceiling_and_counts_a_sale_only_after_the_target_trades(self):
        calm = [(h, 500, 10, 30) for h in range(200)]
        dip = [(200, 400, 10, 30)]
        recovery = [(h, 500, 10, 30) for h in range(201, 260)]
        trades, tested = cli.backtest_rule(calm + dip + recovery)
        self.assertEqual([(t["h"], t["filled"], t["hours"], round(t["ret"], 4)) for t in trades],
                         [(200, True, 1, round(500 * 0.95 / 400 - 1, 4))])
        # Hours count as tested from the 96th stored hour until a full holding period no longer fits.
        self.assertEqual((min(tested), max(tested)), (95, 259 - cli.FLIP_HOLD_HOURS))
        stuck = [(h, 380, 0, 30) for h in range(201, 260)]
        unsold = cli.backtest_rule(calm + dip + stuck)[0][0]
        self.assertEqual((unsold["filled"], round(unsold["ret"], 4)), (False, round(380 * 0.95 / 400 - 1, 4)))
        # The target showing for an hour without a sale, then sales only at a lower price, is not a sale at the target.
        tease = [(201, 500, 0, 30)] + [(h, 380, 5, 30) for h in range(202, 260)]
        self.assertEqual(cli.backtest_rule(calm + dip + tease)[0][0]["filled"], False)
        self.assertEqual(cli.backtest_rule(calm + [(200, 440, 10, 30)] + recovery)[0], [], "above the ceiling: no trade")
        # A three-day slide pulls the target to that slide's median, even when the last day bounced back.
        slide = ([(h, 600, 10, 30) for h in range(128)] + [(h, 450, 10, 30) for h in range(128, 177)]
                 + [(h, 520, 10, 30) for h in range(177, 200)])
        bounce = [(h, 450, 10, 30) for h in range(201, 260)]
        late = lambda trades: [(t["h"], t["filled"], round(t["ret"], 4)) for t in trades if t["h"] >= 200]
        self.assertEqual(late(cli.backtest_rule(slide + dip + bounce)[0]), [], "the old 500 target would buy at 400")
        cheap = cli.backtest_rule(slide + [(200, 300, 10, 30)] + bounce)[0]
        self.assertEqual(late(cheap), [(200, True, round(400 * 0.95 / 300 - 1, 4))])
        quiet = [(h, 500, 2, 30) for h in range(200)]
        self.assertEqual(cli.backtest_rule(quiet + dip + recovery)[0], [], "under 100 sold a day: no trade")
        # A signal without a full holding period of later prices is left open, not settled early.
        self.assertEqual(cli.backtest_rule(calm + dip + recovery[:30]), ([], set(range(95, 183))))
        # No sale and no price near the end of the hold: the outcome is unknown, and the item stays tied up.
        sparse = [(h, 380, 0, 30) for h in range(201, 230)] + [(h, 500, 10, 30) for h in range(260, 330)]
        found, _ = cli.backtest_rule(calm + dip + sparse)
        self.assertEqual([(t["h"], t["filled"], t["ret"]) for t in found if t["h"] < 249], [(200, False, None)])
        # Two snapshots an hour apart keep separate hours even when the feed runs late or early.
        minute = 60000
        self.assertEqual([cli.hour_key(12 * cli.HOUR_MS + 31 * minute), cli.hour_key(13 * cli.HOUR_MS + 29 * minute)], [12, 13])
        self.assertEqual(cli.positive_int("48"), 48)
        self.assertRaises(Exception, cli.positive_int, "0")

    def test_market_rows_are_typed_before_they_reach_the_lua_export(self):
        def feed(items):
            return {"house": {"snapshot": 5, "faction": "horde", "region": "eu"}, "f": ["ask", "vol24", "depth5"], "items": items}
        good = {"id": 1, "name": "Tin Bar", "o": [450, 800.0, 40], "sell": 12, "s": [450, None], "v": [3, None], "q": "COMMON"}
        odd = {"id": 2, "name": "Odd", "o": ["os.exit()", True, -4], "sell": "print(1)", "s": None, "v": None}
        original = cli.fetch
        try:
            cli.fetch = lambda *a, **k: feed([good, odd] + [dict(good, id=n) for n in range(3, 43)])
            house, rows = cli.market("h")
            self.assertEqual((rows[0]["ask"], rows[0]["vol24"], rows[0]["sell"], rows[0]["s"], rows[0]["v"], rows[0]["q"]),
                             (450, 800, 12, [450, None], [3, None], "COMMON"))
            # A price that is present but not a number drops the row. A missing price is an ordinary null.
            self.assertEqual([r["id"] for r in rows[:3]], [1, 3, 4])
            cli.fetch = lambda *a, **k: feed([good] * 30 + [dict(good, id=50, o=[None, None, None], sell="print(1)")])
            unlisted = cli.market("h")[1][-1]
            self.assertEqual((unlisted["ask"], unlisted["vol24"], unlisted["sell"]), (None, None, 0))
            # The hourly arrays follow the same rule: text in them must stop the export, not empty the flip list.
            cli.fetch = lambda *a, **k: feed([dict(good, id=n, s=["450", "450"]) for n in range(1, 40)])
            self.assertRaises(ValueError, cli.market, "h")
            # Prices arriving as text in every row must stop the export, not empty it.
            cli.fetch = lambda *a, **k: feed([dict(good, id=n, o=["450", 800, 40]) for n in range(1, 40)])
            self.assertRaises(ValueError, cli.market, "h")
            # A row without a usable id or name is dropped. Too many of them, or a bad house record, stops the export.
            cli.fetch = lambda *a, **k: feed([good] * 30 + [dict(good, id="7; os.exit()")])
            self.assertEqual(len(cli.market("h")[1]), 30)
            for broken in (feed([good] * 5 + [dict(good, name=None)]), feed([]),
                           dict(feed([good]), house={"snapshot": "now", "faction": "horde", "region": "eu"}),
                           dict(feed([good]), house={"snapshot": 5, "faction": "horde", "region": 'eu"]=1'})):
                cli.fetch = lambda *a, broken=broken, **k: broken
                self.assertRaises(ValueError, cli.market, "h")
        finally:
            cli.fetch = original

    def test_extras_choice_is_remembered_for_the_hourly_export(self):
        import json
        import os
        from argparse import Namespace
        from tempfile import TemporaryDirectory
        saved = {name: getattr(cli, name) for name in ("fetch", "market")}
        before = os.environ.get("AHGOLD_DATA")
        with TemporaryDirectory() as tmp:
            try:
                os.environ["AHGOLD_DATA"] = tmp
                Path(tmp, "drops.json").write_text('{"mobs": [], "items": {}}')
                recipe_calls = []
                cli.fetch = lambda path, *a, **k: recipe_calls.append(path) or {"recipes": [], "vendor": {}}
                cli.market = lambda *a, **k: (dict(snapshot=5 * cli.HOUR_MS, faction="horde", region="eu", grp=1), [])
                for choice, expected in ((None, 0), (True, 1), (None, 2), (False, 2), (None, 2)):
                    cli.cmd_export(Namespace(house="h", addons=tmp, kph=80, extras=choice))
                    self.assertEqual(len(recipe_calls), expected, f"extras={choice}")
                self.assertEqual(json.loads(Path(tmp, "settings.json").read_text()), {"extras": False})
                data = Path(tmp, "AHGoldData", "Data.lua").read_text()
                for line in ('region = "eu",', 'faction = "Horde",', 'ruleset = "PvP",'):
                    self.assertIn(line, data)
            finally:
                for name, value in saved.items():
                    setattr(cli, name, value)
                if before is None:
                    os.environ.pop("AHGOLD_DATA", None)
                else:
                    os.environ["AHGOLD_DATA"] = before

    def test_incomplete_history_is_skipped(self):
        row = dict(id=1, name="Test", ask=390, commodity=True, vol24=800, s=[500] * 24)
        for error in (IncompleteRead(b""), EOFError("truncated gzip")):
            def history(_):
                raise error
            self.assertEqual(cli.flip_shortlist([row], 100 * cli.DAY_MS, history), ([], 1))
