import os
import unittest
from pathlib import Path

from ahgold.wowhead_parse import listviews, mapper_data, spell_rows, zones


FIXTURES = Path(__file__).parent / "fixtures" / "wowhead"
FULL_FIXTURES = os.environ.get("AHGOLD_WOWHEAD_SAMPLES")


def fixture(name):
    return (FIXTURES / name).read_text(encoding="utf-8")


class SpellRowsTests(unittest.TestCase):
    def test_profession_rows_keep_ranks_and_crafts(self):
        html = fixture("alchemy.html")
        rows = spell_rows(html, expected_count=3)
        by_id = {row["id"]: row for row in rows}
        self.assertEqual(listviews(html), {"spells": rows})
        self.assertEqual(by_id[2259]["rank"], "Apprentice")
        self.assertNotIn("creates", by_id[2259])
        self.assertEqual(by_id[17187]["learnedat"], 275)
        self.assertEqual(by_id[17187]["creates"], [12360, 1, 1])
        self.assertIn(17563, by_id)

    def test_truncation_checks(self):
        with self.assertRaisesRegex(ValueError, "truncated"):
            spell_rows("<script>var listviewspells = [{id: 1}</script>")
        with self.assertRaisesRegex(ValueError, "found 3 of 4"):
            spell_rows(fixture("alchemy.html"), expected_count=4)
        with self.assertRaisesRegex(ValueError, "found 1 of 2"):
            spell_rows("""
                <script>
                var listviewspells = [{id: 1}];
                new Listview({id: 'spells', totalCount: 2, data: listviewspells});
                </script>
            """)
        with self.assertRaisesRegex(ValueError, "found 1 of 2"):
            spell_rows('[{"id": "spells", "data": [{"id": 1}], "totalCount": 2}]')

    def test_malformed_required_profession_rows(self):
        for html in ("<body>Error</body>", "var listviewspells = [];",
                     "var listviewspells = [{}] || fallback();", "var listviewspells = [1];"):
            with self.subTest(html=html), self.assertRaises(ValueError):
                spell_rows(html)


class ListviewTests(unittest.TestCase):
    def test_preserves_per_row_sample_and_classic_era_flag(self):
        blocks = listviews(fixture("elemental_fire.html"))
        drop, = blocks["dropped-by"]
        self.assertEqual((drop["id"], drop["count"], drop["outof"]), (2760, 543, 3826))
        gather, = blocks["gathered-from-object"]
        self.assertEqual(gather["id"], 2866)
        self.assertIs(gather["classicEra"], True)

    def test_keeps_loot_and_recipe_source_fields(self):
        loot, = listviews(fixture("burning_exile.html"))["drops"]
        self.assertEqual((loot["id"], loot["count"], loot["outof"]), (7068, 543, 3826))
        blocks = listviews(fixture("mooncloth.html"))
        pattern, = blocks["taught-by-item"]
        self.assertEqual(pattern["sourcemore"], [{"n": "Qia", "t": 1, "ti": 11189, "z": 618}])
        self.assertEqual(blocks["recipes"][0]["learnedat"], 230)

    def test_scans_full_constructor_and_respects_strings_and_nesting(self):
        name = "a" * 2500 + ' {fake: "]", token: \'x\'}'
        html = r"""
            <!-- <script>new Listview({id: "decoy", data: []});</script> -->
            <script>
              // new Listview({id: "decoy", data: []});
              const text = "new Listview({id: 'decoy', data: []})";
              new /* formatting */ Listview({
                note: render({id: 'nested', data: [1, 2]}, '<i>note</i>'),
                extra: '""" + name.replace("'", r"\'") + r"""',
                data: [{id: 1, name: '""" + name.replace("'", r"\'") + r"""',
                        nested: [{name: "x\\y\"z, fake: 1"}],}],
                id: "drops",
                _totalCount: 123,
              });
              new Listview({id: 'sold-by', data: []});
              new Listview({id: 'comments', data: lv_comments0});
            </script>
        """
        blocks = listviews(html)
        self.assertEqual(blocks, {
            "drops": [{"id": 1, "name": name, "nested": [{"name": 'x\\y"z, fake: 1'}]}],
            "sold-by": [],
        })
        self.assertNotIn("outof", blocks["drops"][0])

    def test_rejects_malformed_and_nonliteral_data(self):
        for data in ("[{id: 1}", "[0]", "[,]", "[{}] + [{}]", "[lookup()]", "{}",
                     "$.ajax('/feed')", "[{value: NaN}]", "[{value: 1e999}]"):
            html = f"<script>new Listview({{id: 'drops', data: {data} }});</script>"
            with self.subTest(data=data), self.assertRaises(ValueError):
                listviews(html)
        with self.assertRaisesRegex(ValueError, "Duplicate Listview drops"):
            listviews("new Listview({id: 'drops', data: []});" * 2)
        with self.assertRaisesRegex(ValueError, "Unclosed script"):
            listviews("<script>new Listview({id: 'drops', data: [")

    def test_minified_expressions_before_loot(self):
        for expression in ("const f=s=>/'/g.test(s)", "a && /'/g.test(b)", "foo(); /'/g.test(b)",
                           "if ((ok)) /'/g.test(b)", "if (ok) x(); else /'/g.test(b)",
                           "function f(){}/'/g.test(b)", "do /'/g.test(b); while(0)"):
            html = expression + ";new Listview({id:'comments', ...opts, data, method(){}});"
            html += "new Listview({id:'drops',data:[{id:1}]});"
            self.assertEqual(listviews(html, {"drops"}), {"drops": [{"id": 1}]})

    def test_only_requested_static_tabs_are_decoded(self):
        html = r"""const rx = /'/g; new Listview({id: currentTab, data: pages});
        new Listview({id: 'guides', data: loadGuides()});
        new Listview({id: 'drops', data: [{name:"King\'s herb"}]}, options);"""
        self.assertEqual(listviews(html, {"drops"}), {"drops": [{"name": "King's herb"}]})

    def test_parses_recorded_json_listviews(self):
        expected = {45: "Arathi Highlands", 618: "Winterspring", 16591: "Riverglades"}
        page = fixture("zones.html")
        rows = listviews(page)["zones"]
        self.assertEqual({row["id"]: row["name"] for row in rows}, expected)
        self.assertEqual(zones(page), expected)
        self.assertEqual(zones('[{"id": "zones", "data": [{"id": 45, "name": "Arathi Highlands"}]}]'),
                         {45: "Arathi Highlands"})
        with self.assertRaisesRegex(ValueError, "JSON Listviews"):
            listviews('<script id="data.page.listPage.listviews"></script>')

    def test_missing_and_malformed_zones(self):
        with self.assertRaisesRegex(ValueError, "Missing or empty zones"):
            zones(fixture("mooncloth.html"))
        with self.assertRaisesRegex(ValueError, "integer id"):
            zones("new Listview({id: 'zones', data: [{id: '45', name: 'Arathi'}]});")


