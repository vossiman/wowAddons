"""Build Forever item sources and overlay NPC data on the vanilla drop dataset."""

import json
import re
from collections import defaultdict
from html.parser import HTMLParser

if __package__:
    from .wowhead_parse import listviews, mapper_data, normalize_js_string
else:
    from wowhead_parse import listviews, mapper_data, normalize_js_string


BASE = "https://www.wowhead.com/forever"
SAMPLED_SOURCE_BLOCKS = (
    "dropped-by", "contained-in-item", "fished-in", "gathered-from-object",
    "mined-from-object", "skinned-from",
)
SOURCE_BLOCKS = (*SAMPLED_SOURCE_BLOCKS, "created-by-spell", "reagent-for", "sold-by")
SKIN_BLOCKS = ("skinning", "skinned", "skinned-from")
PAGE_INFO = re.compile(
    r'\bg_pageInfo\s*=\s*\{\s*type\s*:\s*(\d+)\s*,\s*typeId\s*:\s*(\d+)\b'
    r'(?:\s*,\s*name\s*:\s*("(?:[^"\\]|\\.)*"))?'
)
LEVEL = re.compile(r"\bLevel:\s*(\d+)(?:\s*[-–]\s*(\d+))?\b")
RESPAWN = re.compile(
    r"\bRespawn(?: time| timer)?:\s*"
    r"((?:\d+(?:\.\d+)?\s*(?:hours?|hrs?|h|minutes?|mins?|m|seconds?|secs?|s)\b[\s,]*)+)",
    re.I,
)
TIME_PART = re.compile(r"(\d+(?:\.\d+)?)\s*([hms])", re.I)
GATHERER_ITEMS = re.compile(r"\bWH\.Gatherer\.addData\(\s*3\s*,\s*16\s*,\s*(?=\{)")
ITEM_CLASSES = {
    "Consumable": 0, "Container": 1, "Weapon": 2, "Armor": 4,
    "Reagent": 5, "Projectile": 6, "Trade Goods": 7, "Recipe": 9,
    "Quiver": 11, "Quest": 12, "Key": 13, "Miscellaneous": 15,
}
ITEM_QUALITIES = dict(zip(("POOR", "COMMON", "UNCOMMON", "RARE", "EPIC"), range(5)))


def _problem(issues, url, entity_id, kind, message, **context):
    phase = "item_sources" if url.startswith(f"{BASE}/item=") else "drops"
    issues.append(dict(phase=phase, url=url, entity_id=entity_id, kind=kind, message=message, **context))


def _int_at_least(value, minimum):
    return type(value) is int and value >= minimum


def _sample(row, issues, url, entity_id, block):
    count, outof = row.get("count"), row.get("outof")
    if not _int_at_least(outof, 1) or not _int_at_least(count, 0):
        _problem(issues, url, entity_id, "invalid_sample",
                 "expected a nonnegative count and a positive row outof",
                 block=block, row_id=row.get("id"))
        return None
    return dict(count=count, outof=outof, classicEra=_classic_era(row),
                low_confidence=outof < 200)


def _classic_era(row):
    return row.get("classicEra") in (True, 1, "1", "true")


class PageUnavailable(ValueError):
    """An individual entity could not be loaded or identified."""


def _page(get, issues, entity, entity_id, blocks, *, mapper=False):
    url = f"{BASE}/{entity}={entity_id}"
    try:
        html = get(url)
    except (OSError, ValueError) as exc:
        _problem(issues, url, entity_id, "fetch_error", str(exc))
        raise PageUnavailable(f"{url}: {exc}") from exc
    try:
        if not isinstance(html, str) or not html.strip():
            raise ValueError("empty response")
        views = listviews(html, blocks)
        info = PAGE_INFO.search(html)
        name = None
        if info:
            expected_type = 3 if entity == "item" else 1
            if (int(info[1]), int(info[2])) != (expected_type, entity_id):
                raise ValueError("response identifies a different entity")
            if info[3]:
                name = json.loads(normalize_js_string(info[3]))
        elif not any(block in views for block in blocks):
            raise ValueError(f"missing {entity} data")
        for block in blocks:
            if block in views and (
                not isinstance(views[block], list)
                or any(not isinstance(row, dict) for row in views[block])
            ):
                raise ValueError(f"malformed {block} rows")
        maps = mapper_data(html) if mapper else {}
        if mapper and not isinstance(maps, dict):
            raise ValueError("malformed spawn mapper")
        return url, html, views, name, maps
    except ValueError as exc:
        _problem(issues, url, entity_id, "invalid_page", str(exc))
        raise PageUnavailable(f"{url}: {exc}") from exc


