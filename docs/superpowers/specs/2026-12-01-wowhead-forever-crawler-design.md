# Wowhead Forever crawler design

Ticket: WOWADDONS-1  
Branch: `ah-gold`  
Date: 2026-12-01

## Purpose

Replace AHGold's incomplete vanilla recipe and loot data with World of Warcraft Forever data from Wowhead. Recipe accuracy comes first because it affects crafting decisions. Item sources and NPC loot then improve the passive zone and farming views.

The implementation will run the whole ticket continuously: all nine professions, eligible item sources, discovered NPC loot tables, merged output, and export verification.

## Approved decisions

- Read HTML from supplied page archives or Firecrawl’s existing raw HTML index. Retrieve public tooltip JSON directly from Nether.
- Use a modular, standard-library Python implementation. Do not add an SDK, pytest, or a model-validation dependency.
- Preserve existing JSON consumers by adding fields rather than renaming or reshaping existing fields.
- Keep unknown facts unknown. In particular, do not claim that 23-hour elemental transmutes share a cooldown until evidence confirms it.
- Run live requests slowly, cache every raw response, and make a warm-cache rerun perform zero HTTP requests.

## Scope

### In scope

1. Profession recipes for Alchemy, Blacksmithing, Cooking, Enchanting, Engineering, First Aid, Leatherworking, Mining, and Tailoring.
2. Recipe cooldowns, known shared-cooldown metadata, source details, binding, required character level, and tk.gg join reporting.
3. Item sources for every auction commodity with at least 20 units sold per day.
4. Full Wowhead loot tables and spawn data for NPCs discovered through those item sources.
5. A merged `drops.json` that uses Wowhead records where available and vanilla records only as fallback.
6. `python3 ahgold/ahgold.py export --extras`, using the new generated files. Since the Farm and Craft tabs were parked on 2026-12-03, `export` writes prices and flip levels only on a fresh setup or after `export --no-extras`. `export --extras` is remembered, so later plain exports, including the hourly timer, keep writing farm and recipe data.
7. Offline parser and merge tests using the supplied real fixtures.

### Out of scope

- Automated gameplay or in-game cooldown experiments.
- Fuzzy recipe matching that could silently join the wrong recipe.
- Coin replacement. Wowhead does not expose it on the inspected NPC pages, so cmangos remains the coin source.
- Refactoring unrelated AHGold or Grand Theft Azeroth behavior.

## Components

### `ahgold/wowhead_fetch.py`

Own all HTTP and raw-cache behavior.

- Call Firecrawl's `POST https://api.firecrawl.dev/v2/scrape` endpoint with raw HTML format and cache-only lookup. The index lookup requests the prior seven days. The local raw-page cache lasts thirty days.
- Read `FIRECRAWL_API_KEY` from the process environment. Never log or persist the key.
- Support Wowhead HTML pages and tooltip JSON responses. Decode tooltip JSON if Firecrawl returns it directly or wraps it in a simple HTML body.
- Use one rate limiter for every Wowhead request, with at least two seconds between request starts.
- Retry temporary failures and honor `Retry-After`. Use bounded exponential backoff for other retryable failures.
- Cache every successful raw response before parsing. Key cache files by a stable hash of the full URL and store the URL and fetch time alongside the content. Response metadata is not kept.
- Reuse cached responses younger than 30 days without calling Firecrawl.
- If a refresh fails and an older cached response exists, use the stale response and mark it stale in the crawl report. If no cached response exists, record the failure.
- Write cache and output files atomically so interruption cannot leave partial JSON or HTML.

The fetch module will accept a transport interface in tests. Tests can then prove request counts, rate decisions, retries, and cache behavior without network access.

### `ahgold/wowhead_parse.py`

Contain pure parsers with no filesystem or network side effects.

- Parse `var listviewspells` with brace and string awareness, then quote bare JavaScript object keys before JSON decoding.
- Parse `new Listview({ ... data: [...] })` blocks by block id. Do not use a fixed character window that can truncate large rows.
- Parse item source blocks, NPC `drops`, zone Listviews, and `g_mapperData` spawn coordinates.
- Raise `ValueError` for missing or malformed required data. Never substitute `_totalCount` for a row's own `outof`.

As built, tooltip cooldowns, `taught-by-item` and `sourcemore` details, character-level requirements and binding text are parsed in `ahgold/wowhead_recipes.py`, and the callers in `wowhead_recipes.py` and `wowhead_drops.py` turn parse errors into report entries.

### `ahgold/wowhead_recipes.py` and `ahgold/wowhead_drops.py`

Own joins, calculations, confidence metadata, and vanilla fallback merging.

- Build recipe entries and the unmatched report.
- Build item-source records and the discovered NPC id set.
- Convert NPC drop rows to expected item counts per kill.
- Merge Wowhead NPC records with vanilla drops, spawns, metadata, and coin according to the fallback rules below.
- Write outputs only after their phase validates successfully. Existing valid outputs remain untouched if that phase fails.

