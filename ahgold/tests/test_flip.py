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
        self.assertEqual(([f[:10] for f in flips], misses), ([[4371, "Bronze Tube", 390, 400, 400, 500, 500, 800, 123, 168]], 0))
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

    def test_incomplete_history_is_skipped(self):
        row = dict(id=1, name="Test", ask=390, commodity=True, vol24=800, s=[500] * 24)
        for error in (IncompleteRead(b""), EOFError("truncated gzip")):
            def history(_):
                raise error
            self.assertEqual(cli.flip_shortlist([row], 100 * cli.DAY_MS, history), ([], 1))