def build_sources(market_rows, get, issues):
    """Fetch eligible commodity pages and return source blocks keyed by item ID."""
    eligible = {
        row["id"] for row in market_rows
        if row.get("commodity") is True and (row.get("vol24") or 0) >= 20
    }
    sources = {}
    for item_id in sorted(eligible):
        try:
            url, _, views, _, _ = _page(get, issues, "item", item_id, SOURCE_BLOCKS)
        except PageUnavailable:
            continue  # _page recorded the page and reason.
        source = sources[str(item_id)] = {}
        for block in SOURCE_BLOCKS:
            if block not in views:
                continue
            rows = source[block] = []
            for row in views[block]:
                row = dict(row)
                rows.append(row)
                if block in SAMPLED_SOURCE_BLOCKS or "count" in row or "outof" in row:
                    row["classicEra"] = _classic_era(row)
                    row.pop("rate", None)
                    row.pop("low_confidence", None)
                    sample = _sample(row, issues, url, item_id, block)
                    if sample:
                        row.update(sample, rate=sample["count"] / sample["outof"])
    return sources


def _discovered_npcs(sources, issues):
    discovered = defaultdict(dict)
    for item_id, blocks in sources.items():
        for block in ("dropped-by", "skinned-from"):
            for row in blocks.get(block, []):
                npc_id = row.get("id")
                if not _int_at_least(npc_id, 1):
                    _problem(issues, f"{BASE}/item={item_id}", int(item_id), "invalid_npc_id",
                             "invalid NPC ID in item source", block=block, row_id=npc_id)
                    continue
                npc = discovered[npc_id]
                for field in ("name", "minlevel", "maxlevel", "classification", "type"):
                    if row.get(field) is not None:
                        npc.setdefault(field, row[field])
                react = row.get("react")
                if isinstance(react, list) and len(react) == 2:
                    known = npc.setdefault("react", [None, None])
                    for i, value in enumerate(react):
                        if known[i] is None or value == 1:
                            known[i] = value
    return discovered


def _spawn_coords(maps, zones, issues, url, npc_id):
    coords_by_zone, labels = {}, {}
    for zone_key, groups in maps.items():
        if not str(zone_key).isdigit() or not isinstance(groups, list):
            _problem(issues, url, npc_id, "invalid_mapper_zone",
                     "expected a zone ID and an array of mapper groups", zone_id=zone_key)
            continue
        zone_id = int(zone_key)
        coords, ui_name = [], None
        for group in groups:
            points = group.get("coords") if isinstance(group, dict) else None
            if not isinstance(points, list):
                _problem(issues, url, npc_id, "invalid_mapper_coords",
                         "expected a mapper coordinate array", zone_id=zone_id)
                continue
            ui_name = ui_name or group.get("uiMapName")
            for point in points:
                if (
                    isinstance(point, list) and len(point) >= 2
                    and all(type(value) in (float, int) and 0 <= value <= 100 for value in point[:2])
                ):
                    coords.append(point)
                else:
                    _problem(issues, url, npc_id, "invalid_mapper_point",
                             "expected two map percentages", zone_id=zone_id)
        if coords:
            coords_by_zone[zone_id] = coords
            labels[zone_id] = zones.get(zone_id) or ui_name or str(zone_id)
    if not coords_by_zone:
        return {}, None, None, 0
    primary = max(coords_by_zone, key=lambda zone_id: (len(coords_by_zone[zone_id]), -zone_id))
    return {str(i): coords for i, coords in coords_by_zone.items()}, primary, labels[primary], len(coords_by_zone[primary])


def _respawn_seconds(infobox):
    match = RESPAWN.search(infobox)
    if match:
        units = {"h": 3600, "m": 60, "s": 1}
        return sum(float(amount) * units[unit.lower()] for amount, unit in TIME_PART.findall(match[1]))
    return None


