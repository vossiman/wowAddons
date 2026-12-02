# Forever data for AHGold

Run `python3 ahgold/ahgold.py wowhead` to update the recipe, item-source, and NPC datasets. Run `python3 ahgold/ahgold.py export` to write the game addon data, then use `/reload` in the client. The hourly auction timer only collects prices and exports the last available datasets.

The importer reads spell tooltips from the public Nether endpoint. For HTML it requests raw pages already indexed by Firecrawl using `FIRECRAWL_API_KEY` from the process environment. Firecrawl searches its previous seven days of indexed pages. The report lists missing pages. An alternative is to pass an archive supplied by the data publisher:

```sh
python3 ahgold/ahgold.py wowhead --pages /path/to/forever-pages
```

Store each archive file at its URL's hostname and path, without an extra extension. For example, the zone list lives at `www.wowhead.com/forever/zones` and the Mooncloth tooltip at `nether.wowhead.com/forever/tooltip/spell/18560`. Archive mode reads Wowhead data locally. The auction feed and the vanilla fallback use their own caches.

Outputs live under `$AHGOLD_DATA`, defaulting to `$XDG_DATA_HOME/ahgold` or `~/.local/share/ahgold`. Inspect `wowhead_report.json` for completed phases, failures, stale inputs, and coverage. `recipe_unmatched.json` records auction recipes without a unique match. Missing detail, item, or NPC pages yield `*.partial.json` files for inspection and a nonzero exit. The exporter keeps using the last published dataset for that phase. Missing profession lists or spell tooltips stop the recipe phase while item and NPC processing continues. Successful raw requests are cached for 30 days under `cache/wowhead`.

To run the offline suite from the repository root:

```sh
python3 -m unittest discover -s ahgold/tests
texlua AHGold/tests/sell_test.lua
node dev/check.js
```
