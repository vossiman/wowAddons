from concurrent.futures import ThreadPoolExecutor
import sqlite3
import tempfile
import unittest
from pathlib import Path

from ahgold.auctionator_snapshots import capture, decode_part, price_tables


class SnapshotTests(unittest.TestCase):
    def test_mixed_realm_layouts_and_chunk_order(self):
        chunk = b'\xa1A1\xa2Am\x0eAh\xa1A1\x01'
        raw = b'\n'.join([
            b'AUCTIONATOR_PRICE_DATABASE = {', b'["__dbversion"] = 8,',
            b'["Current"] = {', b'"' + chunk + b'",', b'["serialized"] = true,', b'},',
            b'["Expanded"] = {', b'[1] = {', b'["1"] = {', b'["m"] = 14,',
            b'["h"] = {', b'["1"] = 1,', b'},', b'},', b'},',
            b'["version"] = 2,', b'["serialized"] = true,', b'},',
            b'["Legacy"] = "' + chunk + b'",', b'}'])
        self.assertEqual(price_tables(raw), {realm: {"1": (14, 1)} for realm in ("Current", "Expanded", "Legacy")})

    def test_array_index_comments_from_other_clients_are_ignored(self):
        chunk = b'\xa1A1\xa2Am\x0eAh\xa1A1\x01'
        raw = b'\r\n'.join([
            b'AUCTIONATOR_PRICE_DATABASE = {', b'["__dbversion"] = 8,',
            b'["Current"] = {', b'"' + chunk + b'", -- [1]', b'["serialized"] = true,', b'},',
            b'["Expanded"] = {', b'{', b'["1"] = {', b'["m"] = 14,', b'["h"] = {', b'["1"] = 1,', b'},', b'},',
            b'}, -- [1]', b'["version"] = 2,', b'["serialized"] = true,', b'},', b'}'])
        self.assertEqual(price_tables(raw), {realm: {"1": (14, 1)} for realm in ("Current", "Expanded")})

    def test_expanded_decimal_prices_and_malformed_keys(self):
        prefix = b'AUCTIONATOR_PRICE_DATABASE = {\n["__dbversion"] = 8,\n'
        expanded = b'["Realm"] = {\n["1"] = {\n["m"] = 14.5,\n},\n["2"] = {\n["m"] = 1.5e1,\n},\n},\n}'
        self.assertEqual(price_tables(prefix + expanded), {"Realm": {"2": (15, None)}})
        with self.assertRaisesRegex(ValueError, "realm name"):
            price_tables(prefix + b'1,\n}')
        with self.assertRaisesRegex(ValueError, "table key"):
            decode_part(b'\xa1\x80\x01')

    def test_empty_realm_concurrent_capture_and_account_isolation(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            addons = root / "Interface/AddOns"
            raw = b'AUCTIONATOR_PRICE_DATABASE = {\n["__dbversion"] = 8,\n["Empty"] = {\n"\x80",\n["serialized"] = true,\n},\n}\n'
            base = root / "WTF/Account"
            for account in ("A", "B"):
                path = base / account / "SavedVariables/Auctionator.lua"
                path.parent.mkdir(parents=True)
                path.write_bytes(raw if account == "B" else raw[:-4])
            with self.assertRaises(ValueError):
                capture(root, addons)
            (base / "A/SavedVariables/Auctionator.lua").write_bytes(raw)
            with ThreadPoolExecutor(max_workers=4) as pool:
                self.assertEqual(sum(pool.map(lambda _: capture(root, addons), range(4))), 1)
            with sqlite3.connect(root / "ah.sqlite") as db:
                self.assertEqual(db.execute("SELECT account,item_count FROM auctionator_slice ORDER BY id").fetchall(),
                                 [("B", 0), ("A", 0)])

    def test_change_deduplication_realms_and_truncated_save(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            addons = root / "Interface/AddOns"
            saved = root / "WTF/Account/Test/SavedVariables/Auctionator.lua"
            saved.parent.mkdir(parents=True)
            def save(price, setting=1):
                # CBOR map: item key "1" -> {m: price, h: {"1": 1}}.
                chunk = b'\xa1A1\xa2Am' + bytes([price]) + b'Ah\xa1A1\x01'
                saved.write_bytes(b'AUCTIONATOR_PRICE_DATABASE = {\n["__dbversion"] = 8,\n["Realm"] = {\n"' +
                                  chunk + b'",\n["serialized"] = true,\n},\n}\nOTHER = '+str(setting).encode())
            save(14)
            self.assertEqual(capture(root, addons), 1)
            self.assertEqual(capture(root, addons), 0)
            save(14, 22)
            self.assertEqual(capture(root, addons), 0)
            save(15)
            self.assertEqual(capture(root, addons), 1)
            saved.write_bytes(saved.read_bytes().split(b'["serialized"]')[0])
            with self.assertRaises(ValueError):
                capture(root, addons)
            save(14)
            self.assertEqual(capture(root, addons), 1)
            with sqlite3.connect(root / "ah.sqlite") as db:
                rows = db.execute("SELECT item_key,copper,seen_day FROM auctionator_price ORDER BY slice_id").fetchall()
                self.assertEqual(rows, [("1", 14, 1), ("1", 15, 1), ("1", 14, 1)])
