import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from export import recipe_rows


class ExportTests(unittest.TestCase):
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
