"""Build AHGold recipe metadata from Wowhead Forever pages and the tk.gg feed."""

import json
import re
import unicodedata
from collections import defaultdict
from html import unescape

if __package__:
    from .wowhead_parse import listviews, spell_rows
else:
    from wowhead_parse import listviews, spell_rows


WOWHEAD = "https://www.wowhead.com/forever"
TOOLTIP_URL = "https://nether.wowhead.com/forever/tooltip/spell/{}"
PROFESSIONS = {
    "Alchemy": "professions/alchemy",
    "Blacksmithing": "professions/blacksmithing",
    "Cooking": "secondary-skills/cooking",
    "Enchanting": "professions/enchanting",
    "Engineering": "professions/engineering",
    "First Aid": "secondary-skills/first-aid",
    "Leatherworking": "professions/leatherworking",
    "Mining": "professions/mining",
    "Tailoring": "professions/tailoring",
}

# The owner reported this pair shares a timer. Tooltip durations alone do not
# establish a relationship, including for the 23-hour elemental transmutes.
SHARED_COOLDOWNS = {17187: "arcanite_legionite", 1317279: "arcanite_legionite"}

_LIST_TOTAL = re.compile(r"<b>[\d,]+</b>\s*-\s*<b>[\d,]+</b>\s*of\s*<b>([\d,]+)</b>")
_HTML_TAG = re.compile(r"<!--.*?-->|<[^>]*>", re.DOTALL)
_TOOLTIP_HEADER = re.compile(r"<th\b[^>]*>(.*?)</th>", re.IGNORECASE | re.DOTALL)
_COOLDOWN = re.compile(
    r"\b(\d+(?:\.\d+)?)\s*(days?|hours?|hrs?|minutes?|mins?|seconds?|secs?)\s+cooldown\b",
    re.IGNORECASE,
)
_BINDING = re.compile(
    r"\b(?:Binds when (?:picked up|equipped|used)|"
    r"Binds to (?:account|Battle\.net account|Warband)|Soulbound|"
    r"Account Bound|Warbound(?: until Equipped)?)\b",
    re.IGNORECASE,
)
_REQUIRED_LEVEL = re.compile(r"\bRequires Level\s+(\d+)\b", re.IGNORECASE)
_ITEM_METADATA = re.compile(r"WH\.Gatherer\.addData\(\s*3\s*,\s*\d+\s*,\s*(?=\{)")


def _positive_id(value):
    return value if type(value) is int and value > 0 else None


def _normalized_name(name):
    name = " ".join(name.split())
    while name and unicodedata.category(name[0]).startswith("P"):
        name = name[1:].lstrip()
    while name and unicodedata.category(name[-1]).startswith("P"):
        name = name[:-1].rstrip()
    return name


def _issue(issues, kind, url, entity_id, message, **details):
    issues.append({
        "phase": "recipes", "kind": kind, "url": url, "entity_id": entity_id,
        "message": message, **details,
    })


def _required_page(get, parse, issues, url, entity_id, *, optional=False):
    try:
        page = get(url)
        if not isinstance(page, str) or not page.strip():
            raise ValueError("empty response")
        return parse(page)
    except (ValueError, OSError) as exc:
        if optional:
            _issue(issues, "missing_detail_page", url, entity_id, str(exc))
            return None
        _issue(issues, "required_page", url, entity_id, str(exc))
        error = OSError if isinstance(exc, OSError) else ValueError
        raise error(f"{url} ({entity_id}): {exc}") from exc


def _profession_rows(page):
    rows = spell_rows(page)
    if not isinstance(rows, list) or not rows:
        raise ValueError("missing or empty profession spell list")
    totals = {int(total.replace(",", "")) for total in _LIST_TOTAL.findall(page)}
    if totals and len(rows) not in totals:
        raise ValueError(f"parsed {len(rows)} spells, but the page reports {sorted(totals)}")
    seen = set()
    for row in rows:
        if not isinstance(row, dict) or not _positive_id(row.get("id")):
            raise ValueError("profession row is missing a spell id")
        if row["id"] in seen:
            raise ValueError(f"duplicate profession spell {row['id']}")
        seen.add(row["id"])
        if not isinstance(row.get("name"), str) or not _normalized_name(row["name"]):
            raise ValueError(f"spell {row['id']} is missing a name")
        creates = row.get("creates")
        if creates is not None and not isinstance(creates, list):
            raise ValueError(f"spell {row['id']} has a malformed creates row")
        product = creates[0] if creates else None
        if product is not None and (type(product) is not int or product < 0):
            raise ValueError(f"spell {row['id']} has an invalid created item id")
    return rows


