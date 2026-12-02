import json
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import Mock, patch
from urllib.error import HTTPError

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from wowhead_fetch import MAX_AGE, PageCache, atomic_json, page_path

URL = "https://www.wowhead.com/forever/item=7068"


class FetchTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.transport = Mock(return_value="saved page")

    def test_warm_cache_across_processes(self):
        for _ in range(2):
            self.assertEqual(PageCache(self.root, transport=self.transport).get(URL), "saved page")
        self.transport.assert_called_once_with(URL)

    def test_retry_after_then_success(self):
        self.transport.side_effect = [HTTPError(URL, 429, "slow down", {"Retry-After": "9"}, None), "ok"]
        with patch("wowhead_fetch.time.sleep") as sleep:
            cache = PageCache(self.root, transport=self.transport)
            self.assertEqual(cache.get(URL), "ok")
            sleep.assert_any_call(9)
            self.assertEqual(cache.stats["requests"], 2)

    def test_stale_fallback_and_denial(self):
        with patch("wowhead_fetch.time.time", return_value=100):
            PageCache(self.root, transport=self.transport).get(URL)
        denial = HTTPError(URL, 403, "forbidden", {}, None)
        self.transport.side_effect = denial
        cache = PageCache(self.root, transport=self.transport)
        with patch("wowhead_fetch.time.time", return_value=101 + MAX_AGE):
            self.assertEqual(cache.get(URL), "saved page")
        self.assertEqual(cache.stats["stale"][0]["url"], URL)
        with self.assertRaisesRegex(ValueError, "403"):
            PageCache(self.root, transport=self.transport).get(URL + "0")

    def test_archive_only(self):
        file = self.root / "pages" / page_path(URL)
        file.parent.mkdir(parents=True)
        file.write_text("archive")
        cache = PageCache(self.root / "cache", self.root / "pages", self.transport)
        self.assertEqual(cache.get(URL), "archive")
        with self.assertRaisesRegex(ValueError, "missing archive page"):
            cache.get(URL + "0")
        self.transport.assert_not_called()
        PageCache(self.root / "cache", transport=self.transport).get(URL + "0")
        with self.assertRaisesRegex(ValueError, "missing archive page"):
            cache.get(URL + "0")

    def test_failed_write_preserves_old_file(self):
        path = self.root / "published.json"
        atomic_json(path, {"ok": 1})
        with self.assertRaises(TypeError):
            atomic_json(path, {"bad": object()})
        self.assertEqual(json.loads(path.read_text()), {"ok": 1})
        self.assertEqual(list(self.root.iterdir()), [path])


if __name__ == "__main__":
    unittest.main()
