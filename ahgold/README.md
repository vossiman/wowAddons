# Forever data for AHGold

At the auction house, **Flip** (or `/ahg flip`) shows discounted commodities for any character. Select an item on the left to inspect its price chart, snapshot ask, resale target, volume and trade plan on the right. Click Search in the detail pane to look up live listings. Drag the bottom-right grip to resize; drag the title area to move the window. Each export checks up to 50 commodities ranked by daily gold turnover with asks at least 8% below their recent 24-hour median. A row needs at least 96 hourly prices from the preceding week. The buy ceiling is the lower of the weekly lower quartile and the price allowing a 10% margin at the resale target after the 5% AH cut, before deposits. The target is the lower of the weekly and daily medians rounded down to whole silver. At least 20% of sampled hours must have a lowest ask at or above the target and positive reported sales. After a search, the header and selected row show **BUY** at or below the ceiling and **DON’T BUY** above it, using the exact item’s live unit price.

Run `python3 ahgold/ahgold.py wowhead` to update the recipe, item-source, and NPC datasets. Run `python3 ahgold/ahgold.py export` to write the game addon data, then use `/reload` in the client. The hourly auction timer only collects prices and exports the last available datasets.

Select a Flip row to preview its wallet plan, or click Search to size it at the live lowest ask. The suggested size is capped at 10% of this character’s gold, 1% of reported daily volume and the snapshot’s near-price depth. Check the actual total for that quantity in the buy dialog. The 6h and 24h outlook uses up to 30 prior same-hour entries within 20% of the snapshot ask, applying their subsequent price ratios to that ask. Each horizon requires at least five comparable days. With less evidence the UI shows the sample count and withholds the forecast. The separate resale-target scenario shows the arithmetic if the whole order sells at the chosen target. The ranges are historical quartiles. Profit assumes a full sale at the median projected ask after the 5% cut and excludes lost deposits. Backlog retains the original outlook for new purchases.

**Flip → Backlog** (or `/ahg backlog`) keeps purchase lots for the current character. Search an item from Flip Buy and confirm its purchase in the auction house. The ledger records the quantity and confirmed quote total; select a lot for its cost and resale target. After collecting the purchase from mail, click **List** to prepare a native Sell form capped to available and unlisted units. Check the draft before posting. Listed quantities count auctions submitted from that draft; they do not represent completed sales.

When Auctionator is enabled, Flip Buy, Backlog and Sell show its cached item price and age in the detail pane. **Auctionator Scan** at the auction house runs Auctionator’s own scan button, honoring its configured scan mode and cooldown. Its cached price is a reference. Search and the native buy dialog still supply the live verdict and order total.

The separate `ahgold-auctionator.timer` checks the account SavedVariables files every minute. WoW flushes them on logout or `/reload`. After a changed save, the watcher archives each changed realm’s item keys, copper prices and last-seen Auctionator day in `ah.sqlite` (`auctionator_slice` and `auctionator_price`). The slice timestamp is the file save time. An unchanged price cache is skipped, including rewrites that only reorder the data. To check immediately, run `python3 ahgold/ahgold.py auctionator-snapshot`.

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