def _plain(html):
    return " ".join(unescape(_HTML_TAG.sub(" ", html)).split())


def _match(pattern, text):
    match = pattern.search(text)
    return match[0] if match else None


def _tooltip(page):
    # Firecrawl may return JSON directly or inside a preformatted HTML body.
    page = page.strip().lstrip("\ufeff")
    if page.startswith("<"):
        wrapper = re.search(r"<pre\b[^>]*>(.*?)</pre>", page, re.IGNORECASE | re.DOTALL)
        if not wrapper:
            wrapper = re.search(r"<body\b[^>]*>(.*?)</body>", page, re.IGNORECASE | re.DOTALL)
        if not wrapper:
            raise ValueError("expected tooltip JSON")
        page = wrapper[1].strip()
        if not page.startswith("{") or "&quot;tooltip&quot;" in page:
            page = unescape(page)
    try:
        data = json.loads(page)
    except json.JSONDecodeError as exc:
        raise ValueError("invalid tooltip JSON") from exc
    if not isinstance(data, dict) or not isinstance(data.get("tooltip"), str) or not data["tooltip"].strip():
        raise ValueError("missing spell tooltip")
    return data["tooltip"]


def _tooltip_metadata(html):
    # The embedded created-item tooltip follows this marker. Its equipment
    # requirements do not describe the recipe or teaching item.
    spell_html = html.partition("<!--ndstart-->")[0]
    marked = re.findall(r"<!--cooldownText-->(.*?)<!--cooldownText-->", spell_html, re.DOTALL)
    text = _plain(spell_html)
    labels = marked or _TOOLTIP_HEADER.findall(spell_html) or [spell_html]
    matches = (_COOLDOWN.fullmatch(_plain(label)) for label in labels)
    match = next((match for match in matches if match), None)
    hours = None
    if match:
        value, unit = float(match[1]), match[2].lower()[0]
        if unit == "d":
            hours = value * 24
        elif unit == "m":
            hours = value / 60
        elif unit == "s":
            hours = value / 3600
        else:
            hours = value
    required = _REQUIRED_LEVEL.search(text)
    return hours, _match(_BINDING, text), int(required[1]) if required else None


def _detail_page(page, spell):
    source_blocks = ("taught-by-item", "taught-by-npc")
    views = listviews(page, source_blocks)
    expected = f"g_spells[{spell}].tooltip_enus"
    if expected not in page and not any(block in views for block in source_blocks):
        raise ValueError("spell detail page is missing spell data")
    # A tab can be absent, but its advertised data must parse successfully.
    for block in source_blocks:
        if re.search(rf"\bid\s*:\s*['\"]{block}['\"]", page) and block not in views:
            raise ValueError(f"could not parse {block} Listview")
        if block in views and (not isinstance(views[block], list)
                               or any(not isinstance(row, dict) for row in views[block])):
            raise ValueError(f"malformed {block} Listview")
    items = {}
    decoder = json.JSONDecoder()
    for match in _ITEM_METADATA.finditer(page):
        try:
            values, _ = decoder.raw_decode(page, match.end())
        except json.JSONDecodeError:
            continue
        items.update(values)
    return views, items


def _item_binding(item):
    binding = item.get("bind")
    if isinstance(binding, str):
        return _match(_BINDING, binding)
    # Forever changelogs explicitly put the current value before "instead of".
    # Restrict the check to the teaching item row, away from page comments.
    for line in (item.get("envChange") or {}).get("lines", []):
        current = line.split(" instead of ", 1)[0].strip()
        if _BINDING.fullmatch(current):
            return current
    return None


