# Forever data for AHGold

## Flipping

At the auction house, **Flip** (or `/ahg flip`) lists every tracked good that is priced at or below its buy ceiling, with the best use of your gold on top.

- **Tracked goods:** a stackable good is tracked when it has a current lowest price, at least 100 units sold in the last day, at least 18 hourly prices in that day with a median of one silver or more, and at least 96 hourly prices in the last week. Each export writes the price levels of every tracked good.
- **Price used:** click **Auctionator Scan**. When its summary scan completes, the list uses the prices that scan saw for 30 minutes, and a good the scan did not find on sale is left out. An ordinary search does not count as a scan, a scan only prices the auction house it ran at, and a plan from scan prices never exceeds the quantity the scan saw. The open list rebuilds every minute, so expired prices drop off by themselves. Without a fresh scan the list uses the hourly snapshot, which can be over an hour old. Auctionator's replicate scan is not read.
- **The rule** (`flip_levels` in `ahgold.py`): the resale target is the lower of the weekly and daily median, rounded down to whole silver. The ceiling is the lower of the weekly lower quartile and the price that leaves a 10% margin at the target after the 5% cut. The target needs support in at least 20% of the sampled hours: an hour counts when the lowest price stood at or above the target and units sold in that hour. That is a proxy, because the feed does not say at which price those units sold.
- **Verdict:** select a row and click Search. The header shows **BUY** at or below the ceiling and **DON’T BUY** above it, from the live listing and the quoted order.
- **Check the numbers:** `python3 ahgold/ahgold.py backtest` replays the same rule over the stored hourly prices. It counts a sale only in an hour with the lowest price at or above the target and units sold, and it leaves out signals whose holding period runs past the stored history. A position without a sale and without a price near the end of its hold is reported as unknown, apart from the settled trades. `python3 ahgold/ahgold.py flips --gold 20` prints the current list in a terminal.
- **Stock ahead of the resale:** after Search the table shows how many cheaper units stand below the resale target, in days of normal sales. Over two days the verdict is **SLOW** instead of **BUY**.
- **Selling:** the **Sell** tab lists stackable goods from the bags and from the bank (remembered from the last time the bank window was open). Selecting a good fetches its live price ladder. **Post** needs the live ladder and without one the first click only fetches it. It posts at the first price level with real stock: listings that normal sales clear within a quarter of an hour (sold per day divided by 96) are skipped, never further than 25% above the lowest listing. A good that barely sells is matched at the lowest listing to the copper. A good priced under its Flip ceiling shows **HOLD**, and **Post next** leaves it alone.
- **Reading the pane:** each good shows one verdict line and a small table. Under it come at most a short note and, with Auctionator enabled, the price Auctionator remembers. The Profit cell assumes every unit sells at the resale target after the 5% cut.
- **Right market only:** each export names its region, faction and ruleset. On a character of another faction, region or ruleset, the Flip tab stays empty and Sell refuses to post. Neutral auction houses are never traded, whatever the export says. Each purchase remembers its auction house, and Backlog only lists a lot there.

Hourly prices live in the `hour` table of `ah.sqlite`, for every stackable good on sale. Each market fetch carries the last 24 hourly prices of every good, so one run a day keeps the table free of gaps. A good with fewer than 96 priced hours in the stored week is fetched from the API. An export starts no new fetch after 90 seconds, a fetch already running may finish later, and a good that stays short of history is fetched again once its six-hour cache expires. Feed values are checked to be whole numbers before anything is written to the Lua file. A malformed feed, or a file whose tables would not close, leaves the last export in place.

The window can be resized with the bottom-right grip and moved by its title area. The **Farm** and **Craft** tabs are parked: `/ahg extras` shows them, and `python3 ahgold/ahgold.py export --extras` exports their data. That choice is remembered for the hourly timer until `export --no-extras`.

Run `python3 ahgold/ahgold.py export` to write the game addon data, then use `/reload` in the client. The hourly timer does this for prices and flip levels. Run `python3 ahgold/ahgold.py wowhead` to update the parked recipe, item-source and NPC datasets.