### `ahgold/wowhead.py`

Orchestrate the full pipeline in order:

1. Load the current market snapshot and tk.gg recipes through the existing cache-aware helpers.
2. Fetch and parse the zone list, then all nine profession lists. A missing zone list stops the run here.
3. Fetch recipe tooltips and required detail pages, then write `recipe_skill.json` and `recipe_unmatched.json`.
4. Select eligible commodities and write `item_sources.json`.
5. Fetch and parse the discovered NPC pages.
6. Build the vanilla fallback dataset, merge Wowhead records, and write `drops.json`.
7. Write `wowhead_report.json` with counts, cache use, stale responses, parse issues, unmatched recipes, and failed URLs.

Each phase saves resumable raw data. A rerun parses fresh cached pages again and fetches only missing or expired responses.

### `ahgold/ahgold.py`

Add a `wowhead` subcommand that runs the full pipeline. Keep `export` as a separate command. Export must never trigger a crawl.

## Recipe behavior

### Profession parsing

Parse every profession row into the intermediate result. Profession rank rows and other non-recipe spells must be counted and reported rather than silently mistaken for craft recipes.

For each craft with a created item, use the output key `<recipe name>|<created item id>`. Preserve the existing fields:

- `skill`: `learnedat`
- `colors`: the four skill thresholds when present
- `source`: Wowhead's source value or values
- `spell`: spell id

Add:

- `cooldown_hours`: numeric hours, or `null`
- `shared_cooldown_group`: a known group name, or `null`
- `source_detail`: normalized vendor, NPC, zone, price, reputation, and related source fields
- `bind`: explicit binding text, or `null`
- `required_level`: explicit required character level, or `null`

### Cooldowns

Convert tooltip units without first rounding the source value:

- days: multiply by 24
- hours: use the numeric value
- minutes: divide by 60

Required checks include:

- Mooncloth, spell 18560: skill 230 and approximately 95 hours from `3.958 days`
- Transmute: Arcanite, spell 17187: skill 275 and approximately 47 hours from `1.958 days`
- Transmute: Undeath to Water, spell 17563: 23 hours

Wowhead tooltips do not establish cooldown sharing. Record the owner-reported Arcanite and Legionite relationship in a small, explicit spell-id-based group mapping. Do not hardcode cooldown durations. Leave the 23-hour transmute group `null` until verified.

### Source details

Use the spell page's `taught-by-item` Listview and its `sourcemore` rows. Preserve NPC and zone ids as well as display names. Resolve zone names through the Forever zone list. Capture price and reputation only when the page provides them.

Mooncloth must identify Qia in Everlook as its pattern vendor. Missing details remain `null` and appear in the report rather than being inferred from comments or Classic databases.

### tk.gg join

Join on normalized recipe name plus created item id. Normalization may collapse whitespace and surrounding punctuation only. Do not use name-only or fuzzy matches.

Every tk.gg recipe must appear exactly once in one of these outcomes:

- joined to a Wowhead spell and included in `recipe_skill.json`
- listed in `recipe_unmatched.json` with a stable reason, such as missing created item, no exact name match, or ambiguous candidates

The report includes joined and unmatched totals by profession.

## Item-source behavior

Select rows where `commodity` is true and `vol24` is at least 20. Do not require a current ask price.

Parse these blocks when present:

- `dropped-by`
- `contained-in-item`
- `fished-in`
- `gathered-from-object`
- `mined-from-object`
- `created-by-spell`
- `reagent-for`
- `skinned-from`
- `sold-by`

Write `item_sources.json`, keyed by item id. Each item records its source blocks. Preserve useful source-row fields such as source id, name, location, level, skill, and stack information.

Every sampled source row adds:

- `rate`: `count / outof`
- `count`: the row's own count
- `outof`: the row's own sample size
- `classicEra`: normalized boolean, default false
- `low_confidence`: true when `outof` is below 200

Rows without a valid positive `outof` receive no calculated rate and produce a parse issue. Never borrow `_totalCount` or another row's denominator.

## NPC and drop behavior

### NPC discovery and parsing

Fetch the zone list once. Fetch NPC pages for the union of NPC ids found in `dropped-by` and `skinned-from` item-source rows, plus ids required by verification fixtures.

For each NPC page:

- Parse the complete `drops` Listview.
- Parse spawn coordinates from `g_mapperData` by zone.
- Capture item metadata exposed by drop rows.
- Use the NPC's own `outof` on every drop row.
- Compute expected item count as `count / outof * average(stack)`, where `stack` is the row's minimum and maximum stack size. Default the stack multiplier to 1 when absent.

Burning Exile must preserve Elemental Fire as `543 / 3826`, not a Classic rate. Highland Spider `260803` must survive the merge as a Forever-only NPC.

### Fallback and merge