class MapperDataTests(unittest.TestCase):
    def test_preserves_raw_map_groups_and_coordinates(self):
        data = mapper_data(fixture("burning_exile.html"))
        self.assertEqual(list(data), ["45"])
        group, = data["45"]
        self.assertEqual((group["count"], group["uiMapId"], group["uiMapName"]),
                         (24, 1417, "Arathi Highlands"))
        self.assertEqual(len(group["coords"]), 24)
        self.assertEqual(group["coords"][0], [23.1, 31.1])

    def test_absence_and_malformed_mapper(self):
        self.assertEqual(mapper_data(fixture("mooncloth.html")), {})
        self.assertEqual(mapper_data("var g_mapperData = [];"), {})
        for html in ("var g_mapperData = null;", "var g_mapperData = [1];",
                     "var g_mapperData = {45: [", "var g_mapperData = {45: false};"):
            with self.subTest(html=html), self.assertRaisesRegex(ValueError, "g_mapperData"):
                mapper_data(html)


@unittest.skipUnless(FULL_FIXTURES, "set AHGOLD_WOWHEAD_SAMPLES for full recordings")
class FullRecordingTests(unittest.TestCase):
    def read(self, name):
        return (Path(FULL_FIXTURES) / name).read_text(encoding="utf-8")

    def test_profession_counts(self):
        for name, count in (("alchemy", 191), ("tailoring", 422), ("leatherworking", 521)):
            with self.subTest(profession=name):
                self.assertEqual(len(spell_rows(self.read(name + ".html"), expected_count=count)), count)

    def test_full_related_data(self):
        self.assertEqual(len(zones(self.read("forever_zones.html"))), 150)
        npc = self.read("forever_npc_2760.html")
        self.assertEqual(len(listviews(npc)["drops"]), 224)
        self.assertEqual(mapper_data(npc), mapper_data(fixture("burning_exile.html")))
        self.assertEqual(len(listviews(self.read("forever_item_3182.html"))["dropped-by"]), 29)
        self.assertEqual(len(listviews(self.read("forever_item_7068.html"))["dropped-by"]), 49)
        self.assertIn("taught-by-item", listviews(self.read("sp_mooncloth.html")))