def _loot_rows(views, block, fallback, issues, url, npc_id):
    if block is None:
        return fallback, {}, "cmangos" if fallback is not None else None
    previous = dict(fallback or [])
    loot, meta, missed = {}, {}, set()
    for row in views[block]:
        item_id = row.get("id")
        if not _int_at_least(item_id, 1):
            _problem(issues, url, npc_id, "invalid_item_id", "invalid item ID in loot table",
                     block=block, row_id=item_id)
            continue
        sample = _sample(row, issues, url, npc_id, block)
        if sample is None:
            missed.add(item_id)
            continue
        stack = row.get("stack")
        if stack is None:
            stack = [1, 1]
        if (not isinstance(stack, (list, tuple)) or len(stack) != 2
                or not all(_int_at_least(size, 1) for size in stack) or stack[0] > stack[1]):
            _problem(issues, url, npc_id, "invalid_stack", "expected minimum and maximum stack size",
                     block=block, row_id=item_id)
            missed.add(item_id)
            continue
        if item_id in loot:
            _problem(issues, url, npc_id, "duplicate_item", "multiple loot rows for one item",
                     block=block, row_id=item_id)
            continue
        loot[item_id] = sample["count"] / sample["outof"] * (sum(stack) / 2)
        meta[str(item_id)] = sample

    if views[block] and not loot:
        return fallback, {}, "cmangos" if fallback is not None else None
    used_fallback = missed.intersection(previous).difference(loot)
    loot.update((item_id, previous[item_id]) for item_id in sorted(used_fallback))
    return [[item_id, amount] for item_id, amount in loot.items()], meta, "mixed" if used_fallback else "wowhead"


def _item_fields(row):
    fields = {
        "name": row.get("name") or row.get("name_enus") or row.get("displayName"),
        "cls": row.get("classs"),
        "quality": row.get("quality"),
        "sell": row.get("sellprice", row.get("sell")),
    }
    return {field: value for field, value in fields.items() if value is not None}


class InfoboxText(HTMLParser):
    def __init__(self):
        super().__init__()
        self.depth = 0
        self.text = []

    def handle_starttag(self, tag, attrs):
        if tag == "div" and (self.depth or dict(attrs).get("id") == "infobox-contents-0"):
            self.depth += 1

    def handle_endtag(self, tag):
        if tag == "div" and self.depth:
            self.depth -= 1

    def handle_data(self, text):
        if self.depth:
            self.text.append(text)


def _npc_records(mob, hints, zones, get, issues, wowhead_items):
    npc_id = mob["id"]
    url, html, views, name, maps = _page(
        get, issues, "npc", npc_id, ("drops", *SKIN_BLOCKS), mapper=True
    )
    mob["name"] = name or hints.get("name") or mob.get("name") or str(npc_id)
    infobox = InfoboxText()
    infobox.feed(html)
    details = " ".join(infobox.text)
    level = LEVEL.search(details)
    if level:
        mob["lo"], mob["hi"] = int(level[1]), int(level[2] or level[1])
    else:
        mob["lo"] = hints.get("minlevel", mob.get("lo", 0))
        mob["hi"] = hints.get("maxlevel", mob.get("hi", mob["lo"]))
        if mob["lo"] > mob["hi"]:
            if "maxlevel" in hints:
                mob["lo"] = mob["hi"]
            else:
                mob["hi"] = mob["lo"]
    for field in ("classification", "type"):
        if hints.get(field) is not None:
            mob[field] = hints[field]
    react = hints.get("react")
    if isinstance(react, list) and len(react) == 2:
        previous = mob.get("fac", "")
        if "unknown_reaction" in mob:
            mob["unknown_reaction"] = "".join(f for f, v in zip("AH", react) if v is None)
        mob["fac"] = "".join(faction for faction, value in zip("AH", react)
                             if value == 1 or (value is None and faction in previous))

    sources = mob["sources"]
    coords, area_id, primary_zone, count = _spawn_coords(maps, zones, issues, url, npc_id)
    if coords:
        mob.update(spawn_coords=coords, zone=primary_zone, zone_id=area_id, spawns=count)
        sources["spawns"] = "wowhead"
    respawn = _respawn_seconds(details)
    if respawn is not None:
        mob["respawn"] = respawn
        sources["respawn"] = "wowhead"

    skin_block = next((block for block in SKIN_BLOCKS if block in views), None)
    npc_items = set()
    for field, block in (("loot", "drops" if "drops" in views else None), ("skin", skin_block)):
        loot, meta, provenance = _loot_rows(views, block, mob.get(field), issues, url, npc_id)
        mob[field] = loot or []
        mob[f"{field}_meta"] = meta
        sources[field] = provenance
        if block is None:
            continue
        for row in views[block]:
            if _int_at_least(row.get("id"), 1):
                key = str(row["id"])
                npc_items.add(key)
                for name, value in _item_fields(row).items():
                    wowhead_items[key].setdefault(name, value)

    if npc_items:
        # Some NPC pages expose vendor sell prices in Gatherer data outside the drop rows.
        decoder = json.JSONDecoder()
        for match in GATHERER_ITEMS.finditer(html):
            try:
                items, _ = decoder.raw_decode(html, match.end())
            except ValueError:
                _problem(issues, url, npc_id, "invalid_item_metadata", "malformed Gatherer item data")
                continue
            for key in npc_items.intersection(items):
                equip = items[key].get("jsonequip") or {}
                if _int_at_least(equip.get("sellprice"), 0):
                    wowhead_items[key].setdefault("sell", equip["sellprice"])


