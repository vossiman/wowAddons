"""Update AHGold's Forever recipe, source and loot datasets."""
import fcntl
import hashlib
import json

import dropdb
import wowhead_drops
import wowhead_parse
import wowhead_recipes
from wowhead_fetch import PageCache, atomic_json


def publish(directory, report, phase, outputs, partial=False):
    for name, value in outputs.items():
        filename = f"{name}.partial.json" if partial else f"{name}.json"
        atomic_json(directory / filename, value)
    report["partial" if partial else "completed"].append(phase)


def run(directory, load_market, load_recipes, pages=None):
    cache = PageCache(directory / "cache" / "wowhead", pages)
    issues = []
    report = {"completed": [], "partial": [], "issues": issues, "cache": cache.stats}
    with (directory / "wowhead.lock").open("a") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            raise ValueError("a Forever import is already running") from None
        phase = "inputs"
        try:
            house, market = load_market()
            recipes = load_recipes()["recipes"]
            if not isinstance(recipes, list) or not recipes or not market:
                raise ValueError("empty auction recipe or market feed")
            digest = hashlib.sha256(json.dumps(recipes, sort_keys=True, separators=(",", ":")).encode())
            report["inputs"] = {"market_snapshot": house.get("snapshot"), "recipe_sha256": digest.hexdigest(),
                                "archive": str(pages.resolve()) if pages else None}
            phase = "zones"
            zones = wowhead_parse.zones(cache.get("https://www.wowhead.com/forever/zones"))
            phase = "recipes"
            try:
                skills, unmatched, counts = wowhead_recipes.build_recipes(recipes, zones, cache.get, issues)
            except (ValueError, OSError) as exc:
                report["failure"] = {"phase": phase, "reason": str(exc), "last_page": cache.last_url}
            else:
                report["recipes"] = counts
                publish(directory, report, phase, {"recipe_unmatched": unmatched, "recipe_skill": skills},
                        partial=any(issue["kind"] == "missing_detail_page" for issue in issues))
            phase = "item_sources"
            sources = wowhead_drops.build_sources(market, cache.get, issues)
            sources_partial = any(i["phase"] == phase and i["kind"] in {"fetch_error", "invalid_page"} for i in issues)
            publish(directory, report, phase, {"item_sources": sources}, partial=sources_partial)
            report["items"] = len(sources)
            phase = "drops"
            vanilla = dropdb.build(directory, publish=False)
            drops = wowhead_drops.build_drops(vanilla, sources, zones, market, cache.get, issues)
            missing_npcs = any(i["phase"] == phase and i["kind"] in {"fetch_error", "invalid_page"} for i in issues)
            publish(directory, report, phase, {"drops": drops}, partial=sources_partial or missing_npcs)
            report["mobs"] = len(drops["mobs"])
        except (ValueError, KeyError, TypeError, OSError) as exc:
            report["failure"] = {"phase": phase, "reason": str(exc), "last_page": cache.last_url}
            raise ValueError(f"{phase}: {exc}") from exc
        finally:
            atomic_json(directory / "wowhead_report.json", report)
    if "failure" in report:
        raise ValueError(report["failure"]["reason"])
    if report["partial"]:
        raise ValueError("incomplete page coverage: " + ", ".join(report["partial"]))
    return report
