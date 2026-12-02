"""Recipe phase tests. Set AHGOLD_WOWHEAD_SAMPLES to validate full local fixtures."""

import json
import os
import re
import sys
import unittest
from html import escape
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from wowhead_recipes import PROFESSIONS, TOOLTIP_URL, WOWHEAD, build_recipes


FIXTURES = Path(__file__).with_name("fixtures")


def _fixture(filename):
    return (FIXTURES / filename).read_text(encoding="utf-8")


def _list(rows):
    return f"<script>var listviewspells = {json.dumps(rows)};</script>"


def _spell_page(spell):
    return f'<script>g_spells[{spell}].tooltip_enus = "<table></table>";</script>'


def _tooltip(body):
    return json.dumps({"tooltip": body})


def _feed(name, item, profession, id=1):
    return {"id": id, "name": name, "item": item, "prof": profession, "qty": 1, "r": []}


class RecipeTests(unittest.TestCase):
    def setUp(self):
        self.pages = {
            f"{WOWHEAD}/spells/{slug}": _list([{"id": 100 + i, "name": profession, "rank": "Apprentice"}])
            for i, (profession, slug) in enumerate(PROFESSIONS.items())
        }
        for item in (14526, 20761):
            self.pages[f"{WOWHEAD}/item={item}"] = f"<script>g_pageInfo = {{type:3,typeId:{item}}};</script>"
            self.pages[f"https://nether.wowhead.com/forever/tooltip/item/{item}"] = _tooltip("<b>Pattern</b>")
        self.requests = []
        self.issues = []

    def get(self, url):
        self.requests.append(url)
        if url not in self.pages:
            raise OSError("no fixture")
        return self.pages[url]

    def test_real_recipe_details_and_every_feed_row_accounted_for(self):
        self.pages[f"{WOWHEAD}/spells/professions/alchemy"] = _fixture("recipes_alchemy.html")
        self.pages[f"{WOWHEAD}/spells/professions/tailoring"] = _fixture("recipes_tailoring.html")
        self.pages[TOOLTIP_URL.format(17187)] = _fixture("recipes_arcanite_tooltip.json")
        self.pages[TOOLTIP_URL.format(17563)] = _tooltip("<th><!--cooldownText-->23 hrs cooldown<!--cooldownText--></th>")
        self.pages[TOOLTIP_URL.format(1317279)] = _tooltip("<table>25 sec cast</table>")
        mooncloth_page = _fixture("recipes_mooncloth_spell.html")
        mooncloth_tip = re.search(r'g_spells\[18560\]\.tooltip_enus = (".*");', mooncloth_page)[1]
        self.pages[TOOLTIP_URL.format(18560)] = '{"tooltip":' + mooncloth_tip + "}"
        for spell in (17187, 17563, 1317279):
            self.pages[f"{WOWHEAD}/spell={spell}"] = _spell_page(spell)
        self.pages[f"{WOWHEAD}/spell=18560"] = mooncloth_page

        feed = [
            _feed("Transmute:  Arcanite", 12360, "Alchemy", 300),
            _feed("Mooncloth", 14342, "Tailoring", 301),
            _feed("Transmute: Undeath to Water", 7080, "Alchemy", 302),
            _feed("Transmute: Legionite", 251290, "Alchemy", 303),
            _feed("Mooncloth", None, "Tailoring", 304),
            _feed("Mooncloth", 14300, "Tailoring", 305),
            _feed("Transmute Arcanite", 12360, "Alchemy", 306),
            _feed("Fishing", None, "Fishing", 307),
            _feed("«Mooncloth»", 14342, "Tailoring", 308),
            _feed("mooncloth", 14342, "Tailoring", 309),
        ]
        skills, unmatched, counts = build_recipes(feed, {618: "Winterspring"}, self.get, self.issues)

        mooncloth = skills["Mooncloth|14342"]
        self.assertEqual(mooncloth["skill"], 230)
        self.assertEqual(mooncloth["colors"], [230, 270, 285, 300])
        self.assertAlmostEqual(mooncloth["cooldown_hours"], 94.992)
        self.assertEqual(mooncloth["bind"], "Binds when picked up")
        self.assertIsNone(mooncloth["required_level"])
        source, = mooncloth["source_detail"]
        self.assertEqual((source["vendor"], source["npc_id"]), ("Qia", 11189))
        self.assertEqual((source["zone"], source["zone_id"]), ("Winterspring", 618))
        self.assertEqual((source["item_name"], source["item_id"], source["price"]), ("Pattern: Mooncloth", 14526, 20000))
        self.assertIsNone(source["locality"])
        self.assertIsNone(source["reputation"])
        self.assertIn("missing_vendor_locality", [issue["kind"] for issue in self.issues])

        arcanite = skills["Transmute:  Arcanite|12360"]
        legionite = skills["Transmute: Legionite|251290"]
        elemental = skills["Transmute: Undeath to Water|7080"]
        self.assertEqual((arcanite["spell"], arcanite["skill"]), (17187, 275))
        self.assertAlmostEqual(arcanite["cooldown_hours"], 46.992)
        self.assertEqual(arcanite["shared_cooldown_group"], legionite["shared_cooldown_group"])
        self.assertIsNotNone(arcanite["shared_cooldown_group"])
        self.assertEqual(23, elemental["cooldown_hours"])
        self.assertIsNone(elemental["shared_cooldown_group"])
        self.assertIsNone(legionite["cooldown_hours"])
        self.assertEqual(skills["«Mooncloth»|14342"], mooncloth)
        self.assertEqual(
            {row["id"]: row["reason"] for row in unmatched},
            {
                304: "missing_created_item", 305: "no_exact_name_match", 306: "no_exact_name_match",
                307: "missing_created_item", 309: "no_exact_name_match",
            },
        )
        self.assertEqual(counts["joined"] + counts["unmatched"], len(feed))
        self.assertEqual(counts["by_profession"]["Tailoring"]["joined"], 2)
        self.assertEqual(counts["by_profession"]["Alchemy"]["profession_ranks"], 1)
        self.assertTrue(all(f"{WOWHEAD}/spells/{slug}" in self.requests for slug in PROFESSIONS.values()))

    def test_ambiguous_pairs_are_unmatched_and_recipes_without_items_are_counted(self):
        self.pages[f"{WOWHEAD}/spells/professions/enchanting"] = _list([
            {"id": 60, "name": "Enchant Bracer - Agility", "creates": [0, 1, 1]},
            {"id": 61, "name": "Enchanting", "rank": "Journeyman"},
            {"id": 62, "name": "Greater Magic Wand", "creates": [11288, 1, 1]},
            {"id": 63, "name": "Greater  Magic Wand", "creates": [11288, 1, 1]},
        ])
        skills, unmatched, counts = build_recipes(
            [_feed("Greater Magic Wand", 11288, "Enchanting")], {}, self.get, self.issues,
        )
        self.assertEqual(skills, {})
        row, = unmatched
        self.assertEqual(row["reason"], "ambiguous_candidates")
        self.assertEqual(row["candidate_spell_ids"], [62, 63])
        self.assertEqual(counts["by_profession"]["Enchanting"], {
            "rows": 4, "crafts": 2, "profession_ranks": 1, "no_created_item": 1, "joined": 0, "unmatched": 1,
        })

    def test_wrapped_tooltip_and_explicit_requirements(self):
        slug = f"{WOWHEAD}/spells/secondary-skills/cooking"
        self.pages[slug] = _list([{"id": 40, "name": "Recipe", "creates": [500, 1, 1]}])
        self.pages[TOOLTIP_URL.format(40)] = "<body><pre>" + escape(_tooltip(
            "<th><!--cooldownText-->30 minutes cooldown<!--cooldownText--></th>"
            "<span>Requires Level <!--rlvl-->35</span>"
            "<!--ndstart--><span>Binds when equipped</span>",
        )) + "</pre></body>"
        self.pages[f"{WOWHEAD}/spell=40"] = _spell_page(40)
        skills, _, _ = build_recipes([], {}, self.get, self.issues)
        self.assertEqual(skills["Recipe|500"]["required_level"], 35)
        self.assertEqual(skills["Recipe|500"]["cooldown_hours"], 0.5)
        self.assertIsNone(skills["Recipe|500"]["bind"])

    def test_additional_vendor_without_location(self):
        self.pages[f"{WOWHEAD}/spells/professions/tailoring"] = _list([
            {"id": 18560, "name": "Mooncloth", "creates": [14342, 1, 1]}])
        self.pages[TOOLTIP_URL.format(18560)] = _tooltip("<th>95 hours cooldown</th>")
        self.pages[f"{WOWHEAD}/spell=18560"] = _fixture("recipes_mooncloth_spell.html")
        self.pages[f"{WOWHEAD}/item=14526"] = "new Listview({id:'sold-by',data:[{id:999,name:'Extra',location:[-1],cost:[[529]]},{id:11189,name:'Qia',location:[]}]});"
        skills, _, _ = build_recipes([], {618: "Winterspring"}, self.get, self.issues)
        extra = next(v for v in skills["Mooncloth|14342"]["source_detail"] if v["id"] == 999)
        self.assertEqual(len(skills["Mooncloth|14342"]["source_detail"]), 2)
        self.assertEqual(extra["price"], 529)
        self.assertIsNone(extra["zone_id"])
        self.assertTrue(any(i.get("npc_id") == 999 and i["kind"] == "missing_vendor_locality" for i in self.issues))

    def test_explicit_reputation_and_price(self):
        page = f"{WOWHEAD}/spells/professions/alchemy"
        self.pages[page] = _list([{"id": 25146, "name": "Transmute: Elemental Fire", "creates": [7068, 3, 3]}])
        self.pages[TOOLTIP_URL.format(25146)] = _tooltip("<th>10 min cooldown</th>")
        self.pages[f"{WOWHEAD}/spell=25146"] = _fixture("recipes_elemental_fire_source.html")
        skills, _, _ = build_recipes([], {1584: "Blackrock Depths"}, self.get, self.issues)
        spell = skills["Transmute: Elemental Fire|7068"]
        source, = spell["source_detail"]
        self.assertEqual(source["vendor"], "Lokhtos Darkbargainer")
        self.assertEqual(source["price"], 120000)
        self.assertEqual(source["reputation"], {"faction_id": 59, "standing": 4})
        self.assertAlmostEqual(spell["cooldown_hours"], 10 / 60)
        self.assertIsNone(spell["required_level"])  # item level 60 is a different field

    def test_truncated_array_and_declared_count_mismatch_are_required_failures(self):
        url = f"{WOWHEAD}/spells/professions/mining"
        for page in (
            '<script>var listviewspells = [{"id":123,"name":"Mining"}',
            self.pages[url] + "<span><b>1</b> - <b>50</b> of <b>84</b></span>",
        ):
            with self.subTest(page=page):
                self.pages[url] = page
                with self.assertRaisesRegex(ValueError, "spells/professions/mining"):
                    build_recipes([], {}, self.get, self.issues)
                self.assertEqual(self.issues[-1]["kind"], "required_page")
                self.assertEqual(self.issues[-1]["entity_id"], "Mining")
                self.assertEqual(self.issues[-1]["url"], url)

    def test_required_tooltip_and_optional_detail_failures(self):
        self.pages[f"{WOWHEAD}/spells/secondary-skills/cooking"] = _list([
            {"id": 40, "name": "Recipe", "creates": [500, 1, 1]},
        ])
        with self.assertRaisesRegex(OSError, "tooltip/spell/40"):
            build_recipes([], {}, self.get, self.issues)
        self.pages[TOOLTIP_URL.format(40)] = _tooltip("<table>25 sec cast</table>")
        self.pages[f"{WOWHEAD}/spell=40"] = _spell_page(40) + "new Listview({id:'taught-by-item',data:["
        skills, _, _ = build_recipes([], {}, self.get, self.issues)
        self.assertIsNone(skills["Recipe|500"]["source_detail"])
        self.assertTrue(any(i["kind"] == "missing_detail_page" for i in self.issues))
        self.assertEqual(self.issues[-1]["entity_id"], 40)

    @unittest.skipUnless(os.environ.get("AHGOLD_WOWHEAD_SAMPLES"), "full local fixture directory was not selected")
    def test_full_profession_fixture_counts(self):
        from wowhead_recipes import _profession_rows

        directory = Path(os.environ["AHGOLD_WOWHEAD_SAMPLES"]).expanduser()
        for filename, count in (("alchemy", 191), ("tailoring", 422), ("leatherworking", 521)):
            with self.subTest(profession=filename):
                self.assertEqual(len(_profession_rows((directory / f"{filename}.html").read_text(encoding="utf-8"))), count)


if __name__ == "__main__":
    unittest.main()
