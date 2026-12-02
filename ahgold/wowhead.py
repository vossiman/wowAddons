"""Update AHGold's Forever recipe, source and loot datasets."""
import fcntl

import dropdb
import wowhead_drops
import wowhead_parse
import wowhead_recipes
from wowhead_fetch import PageCache, atomic_json


def run(directory, load_market, load_recipes, pages=None):
    cache = PageCache(directory / "cache" / "wowhead", pages)
    report = {"completed": [], "issues": [], "cache": cache.stats}
    with (directory / "wowhead.lock").open("a") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            raise ValueError("a Forever import is already running") from None
        phase = "inputs"
        try:
            _, market = load_market()
            recipes = load_recipes()["recipes"]
            if not isinstance(recipes, list) or not recipes or not market:
                raise ValueError("empty auction recipe or market feed")
            phase = "zones"
            zones = wowhead_parse.zones(cache.get("https://www.wowhead.com/forever/zones"))
            phase = "recipes"
            skills, unmatched, counts = wowhead_recipes.build_recipes(recipes, zones, cache.get, report["issues"])
            atomic_json(directory / "recipe_unmatched.json", unmatched)
            atomic_json(directory / "recipe_skill.json", skills)
            report["recipes"] = counts
            report["completed"].append(phase)
            phase = "item_sources"
            sources = wowhead_drops.build_sources(market, cache.get, report["issues"])
            atomic_json(directory / "item_sources.json", sources)
            report["items"] = len(sources)
            report["completed"].append(phase)
            phase = "drops"
            vanilla = dropdb.build(directory, publish=False)
            drops = wowhead_drops.build_drops(vanilla, sources, zones, market, cache.get, report["issues"])
            atomic_json(directory / "drops.json", drops)
            report["mobs"] = len(drops["mobs"])
            report["completed"].append(phase)
        except (ValueError, KeyError, TypeError, OSError) as exc:
            report["failure"] = {"phase": phase, "reason": str(exc), "last_page": cache.last_url}
            raise ValueError(f"{phase}: {exc}") from exc
        finally:
            atomic_json(directory / "wowhead_report.json", report)
    return report