Select a Flip row to preview its wallet plan, or click Search to size it at the live lowest ask. The suggested size is capped at a quarter of this character’s gold while it holds under 100g (a tenth above), and at 1% of reported daily volume. A snapshot-priced plan is also capped by the snapshot’s near-price depth. Check the actual total for that quantity in the buy dialog. The 6h and 24h outlook uses up to 30 prior same-hour entries within 20% of the snapshot ask, applying their subsequent price ratios to that ask. Each horizon requires at least five comparable days and is drawn on the chart only then. The pane mentions the outlook in one line, and only when similar dips were still below the buy price a day later. Backlog retains the original outlook for new purchases.

**Flip → Backlog** (or `/ahg backlog`) keeps purchase lots for the current character. Search an item from Flip Buy and confirm its purchase in the auction house. The ledger records the quantity and confirmed quote total; select a lot for its cost and resale target. After collecting the purchase from mail, click **List** to prepare a native Sell form capped to available and unlisted units. Check the draft before posting. Listed quantities count auctions submitted from that draft; they do not represent completed sales. The Backlog header adds up profit from recorded sale prices after the cut, and the cost still tied up in unsold units. An auction that ended while the character was offline shows as **Ended**: if the mail held gold, select the lot and type `/ahg sold` to count it at its listed price, or `/ahg sold 3` when only three units sold. Use **Relist** for goods that came back. A lot is only listed at the auction house its prices belong to.

When Auctionator is enabled, Flip Buy, Backlog and Sell show its cached item price and age in the detail pane. **Auctionator Scan** at the auction house runs Auctionator’s own scan button, honoring its configured scan mode and cooldown. Its cached price is a reference. Search and the native buy dialog still supply the live verdict and order total.

Both timers are wanted by `default.target` as well as `timers.target`. That matters on a machine whose home directory is unlocked only at login: the lingering user manager starts before the unit files are readable. Such a machine needs its own hook that runs `systemctl --user daemon-reload` and then `systemctl --user start default.target` once the home is mounted. The installer does not set that hook up. To see whether the timers run, use `systemctl --user status ahgold.timer ahgold-auctionator.timer`. The "Prices are stale" message in the Flip tab only says that the snapshot loaded in the game is over 90 minutes old, which also happens when the game has not done a `/reload` since the last refresh.

The separate `ahgold-auctionator.timer` checks the account SavedVariables files every minute. WoW flushes them on logout or `/reload`. After a changed save, the watcher archives each changed realm’s item keys, copper prices and last-seen Auctionator day in `ah.sqlite` (`auctionator_slice` and `auctionator_price`). The slice timestamp is the file save time. An unchanged price cache is skipped, including rewrites that only reorder the data. To check immediately, run `python3 ahgold/ahgold.py auctionator-snapshot`.

The importer reads spell tooltips from the public Nether endpoint. For HTML it requests raw pages already indexed by Firecrawl using `FIRECRAWL_API_KEY` from the process environment. Firecrawl searches its previous seven days of indexed pages. The report lists missing pages. An alternative is to pass an archive supplied by the data publisher:

```sh
python3 ahgold/ahgold.py wowhead --pages /path/to/forever-pages
```

Store each archive file at its URL's hostname and path, without an extra extension. For example, the zone list lives at `www.wowhead.com/forever/zones` and the Mooncloth tooltip at `nether.wowhead.com/forever/tooltip/spell/18560`. Archive mode reads Wowhead data locally. The auction feed and the vanilla fallback use their own caches.

Outputs live under `$AHGOLD_DATA`, defaulting to `$XDG_DATA_HOME/ahgold` or `~/.local/share/ahgold`. Inspect `wowhead_report.json` for completed phases, failures, stale inputs, and coverage. `recipe_unmatched.json` records auction recipes without a unique match. Missing detail, item, or NPC pages yield `*.partial.json` files for inspection and a nonzero exit. The exporter keeps using the last published dataset for that phase. Missing profession lists or spell tooltips stop the recipe phase while item and NPC processing continues. Successful raw requests are cached for 30 days under `cache/wowhead`.

To run the offline suite from the repository root (run `dev/setup.sh` once first, it installs the Lua parser that `dev/check.js` needs):

```sh
python3 -m unittest discover -s ahgold/tests
texlua AHGold/tests/sell_test.lua
node dev/check.js
```