def _summary(sources):
    if "mixed" in sources or ("wowhead" in sources and len(sources) > 1):
        return "mixed"
    return "wowhead" if "wowhead" in sources else "vanilla"


def _metadata_source(sources):
    if len(sources) == 1:
        return next(iter(sources))
    return "mixed" if sources else None


def _auction_item(row):
    cls, quality = row.get("cls"), row.get("quality", row.get("q"))
    return dict(name=row.get("name"), sell=row.get("sell"),
                cls=ITEM_CLASSES.get(cls) if isinstance(cls, str) else cls,
                quality=ITEM_QUALITIES.get(quality) if isinstance(quality, str) else quality)


def build_drops(vanilla, sources, zones, market_rows, get, issues):
    """Build the existing loot/skin row format with sample and source metadata."""
    mobs = {}
    for original in vanilla["mobs"]:
        mob = dict(original, loot_meta={}, skin_meta={})
        mob["sources"] = dict(loot="cmangos", skin="cmangos", spawns="pfquest",
                              respawn="pfquest", coin="cmangos", items=None)
        mobs[mob["id"]] = mob

    wowhead_items = defaultdict(dict)
    for npc_id, hints in sorted(_discovered_npcs(sources, issues).items()):
        mob = mobs.get(npc_id)
        if mob is None:
            mob = dict(id=npc_id, unknown_reaction="AH", classification=None, type=None, fac="", zone="", spawns=0, respawn=0, coin=0,
                       sources=dict.fromkeys(("loot", "skin", "spawns", "respawn", "coin", "items")))
        try:
            _npc_records(mob, hints, zones, get, issues, wowhead_items)
        except PageUnavailable:
            continue  # A missing NPC page leaves the vanilla record available.
        mobs[npc_id] = mob

    all_sources = set()
    items, item_sources = {}, {}
    market = {str(row["id"]): row for row in market_rows}
    used_items = {str(i) for mob in mobs.values() for i, _ in mob["loot"] + mob["skin"]}
    for key in sorted(set(vanilla["items"]) | used_items, key=int):
        original = vanilla["items"].get(key, {})
        auction = _auction_item(market.get(key, {}))
        wowhead = wowhead_items.get(key, {})
        item, used = {}, set()
        for field, default in (("name", key), ("cls", 0), ("quality", 0), ("sell", 0)):
            for label, fields in (("wowhead", wowhead), ("cmangos", original), ("auction", auction)):
                if fields.get(field) is not None:
                    item[field] = fields[field]
                    used.add(label)
                    break
            else:
                item[field] = default
        items[key] = item
        item_sources[key] = used
        all_sources.update(used)

    for mob in mobs.values():
        labels = set()
        for item_id, _ in mob["loot"] + mob["skin"]:
            labels.update(item_sources.get(str(item_id), ()))
        mob["sources"]["items"] = _metadata_source(labels)
        used = {value for value in mob["sources"].values() if value is not None}
        mob["source"] = _summary(used) if used else "wowhead"
        all_sources.update(used)
    return dict(mobs=list(mobs.values()), items=items, source=_summary(all_sources))
