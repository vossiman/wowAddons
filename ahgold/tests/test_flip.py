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
                              "ask": [400] * 45 + [500] * 123, "sold": [2] * 168}}
        row = dict(id=4371, name="Bronze Tube", ask=390, commodity=True, vol24=800, s=[500] * 24)
        rows = [row, dict(row, id=1, ask=401), dict(row, id=2, commodity=False),
                dict(row, id=3, vol24=99)]
        charts = {}
        flips, misses = cli.flip_shortlist(rows, snapshot, lambda _: history, charts=charts)
        self.assertEqual(charts[4371], [400]*23 + [390])
        # A good priced above its ceiling stays in the export: a later scan in game may find it cheaper.
        self.assertEqual(([f[:10] for f in flips], misses),
                         ([[4371, "Bronze Tube", 390, 400, 400, 500, 500, 800, 123, 168],
                           [1, "Bronze Tube", 401, 400, 400, 500, 500, 800, 123, 168]], 0))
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
        thin = dict(row, id=8, vol24=10)
        for day in range(8, 0, -1):  # one fetch a day, each carrying 24 hourly points
            snapshot = (1000 - (day - 1) * 24) * hour + 23 * 60000
            cli.store_hours(db, "h", snapshot, [row, thin])
        self.assertEqual(db.execute("SELECT COUNT(*), COUNT(DISTINCT id) FROM hour").fetchone(), (192, 1))
        self.assertEqual(db.execute("SELECT ask, sold, depth FROM hour WHERE h = 1000").fetchone(), (450, 3, 40))
        calls = []
        original, cli.fetch = cli.fetch, lambda *a, **k: calls.append(a) or {"series": {"t": [], "ask": [], "sold": []}}
        try:
            history = cli.history_source(db, "h", snapshot, deadline=float("inf"))
            flips, misses = cli.flip_shortlist([row], snapshot, history)
            self.assertEqual((calls, misses, flips[0][:7]), ([], 0, [7, "Tin Bar", 450, 431, 431, 500, 500]))
            history(99)  # an unknown item is backfilled from the API
            self.assertEqual(len(calls), 1)
            with self.assertRaises(TimeoutError):
                cli.history_source(db, "h", snapshot, deadline=0)(98)
        finally:
            cli.fetch = original

    def test_backtest_buys_at_the_ceiling_and_counts_a_sale_only_after_the_target_trades(self):
        calm = [(h, 500, 10, 30) for h in range(200)]
        dip = [(200, 400, 10, 30)]
        recovery = [(h, 500, 10, 30) for h in range(201, 260)]
        trades = cli.backtest_rule(calm + dip + recovery)
        self.assertEqual([(t["h"], t["filled"], t["hours"], round(t["ret"], 4)) for t in trades],
                         [(200, True, 1, round(500 * 0.95 / 400 - 1, 4))])
        stuck = [(h, 380, 0, 30) for h in range(201, 260)]
        unsold = cli.backtest_rule(calm + dip + stuck)[0]
        self.assertEqual((unsold["filled"], round(unsold["ret"], 4)), (False, round(380 * 0.95 / 400 - 1, 4)))
        self.assertEqual(cli.backtest_rule(calm + [(200, 440, 10, 30)] + recovery), [], "above the ceiling: no trade")
        quiet = [(h, 500, 2, 30) for h in range(200)]
        self.assertEqual(cli.backtest_rule(quiet + dip + recovery), [], "under 100 sold a day: no trade")

    def test_incomplete_history_is_skipped(self):
        row = dict(id=1, name="Test", ask=390, commodity=True, vol24=800, s=[500] * 24)
        for error in (IncompleteRead(b""), EOFError("truncated gzip")):
            def history(_):
                raise error
            self.assertEqual(cli.flip_shortlist([row], 100 * cli.DAY_MS, history), ([], 1))
