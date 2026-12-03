import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from tempfile import TemporaryDirectory
from export import cooldown_hours, recipe_rows, write_addon


class ExportTests(unittest.TestCase):
    def test_legacy_and_unreadable_cooldowns(self):
        self.assertEqual(cooldown_hours({"spell": 18560}), -1, "no hardcoded durations")
        self.assertEqual(cooldown_hours({"spell": 18560, "cooldown_hours": 22.5}), 22.5)
        self.assertEqual(cooldown_hours({"spell": 18560, "cooldown_hours": None}), 0)
        self.assertEqual(cooldown_hours({"spell": 18560, "cooldown_unknown": True}), -1)

    def test_only_numbers_are_written_unquoted_into_the_lua_file(self):
        row = dict(id=1, ask=100, sell="os.exit()", vol24=200, commodity=True, s=None)
        with TemporaryDirectory() as output:
            with self.assertRaises(TypeError):
                write_addon(Path(output), "test", 0, [row], {"mobs": [], "items": {}}, {"recipes": [], "vendor": {}}, {}, "H", 80)
            self.assertFalse((Path(output) / "AHGoldData" / "Data.lua").exists(), "a rejected export writes no file")
            for bad in (True, None, float("nan"), float("inf")):
                with self.assertRaises(TypeError):
                    write_addon(Path(output), "test", 0, [dict(row, sell=0)], {"mobs": [], "items": {}},
                                {"recipes": [], "vendor": {}}, {}, "H", 80, flips=[[1, "Name", bad]])
            target, *_ = write_addon(Path(output), 'te"st', 0, [dict(row, sell=0)], {"mobs": [], "items": {}},
                                     {"recipes": [], "vendor": {}}, {}, "H", 80, flips=[[1, 'Na"me', 2.0, 2.5]])
            text = (target / "Data.lua").read_text()
            self.assertIn('{1,"Na\\"me",2,2.5},', text)
            self.assertIn('house = "te\\"st",', text)
            # The whole file must load as Lua: one stray brace leaves the addon without any data.
            self.assertIn('[1]={100,100,200,0,1},', text)
            import shutil
            import subprocess
            if shutil.which("texlua"):
                script = Path(output) / "load.lua"
                script.write_text('local f = assert(loadfile(arg[1])) f() assert(AHGoldData.prices[1][1] == 100)')
                subprocess.run(["texlua", str(script), str(target / "Data.lua")], check=True)
            with self.assertRaises(ValueError):
                write_addon(Path(output), "test", 0, [dict(row, sell=0)], {"mobs": [], "items": {}},
                            {"recipes": [], "vendor": {}}, {}, "H", 80, identity={"region = {": "eu"})

    def test_flip_history_exports_last_24_samples_and_preserves_gaps(self):
        row = dict(id=1, ask=100, sell=0, vol24=200, commodity=True, s=[999, None, 0, -1] + [100]*21)
        with TemporaryDirectory() as output:
            target, *_ = write_addon(Path(output), "test", 0, [row], {"mobs": [], "items": {}},
                                     {"recipes": [], "vendor": {}}, {}, "H", 80, flips=[[1]], charts={1: [0]*3 + [100]*21})
            history = (target / "Data.lua").read_text().split("flipHistory = {")[1]
            self.assertIn("[1]={" + ",".join(["0"]*3 + ["100"]*21) + "}", history)

    def test_all_professions_keep_skill_and_observed_cooldown(self):
        professions = ["Alchemy", "Blacksmithing", "Cooking", "Enchanting", "Engineering",
                       "First Aid", "Leatherworking", "Mining", "Tailoring"]
        recipes, skills = [], {}
        for n, profession in enumerate(professions, 1):
            recipes.append(dict(item=n, qty=1, name=profession, prof=profession, r=[[11, 1]]))
            skills[f"{profession}|{n}"] = {"skill": 50 + n, "cooldown_hours": 22.75}
        products = {n: dict(ask=200, vol24=100) for n in range(1, 10)}
        result = recipe_rows({"recipes": recipes, "vendor": {"11": 1}}, products, skills)
        self.assertEqual([row[1] for row in result], professions)
        self.assertEqual([row[6] for row in result], list(range(51, 60)))
        self.assertEqual([row[7] for row in result], [22.75] * 9)
