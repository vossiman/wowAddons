import json
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import wowhead
from wowhead_fetch import PageCache
from wowhead_recipes import PROFESSIONS, WOWHEAD, TOOLTIP_URL


class PipelineTests(unittest.TestCase):
    def test_complete_run_warm_rerun_and_failed_refresh(self):
        pages = {f"{WOWHEAD}/zones": '[{"id":"zones","data":[{"id":45,"name":"Arathi Highlands"}]}]'}
        feed = []
        for i, (profession, slug) in enumerate(PROFESSIONS.items(), 1):
            row = {"id": i, "name": f"Recipe {i}", "creates": [i, 1, 1], "learnedat": i * 5}
            pages[f"{WOWHEAD}/spells/{slug}"] = "var listviewspells = " + json.dumps([row]) + ";"
            pages[f"{WOWHEAD}/spell={i}"] = f'<script>g_spells[{i}].tooltip_enus = "Spell";</script>'
            pages[TOOLTIP_URL.format(i)] = json.dumps({"tooltip": "<b>Recipe</b>"})
            feed.append(dict(id=900+i, item=i, name=row["name"], prof=profession))
        fixtures = Path(__file__).parent / "fixtures"
        pages[f"{WOWHEAD}/item=7068"] = (fixtures / "drops_item_7068.html").read_text()
        pages[f"{WOWHEAD}/npc=2760"] = (fixtures / "drops_npc_2760.html").read_text()
        source = lambda: ({}, [{"id": 7068, "commodity": True, "vol24": 20}])
        recipes = lambda: {"recipes": feed}

        with tempfile.TemporaryDirectory() as tmp:
            directory = Path(tmp)
            def cache(path, archive):
                return PageCache(path, archive, transport=pages.__getitem__)
            with patch.object(wowhead, "PageCache", cache), patch("wowhead_fetch.time.sleep"), \
                    patch("dropdb.build", return_value={"mobs": [], "items": {}}):
                cold = wowhead.run(directory, source, recipes)
                self.assertEqual(cold["cache"]["requests"], len(pages))
                self.assertEqual(cold["recipes"]["joined"], 9)
                self.assertEqual(cold["completed"], ["recipes", "item_sources", "drops"])
                self.assertEqual(cold["mobs"], 1)
                warm = wowhead.run(directory, source, recipes)
                self.assertEqual(warm["cache"]["requests"], 0)
                self.assertEqual(warm["cache"]["hits"], len(pages))
                original = (directory / "recipe_skill.json").read_bytes()
                archive = directory / "bad" / "www.wowhead.com/forever/spells/professions"
                for url, page in pages.items():
                    file = directory / "bad" / url.removeprefix("https://")
                    file.parent.mkdir(parents=True, exist_ok=True)
                    file.write_text(page)
                (archive / "blacksmithing").write_text("incomplete")
                with self.assertRaisesRegex(ValueError, "blacksmithing"):
                    wowhead.run(directory, source, recipes, directory / "bad")
                self.assertEqual((directory / "recipe_skill.json").read_bytes(), original)
                report = json.loads((directory / "wowhead_report.json").read_text())
                self.assertEqual(report["failure"]["phase"], "recipes")
                self.assertEqual(report["completed"], ["item_sources", "drops"])
                self.assertEqual(report["inputs"]["archive"], str(directory / "bad"))
                self.assertEqual(len(report["inputs"]["recipe_sha256"]), 64)

                (archive / "blacksmithing").write_text(pages[f"{WOWHEAD}/spells/professions/blacksmithing"])
                (archive.parents[1] / "npc=2760").write_text("<html>wrong page</html>")
                published = (directory / "drops.json").read_bytes()
                with self.assertRaisesRegex(ValueError, "incomplete page coverage"):
                    wowhead.run(directory, source, recipes, directory / "bad")
                self.assertEqual((directory / "drops.json").read_bytes(), published)
                self.assertEqual(json.loads((directory / "drops.partial.json").read_text())["mobs"], [])
