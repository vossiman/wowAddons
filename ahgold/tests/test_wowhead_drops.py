import copy
import json
import os
import unittest
from pathlib import Path

from ahgold.wowhead_drops import BASE, build_drops, build_sources
from ahgold.wowhead_parse import zones


FIXTURES = Path(__file__).parent / "fixtures"
FULL_FIXTURES = os.environ.get("AHGOLD_WOWHEAD_SAMPLES")


def fixture(name):
    return (FIXTURES / name).read_text(encoding="utf-8")


def listview(block, rows):
    return f"<script>new Listview({{id: '{block}', _totalCount: 9999, data: {json.dumps(rows)}}});</script>"


def vanilla_mob(npc_id, item_id):
    return dict(id=npc_id, name="Vanilla mob", lo=35, hi=36, coin=20, fac="",
                zone="Vanilla zone", spawns=7, respawn=300, loot=[[item_id, 0.1]], skin=[])


class DropTests(unittest.TestCase):
    def test_selects_commodities_by_sales_and_preserves_real_item_source_blocks(self):
        requests = []
        pages = {f"{BASE}/item=7068": fixture("drops_item_7068.html")}

        def get(url):
            requests.append(url)
            return pages[url]

        market = [
            {"id": 7068, "commodity": True, "vol24": 20, "ask": None},
            {"id": 7068, "commodity": True, "vol24": 25},
            {"id": 3182, "commodity": True, "vol24": 19, "ask": 100},
            {"id": 102, "commodity": False, "vol24": 900},
            {"id": 36, "commodity": True, "vol24": None},
        ]
        issues = []
        result = build_sources(market, get, issues)["7068"]
        self.assertEqual(requests, [f"{BASE}/item=7068"])
        self.assertEqual(issues, [])
        self.assertEqual(set(result), {
            "dropped-by", "contained-in-item", "fished-in", "gathered-from-object",
            "mined-from-object", "created-by-spell", "reagent-for",
        })
        burning = result["dropped-by"][0]
        self.assertEqual((burning["id"], burning["count"], burning["outof"]), (2760, 543, 3826))
        self.assertEqual(burning["rate"], 543 / 3826)
        self.assertEqual(burning["location"], [45])
        self.assertIs(burning["classicEra"], False)
        self.assertIs(burning["low_confidence"], False)
        gathering = result["gathered-from-object"][0]
        self.assertEqual((gathering["skill"], gathering["rate"]), (205, 14 / 66510))
        self.assertIs(gathering["classicEra"], True)
        self.assertNotIn("rate", result["created-by-spell"][0])

    def test_source_rows_use_own_samples_and_keep_unsampled_vendors(self):
        html = listview("skinned-from", [
            {"id": 101, "count": 6, "outof": 30, "classicEra": 1, "stack": [1, 3]},
            {"id": 102, "count": 10, "outof": 200, "classicEra": 0},
            {"id": 103, "count": 5, "outof": 0, "rate": 1},
            {"id": 104, "count": 20},
        ]) + listview("sold-by", [{"id": 19, "cost": [600], "stock": 2}])
        issues = []
        source = build_sources([{"id": 50, "commodity": True, "vol24": 21}], lambda _: html, issues)["50"]
        first, second, bad, missing = source["skinned-from"]
        self.assertEqual(first["rate"], 0.2)
        self.assertEqual(first["stack"], [1, 3])
        self.assertIs(first["classicEra"], True)
        self.assertIs(first["low_confidence"], True)
        self.assertIs(second["classicEra"], False)
        self.assertIs(second["low_confidence"], False)
        self.assertNotIn("rate", bad)
        self.assertNotIn("rate", missing)
        self.assertEqual(source["sold-by"], [{"id": 19, "cost": [600], "stock": 2}])
        self.assertEqual([issue["row_id"] for issue in issues], [103, 104])
        self.assertTrue(all(issue["url"] == f"{BASE}/item=50" for issue in issues))

    def test_merges_saved_burning_exile_and_discovered_forever_only_spider(self):
        market = [
            {"id": 7068, "commodity": True, "vol24": 20},
            {"id": 3182, "commodity": True, "vol24": 30},
        ]
        # The real item fixture establishes this NPC's identity. This NPC page
        # is synthetic so its sample can differ from the item page's sample.
        highland = '<script>g_pageInfo = {type: 1, typeId: 260803, name: "Highland Spider"};</script>'
        highland += listview("drops", [
            {"id": 3182, "name": "Spider's Silk", "classs": 7, "quality": 1,
             "sell": 387, "count": 25, "outof": 100, "stack": [2, 4], "classicEra": 1},
        ])
        pages = {
            f"{BASE}/item=7068": fixture("drops_item_7068.html"),
            f"{BASE}/item=3182": fixture("drops_item_3182.html"),
            f"{BASE}/npc=2760": fixture("drops_npc_2760.html"),
            f"{BASE}/npc=260803": highland,
        }
        original = {
            "mobs": [vanilla_mob(2760, 7068), vanilla_mob(13, 3)],
            "items": {
                "7068": {"name": "Old fire", "cls": 2, "quality": 0, "sell": 400},
                "3": {"name": "Old item", "cls": 0, "quality": 1, "sell": 50},
            },
        }
        original["mobs"][0]["skin"] = [[3, 0.5]]
        unchanged = copy.deepcopy(original)
        issues = []
        sources = build_sources(market, pages.__getitem__, issues)
        self.assertEqual(sources["3182"]["dropped-by"][0]["count"], 1585)
        drops = build_drops(original, sources, {45: "Arathi Highlands"}, market, pages.__getitem__, issues)
        self.assertEqual(issues, [])
        self.assertEqual(original, unchanged)
        self.assertEqual(drops["source"], "mixed")

        mobs = {mob["id"]: mob for mob in drops["mobs"]}
        burning = mobs[2760]
        self.assertEqual(dict(burning["loot"])[7068], 543 / 3826)
        self.assertEqual(burning["loot_meta"]["7068"],
                         {"count": 543, "outof": 3826, "classicEra": False, "low_confidence": False})
        self.assertEqual((burning["lo"], burning["hi"], burning["zone"], burning["spawns"]),
                         (38, 39, "Arathi Highlands", 24))
        self.assertEqual(burning["spawn_coords"]["45"][0], [23.1, 31.1])
        self.assertEqual((burning["coin"], burning["respawn"]), (20, 300))
        self.assertEqual(burning["skin"], [[3, 0.5]])
        self.assertEqual(burning["source"], "mixed")
        self.assertEqual(burning["sources"], {
            "loot": "wowhead", "skin": "cmangos", "spawns": "wowhead",
            "respawn": "pfquest", "coin": "cmangos", "items": "mixed",
        })
        self.assertEqual(drops["items"]["7068"],
                         {"name": "Elemental Fire", "cls": 7, "quality": 1, "sell": 400})
        self.assertEqual(mobs[13]["source"], "vanilla")

        spider = mobs[260803]
        self.assertEqual(spider["name"], "Highland Spider")
        self.assertEqual((spider["lo"], spider["hi"], spider["coin"]), (27, 28, 0))
        self.assertEqual(spider["loot"], [[3182, 0.75]])
        self.assertEqual(spider["loot_meta"]["3182"],
                         {"count": 25, "outof": 100, "classicEra": True, "low_confidence": True})
        self.assertEqual(spider["source"], "wowhead")

    def test_skin_discovery_deduplicates_and_supports_per_item_fallback(self):
        sources = {
            "10": {"dropped-by": [{"id": 1}], "skinned-from": [{"id": 2}]},
            "11": {"dropped-by": [{"id": 2, "react": [1, -1]}]},
        }
        first = listview("drops", [
            {"id": 10, "count": 10, "outof": 50},
            {"id": 11, "count": 1},
            {"id": 12, "count": 1, "outof": 10, "stack": [2, 1]},
        ])
        second = ('<div id="infobox-contents-0"><ul><li>Level: 38 - 39</li>'
                  '<li>Classification: Normal</li><li>Respawn time: 4 min 30 sec</li><li>Type: Beast</li></ul></div>')
        second += listview("skinning", [{"id": 13, "count": 10, "outof": 10}])
        second += """
<script>
var g_mapperData = {
  "9": [{"coords": [[11, 12]], "uiMapName": "Secondary"}],
  "5": [{"coords": [[13, 14]]}, {"coords": [[15, 16]], "uiMapName": "Mapper label"}]
};
</script>
"""
        requests = []
        pages = {f"{BASE}/npc=1": first, f"{BASE}/npc=2": second}

        def get(url):
            requests.append(url)
            return pages[url]

        vanilla = {"mobs": [vanilla_mob(1, 11) | {"loot": [[11, 0.15], [12, 0.2], [14, 0.25]]}],
                   "items": {}}
        market = [{"id": 13, "name": "Leather", "cls": "Trade Goods", "q": "COMMON", "sell": 30}]
        issues = []
        data = build_drops(vanilla, sources, {5: "Named zone"}, market, get, issues)
        self.assertEqual(requests, [f"{BASE}/npc=1", f"{BASE}/npc=2"])
        one, two = data["mobs"]
        self.assertEqual(one["loot"], [[10, 0.2], [11, 0.15], [12, 0.2]])
        self.assertEqual(one["sources"]["loot"], "mixed")
        self.assertEqual(list(one["loot_meta"]), ["10"])
        self.assertEqual([issue["kind"] for issue in issues], ["invalid_sample", "invalid_stack"])
        self.assertEqual((two["lo"], two["hi"]), (38, 39))
        self.assertEqual(two["skin"], [[13, 1]])
        self.assertEqual(two["skin_meta"]["13"]["outof"], 10)
        self.assertEqual((two["zone"], two["spawns"], two["respawn"], two["fac"]), ("Named zone", 2, 270, "A"))
        self.assertEqual(two["spawn_coords"], {"9": [[11, 12]], "5": [[13, 14], [15, 16]]})
        self.assertEqual(two["sources"]["respawn"], "wowhead")
        self.assertEqual(two["sources"]["items"], "auction")
        self.assertEqual(data["items"]["13"], {"name": "Leather", "cls": 7, "quality": 1, "sell": 30})

    def test_valid_missing_blocks_fall_back_and_explicit_empty_blocks_win(self):
        sources = {"10": {"skinned-from": [{"id": 1}]}}
        original = {"mobs": [vanilla_mob(1, 10) | {"skin": [[11, 1]]}], "items": {}}
        html = '<script>g_pageInfo = {type: 1, typeId: 1, name: "A mob"};</script>'
        html += listview("skinning", [])
        issues = []
        data = build_drops(original, sources, {}, [], lambda _: html, issues)
        mob = data["mobs"][0]
        self.assertEqual(issues, [])
        self.assertEqual((mob["loot"], mob["skin"]), ([[10, 0.1]], []))
        self.assertEqual((mob["sources"]["loot"], mob["sources"]["skin"]), ("cmangos", "wowhead"))

    def test_invalid_and_missing_pages_skip_entity_and_report_context(self):
        market = [{"id": 7068, "commodity": True, "vol24": 20}]
        for html in ("", "<html>Challenge</html>", fixture("drops_item_3182.html")):
            with self.subTest(html=html[:40]):
                issues = []
                self.assertEqual(build_sources(market, lambda _: html, issues), {})
                self.assertEqual(issues[0]["entity_id"], 7068)
                self.assertEqual(issues[0]["kind"], "invalid_page")

        def missing(_url):
            raise OSError("fixture unavailable")

        issues = []
        source = {"7068": {"dropped-by": [{"id": 2760}]}}
        self.assertEqual(build_drops({"mobs": [], "items": {}}, source, {}, [], missing, issues)["mobs"], [])
        self.assertEqual(issues[0]["url"], f"{BASE}/npc=2760")
        self.assertEqual(issues[0]["kind"], "fetch_error")

        issues = []
        html = "<script>new Listview({id: 'drops', data: [{\"id\": 7068</script>"
        self.assertEqual(build_drops({"mobs": [], "items": {}}, source, {}, [], lambda _: html, issues)["mobs"], [])
        self.assertEqual(issues[0]["kind"], "invalid_page")

    @unittest.skipUnless(FULL_FIXTURES, "set AHGOLD_WOWHEAD_SAMPLES to the saved full pages")
    def test_saved_full_item_and_npc_pages(self):
        directory = Path(FULL_FIXTURES).expanduser()
        pages = {
            f"{BASE}/item=7068": (directory / "forever_item_7068.html").read_text(),
            f"{BASE}/item=3182": (directory / "forever_item_3182.html").read_text(),
            f"{BASE}/npc=2760": (directory / "forever_npc_2760.html").read_text(),
        }
        market = [{"id": i, "commodity": True, "vol24": 20} for i in (7068, 3182)]
        issues = []
        sources = build_sources(market, pages.__getitem__, issues)
        self.assertEqual(len(sources["7068"]["dropped-by"]), 49)
        self.assertIn(260803, [row["id"] for row in sources["3182"]["dropped-by"]])
        zone_names = zones((directory / "forever_zones.html").read_text())
        self.assertEqual(len(zone_names), 150)
        only_burning = {"7068": {"dropped-by": [
            row for row in sources["7068"]["dropped-by"] if row["id"] == 2760
        ]}}
        output = build_drops({"mobs": [], "items": {}}, only_burning, zone_names, market,
                             pages.__getitem__, issues)
        burning = output["mobs"][0]
        self.assertEqual(issues, [])
        self.assertEqual(len(burning["loot"]), 224)
        self.assertEqual(dict(burning["loot"])[7068], 543 / 3826)
        self.assertEqual((burning["zone"], burning["spawns"]), ("Arathi Highlands", 24))