def _source_detail(views, items, zones):
    details = []
    for item in views.get("taught-by-item", []):
        item_id = item.get("id")
        equip = items.get(str(item_id), {}).get("jsonequip") or {}
        sources = item.get("source") or []
        source = sources[0] if isinstance(sources, list) and len(sources) == 1 else None
        if type(sources) is int:
            source = sources
        for more in item.get("sourcemore") or [{}]:
            if not isinstance(more, dict):
                continue
            kind, entity_id, zone_id = more.get("t"), more.get("ti"), _positive_id(more.get("z"))
            source_code = more.get("source", source)
            vendor = more.get("n") if kind == 1 and source_code == 5 else None
            reputation = more.get("reputation", item.get("reputation"))
            if reputation is None and _positive_id(equip.get("reqfaction")) and "reqrep" in equip:
                reputation = {"faction_id": equip["reqfaction"], "standing": equip["reqrep"]}
            details.append({
                "item_id": item_id,
                "item_name": item.get("name"),
                "source": source_code if source_code is not None else sources or None,
                "type": kind,
                "id": entity_id,
                "name": more.get("n"),
                "npc_id": entity_id if kind == 1 else None,
                "vendor": vendor,
                "zone_id": zone_id,
                "zone": zones.get(zone_id),
                "locality": more.get("locality"),
                "price": more.get("price", more.get("cost", equip.get("buyprice") if vendor else None)),
                "reputation": reputation,
                "bind": _item_binding(item),
                "required_level": _positive_id(item.get("reqlevel")) or _positive_id(equip.get("reqlevel")),
                "sourcemore": more or None,
            })
    for npc in views.get("taught-by-npc", []):
        locations = [z for z in npc.get("location") or [] if _positive_id(z)]
        for zone_id in locations or [None]:
            details.append({
                "source": 6, "type": 1, "id": npc.get("id"), "name": npc.get("name"),
                "npc_id": npc.get("id"), "zone_id": zone_id, "zone": zones.get(zone_id),
                "price": npc.get("trainingcost"),
            })
    return details


def _teaching_item(get, item_id, zones, details, issues):
    """Fill vendor and learning requirements from the pattern itself."""
    url = f"{WOWHEAD}/item={item_id}"
    def parse(page):
        views = listviews(page, {"sold-by"})
        identity = re.search(r"g_pageInfo\s*=\s*\{\s*type\s*:\s*3\s*,\s*typeId\s*:\s*(\d+)", page)
        if identity and int(identity[1]) != item_id:
            raise ValueError("unexpected teaching item")
        if not identity and "sold-by" not in views:
            raise ValueError("missing teaching item data")
        return views.get("sold-by", [])
    vendors = _required_page(get, parse, issues, url, item_id, optional=True) or []
    related = [d for d in details if d.get("item_id") == item_id]
    placeholder = next((d for d in related if not d.get("id") and not d.get("sourcemore")), None)
    for vendor in vendors:
        if not _positive_id(vendor.get("id")) or not isinstance(vendor.get("name"), str) or not vendor["name"]:
            _issue(issues, "missing_detail_page", url, item_id, "sold-by row lacks vendor identity")
            continue
        locations = [z for z in vendor.get("location") or [] if _positive_id(z)]
        for zone_id in locations or [None]:
            record = next((d for d in related if d.get("npc_id") == vendor["id"]
                           and (zone_id is None or d.get("zone_id") in (zone_id, None))), None)
            if record is None:
                record = {key: related[0].get(key) for key in
                          ("item_id", "item_name", "reputation", "required_level", "bind")}
                record.update(zone_id=None, zone=None, locality=None, price=None)
                details.append(record)
                related.append(record)
                if placeholder and placeholder in details:
                    details.remove(placeholder)
            record.update(source=5, npc_id=vendor["id"], vendor=vendor["name"],
                          id=vendor["id"], name=vendor["name"], type=1)
            if zone_id:
                record.update(zone_id=zone_id, zone=zones.get(zone_id))
            if vendor.get("cost") is not None:
                record["cost"] = vendor["cost"]
                cost = vendor["cost"]
                if isinstance(cost, list) and len(cost) == 1 and isinstance(cost[0], list):
                    cost = cost[0]
                if isinstance(cost, list) and cost and type(cost[0]) is int:
                    record["price"] = cost[0]
                elif type(cost) is int:
                    record["price"] = cost
            if vendor.get("locality"):
                record["locality"] = vendor["locality"]
    tip_url = f"https://nether.wowhead.com/forever/tooltip/item/{item_id}"
    tooltip = _required_page(get, _tooltip, issues, tip_url, item_id, optional=True)
    if tooltip is None:
        return
    # The next named item starts the embedded output item's tooltip.
    pattern = tooltip.partition("<!--pvpEquip-->")[0]
    named_items = pattern.split("<!--nstart-->", 2)
    if len(named_items) == 3:
        pattern = named_items[1]
    pattern_text = _plain(pattern)
    level = _REQUIRED_LEVEL.search(pattern_text)
    for record in details:
        if record.get("item_id") == item_id:
            record["bind"] = _match(_BINDING, pattern_text) or record.get("bind")
            record["required_level"] = int(level[1]) if level else record.get("required_level")


def _one_known(details, field):
    values = {row[field] for row in details if row.get(field) is not None}
    return next(iter(values)) if len(values) == 1 else None