Start with the existing vanilla dataset so current consumers retain coverage. Overlay each successfully parsed Wowhead NPC. Add Forever-only NPCs that do not exist in vanilla.

Use the most specific available source for each field group:

- Loot: Wowhead, otherwise cmangos
- Skinning: Wowhead when a supported skinning block exists, otherwise cmangos
- Spawns and primary zone: Wowhead mapper data, otherwise pfQuest
- Respawn: Wowhead when exposed, otherwise pfQuest
- Coin: cmangos, or zero for a Forever-only NPC with no coin source
- Item metadata: Wowhead where exposed, otherwise cmangos or auction metadata

A mixed record is valid, but its provenance must be explicit. Add `sources` with `loot`, `skin`, `spawns`, `respawn`, `coin`, and `items` entries. Also add a top-level `source` summary of `wowhead`, `vanilla`, or `mixed`.

### `drops.json` compatibility

Keep the existing fields and two-element rows:

```json
{
  "mobs": [
    {
      "id": 2760,
      "name": "Burning Exile",
      "lo": 38,
      "hi": 39,
      "coin": 0,
      "fac": "",
      "zone": "Arathi Highlands",
      "spawns": 0,
      "respawn": 0,
      "loot": [[7068, 0.14192368]],
      "skin": []
    }
  ],
  "items": {
    "7068": {"name": "Elemental Fire", "cls": 7, "quality": 1, "sell": 0}
  }
}
```

Add `loot_meta` and `skin_meta` to each mob, keyed by item id. This preserves the exact existing `loot` and `skin` shapes while attaching per-row accuracy data:

```json
"loot_meta": {
  "7068": {
    "count": 543,
    "outof": 3826,
    "classicEra": false,
    "low_confidence": false
  }
}
```

Do not change existing numeric values to strings or replace the existing item metadata keys.

## Export integration

Update `ahgold/export.py` to read each matched recipe's cooldown from `recipe_skill.json`. Remove `COOLDOWN_HOURS` after that path is covered by tests.

Keep the existing Lua recipe row layout. Continue using the first two elements of `loot` and `skin`; the new metadata maps do not change farm calculations.

`export --extras` behavior remains:

- Use `drops.json` when present, otherwise build the vanilla fallback.
- Use `recipe_skill.json` when present, otherwise retain the current empty-skill fallback.
- Write the same AHGoldData addon and Lua row fields.

The implementation must verify generated Craft rows for all nine professions. Final visual confirmation in the WoW Craft tab requires the owner because the game is unavailable in the development environment.

## Failure handling

- A malformed required page produces a specific parse issue with its URL and entity id.
- An incomplete entity phase saves recoverable results to `*.partial.json`. Published outputs survive and the command reports incomplete coverage with a nonzero exit. Required profession lists and spell tooltips still gate recipe publication.
- A partially completed crawl remains resumable through its raw cache.
- Any unresolved required URL appears in `wowhead_report.json`. Unmatched tk.gg recipes are counted there and listed one by one in `recipe_unmatched.json`.
- Fetch or parse failures that make a required phase incomplete produce a nonzero exit.
- Unmatched recipes alone do not invalidate parsed Wowhead data, but they prevent the ticket from being called complete until reviewed against the acceptance criteria.

## Testing and acceptance

### Offline tests

Use standard-library `unittest`. Commit compact excerpts from the supplied real fixtures so the test suite does not depend on a particular home directory. Also support an optional local full-fixture validation run against `~/.local/share/ahgold/wowhead-samples/`.

Cover:

- Alchemy 191, Tailoring 422, and Leatherworking 521 profession rows
- all nine profession parsers through live validation
- profession-row truncation detection
- Mooncloth, Arcanite, and Undeath to Water cooldowns and skills
- Qia and Everlook source details for Mooncloth
- every tk.gg recipe classified as joined or unmatched
- Burning Exile's 543/3826 Elemental Fire rate
- Highland Spider 260803 as a Forever-only NPC
- `classicEra` normalization and samples below 200 marked low confidence
- no use of `_totalCount`
- expected stack-count calculations
- Wowhead, vanilla, and mixed provenance
- existing two-element loot and skin rows
- dynamic cooldown export with no hardcoded cooldown table
- cache freshness, stale fallback, retries, and atomic output
- a rerun with all caches warm making zero HTTP requests

### Live verification

Run the full importer with a complete archive or indexed pages and two-second or slower request pacing. Validate row counts and the report before export. Then run:

```bash
python3 ahgold/ahgold.py export --extras
python3 -m unittest discover -s ahgold/tests
node dev/check.js
```

Inspect the generated data for recipe, item-source, NPC, and fallback coverage. The exporter does not embed `item_sources.json`, so inspect that file directly. Ask the owner to turn the parked tabs on with `/ahg extras` and perform the final in-game Craft tab check before treating that visual acceptance criterion as verified.
