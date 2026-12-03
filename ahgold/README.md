# Forever data for AHGold

## Flipping

At the auction house, **Flip** (or `/ahg flip`) lists every tracked good that is priced at or below its buy ceiling, with the best use of your gold on top.

- **Tracked goods:** every stackable good with at least 100 units sold a day and at least 96 hourly prices in the last week. Each export writes their price levels.
- **Price used:** click **Auctionator Scan** and the list switches to Auctionator's scan prices for 30 minutes. Without a fresh scan it uses the hourly snapshot, which can be over an hour old.
- **The rule** (`flip_levels` in `ahgold.py`): the resale target is the lower of the weekly and daily median, rounded down to whole silver. The ceiling is the lower of the weekly lower quartile and the price that leaves a 10% margin at the target after the 5% cut. The target must have traded in at least 20% of the sampled hours.
- **Verdict:** select a row and click Search. The header shows **BUY** at or below the ceiling and **DON’T BUY** above it, from the live listing and the quoted order.
- **Check the numbers:** `python3 ahgold/ahgold.py backtest` replays the same rule over the stored hourly prices. `python3 ahgold/ahgold.py flips --gold 20` prints the current list in a terminal.

Hourly prices live in the `hour` table of `ah.sqlite`. Each market fetch carries the last 24 hourly prices of every good, so one run a day keeps the table free of gaps. A good with too little stored history is fetched once from the API, at most 90 seconds per export.

The window can be resized with the bottom-right grip and moved by its title area. The **Farm** and **Craft** tabs are parked: `/ahg extras` shows them, and they need `python3 ahgold/ahgold.py export --extras`.

Run `python3 ahgold/ahgold.py export` to write the game addon data, then use `/reload` in the client. The hourly timer does this for prices and flip levels. Run `python3 ahgold/ahgold.py wowhead` to update the parked recipe, item-source and NPC datasets.

Select a Flip row to preview its wallet plan, or click Search to size it at the live lowest ask. The suggested size is capped at a quarter of this character’s gold while it holds under 100g (a tenth above), and at 1% of reported daily volume. A snapshot-priced plan is also capped by the snapshot’s near-price depth. Check the actual total for that quantity in the buy dialog. The 6h and 24h outlook uses up to 30 prior same-hour entries within 20% of the snapshot ask, applying their subsequent price ratios to that ask. Each horizon requires at least five comparable days. With less evidence the UI shows the sample count and withholds the forecast. The separate resale-target scenario shows the arithmetic if the whole order sells at the chosen target. The ranges are historical quartiles. Profit assumes a full sale at the median projected ask after the 5% cut and excludes lost deposits. Backlog retains the original outlook for new purchases.

**Flip → Backlog** (or `/ahg backlog`) keeps purchase lots for the current character. Search an item from Flip Buy and confirm its purchase in the auction house. The ledger records the quantity and confirmed quote total; select a lot for its cost and resale target. After collecting the purchase from mail, click **List** to prepare a native Sell form capped to available and unlisted units. Check the draft before posting. Listed quantities count auctions submitted from that draft; they do not represent completed sales. The Backlog header adds up profit from recorded sale prices after the cut, and the cost still tied up in unsold units.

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