def _recipe_metadata(row, zones, get, issues):
    spell = row["id"]
    tooltip_url = TOOLTIP_URL.format(spell)
    html = _required_page(get, _tooltip, issues, tooltip_url, spell)
    cooldown, bind, level = _tooltip_metadata(html)
    spell_html = html.partition("<!--ndstart-->")[0]
    unknown_cooldown = cooldown is None and ("<!--cooldownText-->" in spell_html or
        any("cooldown" in _plain(header).lower() for header in _TOOLTIP_HEADER.findall(spell_html)))
    if unknown_cooldown:
        _issue(issues, "unknown_cooldown", tooltip_url, spell, "could not read cooldown duration")

    detail_url = f"{WOWHEAD}/spell={spell}"
    detail = _required_page(get, lambda page: _detail_page(page, spell), issues, detail_url, spell, optional=True)
    details = _source_detail(*detail, zones) if detail else []
    for item_id in sorted({detail["item_id"] for detail in details if detail.get("item_id")}):
        _teaching_item(get, item_id, zones, details, issues)
    if not details or not any(detail.get("id") for detail in details):
        _issue(issues, "missing_source_detail", detail_url, spell, "no named recipe source was provided")
    for detail in details:
        if detail.get("zone_id") is not None and detail.get("zone") is None:
            _issue(issues, "unknown_source_zone", detail_url, spell, "source zone is missing from zone list",
                   zone_id=detail["zone_id"])
        if detail.get("vendor") and not detail.get("locality"):
            _issue(issues, "missing_vendor_locality", detail_url, spell, "vendor subzone was not provided",
                   npc_id=detail["npc_id"], zone_id=detail["zone_id"])

    return {
        "skill": row.get("learnedat"),
        "colors": row.get("colors"),
        "source": row.get("source"),
        "spell": spell,
        "cooldown_hours": cooldown,
        "cooldown_unknown": unknown_cooldown,
        "shared_cooldown_group": SHARED_COOLDOWNS.get(spell),
        "source_detail": details or None,
        "bind": bind or _one_known(details, "bind"),
        "required_level": level or _positive_id(row.get("reqlevel")) or _one_known(details, "required_level"),
    }


def _counts():
    return dict(rows=0, crafts=0, profession_ranks=0, no_created_item=0, joined=0, unmatched=0)


def build_recipes(feed, zones, get, issues):
    """Return skill records, unmatched feed rows, and counts by profession.

    All page reads go through get(url). A failed required page raises after
    recording its URL and profession or spell id in issues.
    """
    counts = defaultdict(_counts)
    by_key = defaultdict(dict)
    for profession, slug in PROFESSIONS.items():
        url = f"{WOWHEAD}/spells/{slug}"
        rows = _required_page(get, _profession_rows, issues, url, profession)
        tally = counts[profession]
        tally["rows"] = len(rows)
        for row in rows:
            creates = row.get("creates")
            item = _positive_id(creates[0]) if creates else None
            if item is not None:
                tally["crafts"] += 1
                by_key[_normalized_name(row["name"]), item].setdefault(row["id"], row)
            elif row.get("rank") and row["name"] == profession:
                tally["profession_ranks"] += 1
            else:
                tally["no_created_item"] += 1

    skills = {}
    for (name, item), candidates in by_key.items():
        if len(candidates) != 1:
            _issue(issues, "ambiguous_candidates", None, item, "multiple spells create this recipe key",
                   name=name, candidate_spell_ids=sorted(candidates))
            continue
        row = next(iter(candidates.values()))
        skills[f"{row['name']}|{item}"] = _recipe_metadata(row, zones, get, issues)

    unmatched = []
    for recipe in feed:
        name, item = recipe["name"], _positive_id(recipe.get("item"))
        tally = counts[recipe["prof"]]
        candidates = by_key.get((_normalized_name(name), item), {})
        if len(candidates) == 1:
            row = next(iter(candidates.values()))
            # Export still indexes by the original, unnormalized tk.gg name.
            skills[f"{name}|{item}"] = skills[f"{row['name']}|{item}"]
            tally["joined"] += 1
            continue
        reason = "missing_created_item" if item is None else "no_exact_name_match"
        if candidates:
            reason = "ambiguous_candidates"
        unmatched.append({**recipe, "reason": reason, "candidate_spell_ids": sorted(candidates)})
        tally["unmatched"] += 1

    totals = {key: sum(tally[key] for tally in counts.values()) for key in _counts()}
    return skills, unmatched, {**totals, "by_profession": dict(counts)}
