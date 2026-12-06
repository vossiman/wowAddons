local _, NS = ...

local P, F, R = NS.P, NS.F, NS.R
local LONGEST_DURATION = 3 -- 24 hours on Forever

NS.Tabs = {}

local function ahOpen()
    return AuctionHouseFrame and AuctionHouseFrame:IsShown()
end

local function postFailed(message, stop)
    NS.Print(message)
    return false, stop
end

-- Must run straight from a button click: the game only accepts a post from a hardware event.
local function postCommodity(entry, unitPrice)
    if not ahOpen() then return postFailed("open the auction house first", true) end
    local mismatch = NS.MarketMismatch()
    if mismatch then return postFailed("not posting: " .. mismatch, true) end
    if C_AuctionHouse.IsThrottledMessageSystemReady and not C_AuctionHouse.IsThrottledMessageSystemReady() then
        return postFailed("the auction house is busy, click again in a moment", true)
    end
    local location = ItemLocation:CreateFromBagAndSlot(entry.bag, entry.slot)
    if not C_Item.DoesItemExist(location) then
        return postFailed("that item cannot be auctioned")
    end
    if C_Item.GetItemID(location) ~= entry.id then
        return postFailed("that stack moved, use the refreshed row instead")
    end
    if not C_AuctionHouse.IsSellItemValid(location, false) then
        return postFailed("that item cannot be auctioned")
    end
    if C_AuctionHouse.GetItemCommodityStatus(location) ~= Enum.ItemCommodityStatus.Commodity then
        return postFailed("only stackable goods are posted with one click, sell gear by hand")
    end
    local quantity = C_AuctionHouse.GetAvailablePostCount(location)
    if not quantity or quantity < 1 then return postFailed("nothing left to post") end
    NS.SetFlipSellLot(nil)
    local needsConfirmation = C_AuctionHouse.PostCommodity(location, LONGEST_DURATION, quantity, unitPrice)
    if needsConfirmation then
        local sell = AuctionHouseFrame.CommoditiesSellFrame
        if sell and sell.CachePendingPost then sell:CachePendingPost(location, LONGEST_DURATION, quantity, unitPrice) end
    end
    local action = needsConfirmation and "confirm posting" or "posted"
    NS.Print(string.format("%s %d x %s at %s each", action, quantity, entry.link or "item", NS.Money(unitPrice)))
    return true
end

local function bagItems()
    local byID, list = {}, {}
    for bag = 0, 5 do
        for slot = 1, C_Container.GetContainerNumSlots(bag) or 0 do
            local info = C_Container.GetContainerItemInfo(bag, slot)
            if info and info.itemID and not info.isBound then
                local entry = byID[info.itemID]
                if not entry then
                    entry = { id = info.itemID, count = 0, link = info.hyperlink, bag = bag, slot = slot }
                    byID[info.itemID] = entry
                    list[#list + 1] = entry
                end
                entry.count = entry.count + (info.stackCount or 1)
            end
        end
    end
    return list
end

function NS.Tabs.Farm()
    local data, rows = NS.Data(), {}
    if not data then return rows, "No data." end
    local level, zone = UnitLevel("player"), GetRealZoneText()
    local kph, skinner = AHGoldDB.kph, NS.Skills()["Skinning"] ~= nil
    for _, f in ipairs(data.farms) do
        local area = f[F.AREA]
        local zoneName = (area and area > 0 and C_Map and C_Map.GetAreaInfo and C_Map.GetAreaInfo(area)) or f[F.ZONE]
        if f[F.HI] <= level + 2 and f[F.LO] >= level - 7 and (not AHGoldDB.zoneOnly or zoneName == zone) then
            local perKill = f[F.LOOT] + (skinner and f[F.SKIN] or 0)
            local rate = math.min(kph, f[F.CAP])
            rows[#rows + 1] = {
                key = f, sort = perKill * rate,
                left = string.format("%s |cff999999(%d-%d)|r %s", f[F.NAME], f[F.LO], f[F.HI], zoneName),
                right = NS.Money(perKill * rate) .. "/h",
                tip = string.format("%s per kill at %d kills per hour.\nDrops: %s%s", NS.Money(perKill), rate, f[F.TOP],
                    (not skinner and f[F.SKIN] > 0) and ("\nWith skinning: +" .. NS.Money(f[F.SKIN]) .. " per kill") or ""),
            }
        end
    end
    table.sort(rows, function(a, b) return a.sort > b.sort end)
    local scope = AHGoldDB.zoneOnly and ("Worth killing in " .. (zone or "this zone")) or "Best spots anywhere"
    return rows, string.format("%s at level %d.  %s", scope, level, NS.SessionText())
end

function NS.Tabs.Craft()
    local data, rows = NS.Data(), {}
    if not data then return rows, "No data." end
    local skills = NS.Skills()
    for _, r in ipairs(data.recipes) do
        local mine = skills[r[R.PROF]]
        if r[R.PROFIT] > 0 and r[R.SOLD] >= 20 and (mine or not AHGoldDB.mineOnly) then
            local need = r[R.SKILL] > 0 and tostring(r[R.SKILL]) or "?"
            if mine and r[R.SKILL] > mine then need = "|cffff4040" .. need .. "|r" end
            local cooldown = r[R.COOLDOWN] > 0 and string.format("  |cff66ccffevery %.1fh|r", r[R.COOLDOWN]) or ""
            if r[R.COOLDOWN] < 0 then cooldown = "  |cffaaaaaacooldown unknown|r" end
            rows[#rows + 1] = {
                itemID = r[R.ITEM], key = r, sort = r[R.PROFIT] * math.min(r[R.SOLD], 50),
                left = string.format("%s |cff999999%s %s|r%s", r[R.NAME], r[R.PROF], need, cooldown),
                right = "+" .. NS.Money(r[R.PROFIT]),
                tip = string.format("Materials %s, profit %s after the cut.\n%d sold per day.", NS.Money(r[R.COST]),
                    NS.Money(r[R.PROFIT]), r[R.SOLD]),
            }
        end
    end
    table.sort(rows, function(a, b) return a.sort > b.sort end)
    local header = AHGoldDB.mineOnly and "Recipes for your professions, by profit." or "All professions, by profit."
    if AHGoldDB.mineOnly and #rows == 0 then header = "No matching profession yet. Click Filter to see all." end
    return rows, header
end

local searchedItem, searchedName, browseReady, bookReady, browseFailed

-- Prices seen by Auctionator's last completed summary scan count as live for 30 minutes. Only goods that scan
-- listed are kept, so a good that sold out since the export drops off the list.
local SCAN_FRESH_SECONDS = 1800
local scanStamp, scanSeen, scanUnits, scanHouse = nil, {}, {}, nil

local NEUTRAL_AREAS = { 35, 976, 2255 } -- Booty Bay, Gadgetzan, Everlook

local function atNeutralHouse()
    local here = GetSubZoneText and GetSubZoneText()
    if not here or here == "" then return false end
    for _, area in ipairs(NEUTRAL_AREAS) do
        if C_Map and C_Map.GetAreaInfo and C_Map.GetAreaInfo(area) == here then return true end
    end
    return false
end

-- Which auction house this character is standing at: its faction's, or the neutral one.
local function currentHouse()
    if atNeutralHouse() then return "Neutral" end
    return UnitFactionGroup and UnitFactionGroup("player") or "unknown"
end

function NS.AuctionatorScanned(results)
    local seen, units = {}, {}
    for _, result in ipairs(results or {}) do
        local id = result.itemKey and result.itemKey.itemID
        local price, quantity = result.minPrice, result.totalQuantity
        if id and price and price > 0 and quantity and quantity > 0 then
            if not seen[id] or seen[id] > price then seen[id] = price end
            units[id] = (units[id] or 0) + quantity
        end
    end
    scanSeen, scanUnits, scanStamp, scanHouse = seen, units, GetTime(), currentHouse()
end

NS.CurrentHouse = currentHouse

-- A scan only describes the auction house it ran at, so one from the neutral house never prices the faction's.
local function scanMinutes()
    local age = scanStamp and GetTime() - scanStamp
    if not age or age < 0 or age > SCAN_FRESH_SECONDS or scanHouse ~= currentHouse() then return nil end
    return math.floor(age / 60)
end

-- One item gets a quarter of the wallet while it holds under 100g, a tenth above.
local function goldShare(wallet)
    return math.floor(wallet / (wallet < 1000000 and 4 or 10))
end

-- Units one position may hold. The exported depth counts stock near the snapshot ask, so it caps
-- only a snapshot-priced plan.
local function planQuantity(f, price, wallet, snapshotPriced, available)
    if price > f[5] then return 0 end
    return math.min(math.floor(goldShare(wallet) / price), math.floor(f[8] / 100),
        snapshotPriced and (f[11] or 0) or math.huge, available or math.huge)
end

local REGIONS = { "us", "kr", "eu", "tw", "cn" }

-- The export prices one auction house. Returns why this character is not trading there, or nil when it is.
function NS.MarketMismatch()
    local data = NS.Data()
    if not data or not data.faction then return nil end
    local house = currentHouse()
    -- The neutral houses charge three times the cut and trade thinly: never traded, whatever the export names.
    if house == "Neutral" then return "the neutral auction house is not supported" end
    if house ~= "unknown" and house ~= data.faction then
        return "prices are for the " .. data.faction .. " auction house, not this one"
    end
    local region = GetCurrentRegion and REGIONS[GetCurrentRegion()]
    if region and data.region and region ~= data.region then
        return "prices are for the " .. data.region:upper() .. " region"
    end
    local rules, kinds = C_GameRules and C_GameRules.IsGameRuleActive, Enum and Enum.GameRule
    if rules and kinds and kinds.PvPRuleset and kinds.RPRuleset and data.ruleset and data.ruleset ~= "" then
        local pvp, rp = rules(kinds.PvPRuleset), rules(kinds.RPRuleset)
        local hardcore = kinds.HardcoreRuleset and rules(kinds.HardcoreRuleset)
        -- Same order as Auctionator's GetRegionalRulesetName. No export is labelled HC, so Hardcore never matches.
        local ruleset = pvp and rp and "RPPvP" or pvp and "PvP" or rp and "RP" or hardcore and "HC" or "PvE"
        if ruleset ~= data.ruleset then return "prices are for " .. data.ruleset .. " realms, this one is " .. ruleset end
    end
    return nil
end

function NS.FlipBookUpdated(id)
    if NS.CaptureBook then NS.CaptureBook(id) end
    if id == searchedItem then bookReady = true end
end

function NS.FlipBrowseFailed()
    browseFailed, browseReady, bookReady = true, false, false
end

function NS.FlipBrowseUpdated()
    if not searchedItem then return false end
    browseReady, browseFailed, bookReady = true, false, false
    -- The browse answer has one summary price. The verdict needs the item's whole price ladder.
    if NS.RequestBook then NS.RequestBook(searchedItem) end
    return true
end

function NS.ClearFlipSearch()
    NS.ClearFlipPurchase()
    searchedItem, searchedName, browseReady, bookReady, browseFailed = nil, nil, false, false, false
end

function NS.FlipBrowseStarted(query)
    if searchedItem and query and query.searchString ~= searchedName then
        NS.ClearFlipSearch()
        return true
    end
    return false
end

local GREEN, RED, AMBER, GREY = "|cff65db88", "|cffff6666", "|cffffc952", "|cff999999"

-- The game sends the full price ladder of a commodity after a search. It is kept for five minutes and
-- only for the auction house it came from.
local BOOK_FRESH_SECONDS, BOOK_MAX_TIERS = 300, 2000
local books = {}

-- A request waits this long for its answer before the same question may be sent again.
local REQUEST_RETRY_SECONDS, EMPTY_ANSWER_SECONDS = 4, 30
local pending, emptyAnswers = {}, {}

local function ahReady()
    local ah = C_AuctionHouse
    return not ah.IsThrottledMessageSystemReady or ah.IsThrottledMessageSystemReady()
end

-- Asks for the next page of a ladder. A busy auction house leaves it to a later try.
local function requestMore(id)
    local ah = C_AuctionHouse
    if not ah.RequestMoreCommoditySearchResults or not ahReady() then return false end
    ah.RequestMoreCommoditySearchResults(id)
    pending[id] = GetTime()
    return true
end

function NS.CaptureBook(id)
    local ah = C_AuctionHouse
    if not id or not ah.GetNumCommoditySearchResults or not ah.GetCommoditySearchResultInfo then return end
    pending[id] = nil
    local reported = ah.GetNumCommoditySearchResults(id) or 0
    local tiers = {}
    for i = 1, math.min(reported, BOOK_MAX_TIERS) do
        local tier = ah.GetCommoditySearchResultInfo(id, i)
        if not tier or not tier.unitPrice or not tier.quantity then break end
        -- Own auctions are not competition.
        tiers[#tiers + 1] = { tier.unitPrice, math.max(tier.quantity - (tier.numOwnerItems or 0), 0) }
    end
    if #tiers == 0 then
        -- Results that are reported but not readable yet are no answer at all.
        if reported > 0 then return end
        -- An update can fire before the client holds the answer, and it is not certain that the game tells
        -- that apart from an empty market. An answered search, or a second empty answer within half a
        -- minute, settles it. An older count belongs to an earlier question.
        local answered = not ah.HasSearchResults or not ah.MakeItemKey or ah.HasSearchResults(ah.MakeItemKey(id))
        local seen = emptyAnswers[id]
        local recent = seen and GetTime() - seen.t >= 0 and GetTime() - seen.t <= EMPTY_ANSWER_SECONDS
        emptyAnswers[id] = { n = (recent and seen.n or 0) + 1, t = GetTime() }
        if not answered and emptyAnswers[id].n < 2 then return end
        -- A settled empty market is a whole answer: there are no further pages to ask for.
        emptyAnswers[id] = nil
        books[id] = { t = GetTime(), house = currentHouse(), tiers = tiers, whole = true, capped = false }
        return
    end
    emptyAnswers[id] = nil
    -- The game sends the ladder in pages. Until the last one is in, counts above the loaded prices are unknown.
    local whole = (not ah.HasFullCommoditySearchResults or ah.HasFullCommoditySearchResults(id)) and #tiers == reported
    local capped = #tiers >= BOOK_MAX_TIERS
    books[id] = { t = GetTime(), house = currentHouse(), tiers = tiers, whole = whole and true or false, capped = capped }
    if not whole and not capped then requestMore(id) end
end

local function freshBook(id)
    local book = books[id]
    local age = book and GetTime() - book.t
    if age and age >= 0 and age <= BOOK_FRESH_SECONDS and book.house == currentHouse() then return book end
end

-- A fresh ladder with at least one listing.
local function liveBook(id)
    local book = freshBook(id)
    return book and book.tiers[1] and book or nil
end

-- The auction house answered and nothing is listed, which is different from no answer yet.
local function nothingListed(id)
    local book = freshBook(id)
    return book ~= nil and book.whole and book.tiers[1] == nil
end

-- Whether every listing below a price is loaded, so that a count of them is exact.
local function knowsBelow(book, price)
    return book.whole or book.tiers[#book.tiers][1] >= price
end

-- Units other sellers list below a price. They sell before a listing at that price does.
local function unitsBelow(book, price)
    local units = 0
    for _, tier in ipairs(book.tiers) do
        if tier[1] < price then units = units + tier[2] end
    end
    return units
end

-- Asks the game for a commodity's price ladder. The answer arrives as an event a moment later.
-- Returns true while an answer is on its way. `force` drops a remembered ladder first.
function NS.RequestBook(id, force)
    local ah = C_AuctionHouse
    if not ahOpen() or not ah.SendSearchQuery or not ah.MakeItemKey then return false end
    if force then books[id], pending[id], emptyAnswers[id] = nil, nil, nil end
    local waited = pending[id] and GetTime() - pending[id]
    if waited and waited >= 0 and waited < REQUEST_RETRY_SECONDS then return true end
    local book = freshBook(id)
    if book then
        -- A ladder with pages missing asks for the next page. A whole one needs nothing.
        return not book.whole and not book.capped and requestMore(id) or false
    end
    if not ahReady() then return false end
    ah.SendSearchQuery(ah.MakeItemKey(id), { { sortOrder = 0, reverseSort = false } }, false)
    pending[id] = GetTime()
    return true
end

function NS.ForgetRequests()
    pending, emptyAnswers = {}, {}
end

-- The bank can only be read while its window is open, so its goods are remembered per character.
local bankOpen = false

local function scanBank()
    if not AHGoldDB or not Enum or not Enum.BagIndex then return end
    local items, slots = {}, 0
    for tab = 1, 9 do
        local bag = Enum.BagIndex["CharacterBankTab_" .. tab]
        for slot = 1, bag and C_Container.GetContainerNumSlots(bag) or 0 do
            slots = slots + 1
            local info = C_Container.GetContainerItemInfo(bag, slot)
            if info and info.itemID and not info.isBound then
                items[info.itemID] = (items[info.itemID] or 0) + (info.stackCount or 1)
            end
        end
    end
    -- Right after the window opens the tabs can still report no slots. The last good record is kept then.
    if slots == 0 then return end
    AHGoldDB.bank = AHGoldDB.bank or {}
    AHGoldDB.bank[UnitGUID("player")] = { t = time(), items = items }
end

NS.On("BANKFRAME_OPENED", function()
    bankOpen = true
    scanBank()
    if NS.RefreshSell then NS.RefreshSell() end
end)
NS.On("BANKFRAME_CLOSED", function() bankOpen = false end)
-- Forever can report no slots when the window opens and fill the tabs with this event.
NS.On("PLAYERBANKSLOTS_CHANGED", function()
    if bankOpen then
        scanBank()
        if NS.RefreshSell then NS.RefreshSell() end
    end
end)

function NS.BankChanged()
    if bankOpen then scanBank() end
end

-- The price to sell at right now: the live ladder first, then a fresh scan. The hourly snapshot is too
-- old to post from, so it only fills the display.
local function sellPrice(id, snapshot)
    local book = liveBook(id)
    if book then return book.tiers[1][1], "live", book end
    if scanMinutes() and scanSeen[id] then return scanSeen[id], "scan" end
    return snapshot, "snapshot"
end

-- The price level to post at, and the units listed below it. A listing so small that normal sales clear
-- it within a quarter of an hour is not worth matching: the post goes to the first level with real stock.
-- It never climbs more than a quarter above the lowest listing, so a thin ladder cannot inflate the price.
local QUARTER_HOURS_PER_DAY, MAX_CLIMB = 96, 1.25

local function postLevel(book, soldPerDay)
    local allowance = math.floor((soldPerDay or 0) / QUARTER_HOURS_PER_DAY)
    local lowest = book.tiers[1][1]
    local price, ahead, below = lowest, 0, 0
    -- With pages of the ladder still arriving, the level is only settled once a loaded step ends the walk.
    local settled = book.whole
    for _, tier in ipairs(book.tiers) do
        if below > allowance or tier[1] > lowest * MAX_CLIMB then
            settled = true
            break
        end
        price, ahead = tier[1], below
        below = below + tier[2]
    end
    -- Later pages only add dearer steps. Once the loaded stock exceeds the allowance, none of them can be chosen.
    return price, ahead, settled or book.capped or below > allowance
end

-- The cheapest step that holds stock of other sellers. Own auctions cannot be bought.
local function firstBuyable(book)
    for _, tier in ipairs(book.tiers) do
        if tier[2] > 0 then return tier[1], tier[2] end
    end
end

function NS.Tabs.Sell()
    local rows, total, banked = {}, 0, 0
    local data = NS.Data()
    local levels = {}
    for _, f in ipairs(data and data.flips or {}) do levels[f[1]] = f end
    local record = AHGoldDB and AHGoldDB.bank and AHGoldDB.bank[UnitGUID("player")]
    local goods, order = {}, {}
    for _, entry in ipairs(bagItems()) do
        goods[entry.id] = { entry = entry, bags = entry.count, bank = 0 }
        order[#order + 1] = entry.id
    end
    for id, count in pairs(record and record.items or {}) do
        if not goods[id] then
            goods[id] = { bags = 0, bank = 0 }
            order[#order + 1] = id
        end
        goods[id].bank = count
    end
    for _, id in ipairs(order) do
        local good, p = goods[id], NS.Price(id)
        if p and p[P.COMMODITY] == 1 then
            local entry, f = good.entry, levels[id]
            local lowest, source, book = sellPrice(id, p[P.LOW])
            -- With a live ladder the post price can sit above a few cheap units. Otherwise it is the lowest known.
            local price, ahead = lowest, nil
            if book then price, ahead = postLevel(book, p[P.SOLD]) end
            local count = good.bags + good.bank
            local getName = C_Item and C_Item.GetItemNameByID
            local name = entry and entry.link or (f and f[2]) or (getName and getName(id)) or ("item " .. id)
            local where = good.bags == 0 and ("  " .. GREY .. "in bank|r") or ""
            local row = { itemID = id, key = id, title = name, sort = price * count,
                left = string.format("%s x%d", name, count),
                onSelect = function() NS.RequestBook(id) end }
            -- A price the Flip rule would buy at is a price not to sell at.
            local empty = nothingListed(id)
            local hold = f and not empty and lowest <= f[5]
            if empty then
                row.verdict = AMBER .. "NO LISTINGS|r  set its price by hand"
                row.right = AMBER .. "nobody is selling it|r" .. where
                row.note = "The auction house has none on sale, so there is no price to match. Use the game's own Sell tab."
            elseif p[P.VENDOR] >= price * NS.CUT then
                row.sort = p[P.VENDOR] * count
                row.verdict = GREY .. "VENDOR|r  worth more at a vendor"
                row.right = "vendor it: " .. NS.Money(p[P.VENDOR] * count) .. where
            else
                if hold then
                    local under = math.floor((1 - lowest / f[7]) * 100 + 0.5)
                    row.hold, row.holdLive = true, source == "live"
                    row.verdict = AMBER .. "HOLD|r  " .. under .. "% under its normal price"
                    row.right = AMBER .. "hold|r  " .. NS.Money(lowest) .. ", normal " .. NS.Money(f[7]) .. where
                    row.note = "The price is in a dip that the Flip tab would buy. Wait, or Post anyway."
                else
                    row.verdict = GREEN .. "SELL|r  " .. NS.Money(price) .. " each"
                    row.right = NS.Money(price) .. " each = " .. NS.Money(price * count) .. where
                end
                if good.bags > 0 then
                    row.actionText = "Post"
                    row.action = function(batch)
                        -- Post needs the live price ladder of the last minutes. Without one, the first click only
                        -- fetches it. A scan price is shown but never posted: it has no ladder behind it.
                        if nothingListed(id) then
                            -- Not a stop: Post next goes on to the next good.
                            return postFailed("nobody is selling " .. name .. ": set its price by hand in the Sell tab of the auction house")
                        end
                        local ladder = liveBook(id)
                        if not ladder then
                            -- Say what is really in the way before asking for prices.
                            if not ahOpen() then return postFailed("open the auction house first", true) end
                            local wrongMarket = NS.MarketMismatch()
                            if wrongMarket then return postFailed("not posting: " .. wrongMarket, true) end
                            if NS.RequestBook(id) then
                                return postFailed("checking the live price of " .. name .. ", click Post again", true)
                            end
                            return postFailed("the auction house is busy, click again in a moment", true)
                        end
                        -- The row was drawn from an earlier price. The rules are checked again on the price used now.
                        local unit, _, settled = postLevel(ladder, p[P.SOLD])
                        if not settled then
                            NS.RequestBook(id) -- asks for the next page again in case the first request was dropped
                            return postFailed("the prices of " .. name .. " are still arriving, click Post again", true)
                        end
                        if p[P.VENDOR] >= unit * NS.CUT then
                            return postFailed(name .. " is worth more at a vendor now")
                        end
                        if batch and f and ladder.tiers[1][1] <= f[5] then
                            return postFailed(name .. " dropped into a dip: held, use its own Post button to sell anyway")
                        end
                        return postCommodity(entry, unit)
                    end
                    total = total + price * good.bags * NS.CUT
                else
                    row.note = (row.note and row.note .. " " or "") .. "Take it out of the bank to post it."
                end
                banked = banked + price * good.bank * NS.CUT
            end
            row.cells = {
                { "Lowest now", empty and "none on sale" or (NS.Money(lowest) .. "  " .. GREY .. source .. "|r") },
                { "In bags", good.bags },
                { "Post at", empty and "set by hand" or (book and NS.Money(price) or "select to check") },
                { "In bank", record and good.bank or "?" },
                { "Cheaper units ahead", empty and 0 or ahead or "select to check" },
                { "All of it", empty and "?" or NS.Money(price * count) },
                { "Normal price", f and NS.Money(f[7]) or "?" }, { "Sold per day", p[P.SOLD] },
            }
            rows[#rows + 1] = row
        end
    end
    table.sort(rows, function(a, b)
        if a.sort ~= b.sort then return a.sort > b.sort end
        return a.itemID < b.itemID
    end)
    local scanAge = scanMinutes()
    local header = string.format("Bags %s after cut.", NS.Money(total))
    if record then header = string.format("Bags %s, bank %s after cut.", NS.Money(total), NS.Money(banked)) end
    header = header .. (scanAge and string.format(" Scan %d min old.", scanAge)
        or " Select a good for its live price, or scan.")
    if not record then header = header .. " Open your bank once to list its goods here." end
    if not ahOpen() then header = header .. " Open the auction house to post." end
    local mismatch = NS.MarketMismatch()
    if mismatch then header = "|cffff4040Do not post from here: " .. mismatch .. ".|r " .. header end
    return rows, header
end

local function searchFlip(itemID, fallbackName, target, forecast, stamp)
    local ah = AuctionHouseFrame
    if not ahOpen() then return NS.Print("open the auction house to search") end
    if ah.BuyDialog and ah.BuyDialog:IsShown() then return NS.Print("finish or cancel the current purchase first") end
    if not (ah.SetDisplayMode and AuctionHouseFrameDisplayMode and ah.SetSearchText
            and ah.SearchBar and ah.SearchBar.StartSearch) then
        return NS.Print("Search the Buy tab for " .. fallbackName)
    end
    local getName = C_Item and C_Item.GetItemNameByID
    local name = (getName and getName(itemID)) or fallbackName
    NS.SelectFlipPurchase(itemID, name, target, forecast, stamp)
    searchedItem, searchedName, browseReady, bookReady, browseFailed = itemID, name, false, false, false
    -- A ladder remembered from minutes ago must not answer a new Search.
    books[itemID], pending[itemID], emptyAnswers[itemID] = nil, nil, nil
    ah:SetDisplayMode(AuctionHouseFrameDisplayMode.Buy)
    local categories = ah.GetCategoriesList and ah:GetCategoriesList()
    if categories and categories.SetSelectedCategory then categories:SetSelectedCategory(nil) end
    local filters = ah.SearchBar.FilterButton
    if filters and filters.Reset then filters:Reset() end
    ah:SetSearchText(name)
    NS.RefreshFlip()
    ah.SearchBar:StartSearch()
end

function NS.Tabs.Flip()
    local data, rows = NS.Data(), {}
    if not data or not data.flips then return rows, "Export updated flip data, then /reload." end
    local mismatch = NS.MarketMismatch()
    if mismatch then return rows, "No flips here: " .. mismatch .. "." end
    local age, scanAge = NS.DataAgeMinutes(), scanMinutes()
    if not age or age > 1440 then return rows, "Price levels are over a day old. Refresh auction data, then /reload." end
    if age > 90 and not scanAge then
        return rows, "Prices are stale. Click Auctionator Scan for live prices, or refresh auction data and /reload."
    end
    local wallet = GetMoney and NS.Safe(GetMoney()) or 0
    local liveAsk, liveHeader, available
    local ah = AuctionHouseFrame
    local box = ah and ah.SearchBar and ah.SearchBar.SearchBox
    if searchedItem and box and box.GetSearchString and box:GetSearchString() ~= searchedName then
        NS.ClearFlipSearch()
    end
    local searchedBook = searchedItem and ahOpen() and liveBook(searchedItem) or nil
    if searchedBook then
        liveAsk, available = firstBuyable(searchedBook)
    elseif searchedItem and browseReady and ahOpen() and not nothingListed(searchedItem)
            and C_AuctionHouse.GetBrowseResults then
        -- No ladder yet: ask again in case the first request met a busy auction house.
        NS.RequestBook(searchedItem)
        for _, result in ipairs(C_AuctionHouse.GetBrowseResults() or {}) do
            if result.itemKey and result.itemKey.itemID == searchedItem and result.totalQuantity ~= 0
                    and result.minPrice and result.minPrice > 0 then
                if not liveAsk or result.minPrice < liveAsk then
                    liveAsk, available = result.minPrice, result.totalQuantity
                end
            end
        end
    end
    for _, f in ipairs(data.flips) do
        local id, name, ask, low, ceiling, target, median, volume, hits, samples = unpack(f)
        -- With a fresh scan only what that scan saw counts. The snapshot is the fallback when there is none.
        local scanned = scanAge and scanSeen[id] or nil
        local price = scanned
        if not scanAge and age <= 90 then price = ask end
        -- The export covers every liquid good. Only goods priced at or below their ceiling earn a row.
        if searchedItem == id or (price and price <= ceiling) then
        price = price or ask
        local discount = math.floor((1 - price / median) * 100 + 0.5)
        local label = string.format("%s  |cffaaaaaa%d%% off (%s)|r", name, discount, scanned and "scan" or "snapshot")
        local range = low == ceiling and ("Max " .. NS.Money(ceiling))
            or ("Buy " .. NS.Money(low) .. " – " .. NS.Money(ceiling))
        local quote, orderQty, orderVerdict
        if searchedItem == id and not browseFailed then quote, orderQty, orderVerdict = NS.FlipQuote(id) end
        local quotedAsk = quote and orderQty and orderQty > 0 and quote / orderQty
        local isLive = searchedItem == id and (quotedAsk or liveAsk) ~= nil
        -- A scan-priced plan never exceeds the units that scan saw on sale.
        local stock = scanned and scanUnits[id] or nil
        if isLive then stock = available end
        local effective = isLive and (quotedAsk or liveAsk) or price
        -- The row ranks by the same price, quantity and verdict its table shows.
        local buyable = planQuantity(f, effective, wallet, not (isLive or scanned), stock)
        if orderVerdict and orderVerdict ~= "BUY" then buyable = 0 end
        -- A quoted order replaces the estimate with what the game will really charge.
        local quantity, spend = buyable, buyable * effective
        if quote and orderQty and orderQty > 0 then quantity, spend = orderQty, quote end
        local profit = math.floor(quantity * target * NS.CUT) - spend
        local source = isLive and "live" or (scanned and "scan" or "snapshot")
        -- Stock listed below the resale target sells first. Measured in days of normal sales, it says how
        -- long the resale will wait. The live ladder is exact, a scan only knows the total on sale.
        local book = searchedItem == id and liveBook(id) or nil
        local ahead = book and math.max(unitsBelow(book, target) - quantity, 0) or nil
        local waitDays = ahead and ahead / math.max(volume, 1) or nil
        -- With part of the ladder still loading the count is a lower bound: enough to say slow, not to say quick.
        local counted = book ~= nil and knowsBelow(book, target)
        local slow = waitDays ~= nil and waitDays > 2
        local verdictLine = AMBER .. "CANDIDATE|r  search to confirm"
        if searchedItem == id then
            if quotedAsk or liveAsk then
                local price = quotedAsk or liveAsk
                local verdict = price <= ceiling and "|cff65db88BUY|r" or "|cffff6666DON’T BUY|r"
                if quotedAsk and orderVerdict then
                    verdict = (orderVerdict == "BUY" and "|cff65db88" or "|cffff9966") .. orderVerdict .. "|r"
                end
                local good = price <= ceiling and not (quotedAsk and orderVerdict and orderVerdict ~= "BUY")
                if good and slow then verdict = AMBER .. "SLOW|r" end
                range = (quotedAsk and "Quoted avg " or "Live ") .. NS.Money(price) .. " / max " .. NS.Money(ceiling)
                label = verdict .. "  " .. name
                if price > ceiling then
                    verdictLine = verdict .. "  " .. NS.Money(price) .. " is above " .. NS.Money(ceiling)
                elseif not good then
                    -- The average is fine, so say what really stopped it.
                    verdictLine = verdict .. (orderVerdict == "CHECK TIERS" and "  the price steps of this order could not be checked"
                        or ("  part of this order costs more than " .. NS.Money(ceiling) .. " each"))
                elseif not counted and not slow then
                    -- A summary price alone says nothing about the stock below the resale target.
                    verdict = GREY .. (book and "LOADING|r" or "CHECKING|r")
                    label = verdict .. "  " .. name
                    verdictLine = verdict .. (book and "  the price ladder is still arriving"
                        or "  counting the cheaper stock, or click the item in the auction list")
                elseif slow then
                    verdictLine = verdict .. string.format("  %d cheaper units ahead, about %.1f days of sales", ahead, waitDays)
                else
                    verdictLine = verdict .. "  " .. quantity .. " for " .. NS.Money(spend)
                end
                liveHeader = label .. "   " .. range .. " each"
            elseif browseFailed then
                liveHeader = name .. "   Search failed. Click Search to retry."
                verdictLine = AMBER .. "Search failed.|r  Click Search to retry."
            elseif bookReady or browseReady then
                liveHeader = name .. "   No matching live price in the current results."
                verdictLine = AMBER .. "No live listing found.|r"
            else
                liveHeader = name .. "   Checking live price…"
                verdictLine = GREY .. "Checking live price…|r"
            end
        else
            range = NS.Money(price) .. " → " .. NS.Money(target) .. "   "
                .. (quantity > 0 and (GREEN .. "+" .. NS.Money(profit) .. "|r for " .. quantity)
                    or (GREY .. "too dear for your gold|r"))
        end
        -- One warning, and only when history says a dip like this one stayed low for a day.
        local note = "Profit assumes every unit sells at the target, after the 5% cut."
        -- The outlook was built for the snapshot price, so it is judged against that price and says so.
        if NS.ValidForecast(f, 16, 21) and f[18] < ask then
            local warning = string.format("At the snapshot price of %s, similar dips were still near %s a day later (%d cases).",
                NS.Money(ask), NS.Money(f[18]), f[16])
            note = AMBER .. warning:gsub("|r", "|r" .. AMBER) .. "|r " .. note
        end
        local queue = "search to see"
        if ahead then
            queue = string.format(counted and "%d units, %.1f days" or "over %d units, %.1f days", ahead, waitDays)
            if slow then queue = AMBER .. queue .. "|r" end
        elseif scanned and scanUnits[id] then
            queue = GREY .. "search to see, " .. scanUnits[id] .. " on sale|r"
        end
        rows[#rows + 1] = {
            -- A resale that waits behind days of cheaper stock ranks well below a quick one.
            sort = buyable * (target * NS.CUT - effective) * (slow and 0.25 or 1),
            itemID = id, key = id, title = name, history = data.flipHistoryVersion == 2 and (data.flipHistory or {})[id], forecast = f,
            left = label,
            right = range,
            verdict = verdictLine,
            cells = {
                { "Price now", NS.Money(effective) .. "  " .. GREY .. source .. "|r" }, { "Quantity", quantity },
                { "Buy up to", NS.Money(ceiling) }, { "Cost", NS.Money(spend) },
                { "Sell at", NS.Money(target) }, { "Profit", (profit < 0 and RED or GREEN .. "+") .. NS.Money(profit) .. "|r" },
                { "Cheaper stock ahead", queue }, { "Sold per day", volume },
            },
            note = note,
            actionText = "Search",
            action = function() searchFlip(id, name, target, f, data.t) end,
        }
        end
    end
    -- Rank by the gold one position can make, so the best use of the wallet is on top.
    table.sort(rows, function(a, b)
        if a.sort ~= b.sort then return a.sort > b.sort end
        return a.itemID < b.itemID
    end)
    if liveHeader then return rows, liveHeader end
    local header = #rows > 0 and "Select an item, then Search for live auctions."
        or "Nothing is at or below its ceiling right now."
    if (data.flipMisses or 0) > 0 then header = header .. " Some histories unavailable." end
    local source = scanAge and string.format("Auctionator scan: %d min old.", scanAge)
        or string.format("Snapshot: %d min old. Scan for live prices.", age)
    return rows, string.format("%d of %d tracked goods at or below ceiling. %s  %s", #rows, #data.flips, header, source)
end

local function prepareResale(lot)
    if not ahOpen() then return NS.Print("open the auction house to list this lot") end
    -- A lot's target comes from the exported market, so it is only listed at that market's auction house.
    local mismatch = NS.MarketMismatch()
    if mismatch then return NS.Print("not listing here: " .. mismatch) end
    -- This holds without any export loaded: the lot itself remembers where it was bought.
    local house = currentHouse()
    if house == "unknown" or lot.house ~= house then
        return NS.Print("not listing here: this lot was bought at "
            .. (lot.house and ("the " .. lot.house .. " auction house") or "an auction house that was not recorded"))
    end
    local frame = AuctionHouseFrame.CommoditiesSellFrame
    if not (frame and frame.QuantityInput and frame.PriceInput and AuctionHouseFrame.SetPostItem) then
        return NS.Print("open the auction house Sell tab to list this lot")
    end
    for bag = 0, 5 do
        for slot = 1, C_Container.GetContainerNumSlots(bag) or 0 do
            local info = C_Container.GetContainerItemInfo(bag, slot)
            local location = info and info.itemID == lot.id and not info.isLocked and not info.isBound
                and ItemLocation:CreateFromBagAndSlot(bag, slot)
            if location and C_Item.DoesItemExist(location) and C_Item.GetItemID(location) == lot.id
                and C_AuctionHouse.IsSellItemValid(location, false)
                and C_AuctionHouse.GetItemCommodityStatus(location) == Enum.ItemCommodityStatus.Commodity then
                local quantity = math.min(NS.FlipUnlisted(lot) + NS.FlipEnded(lot), C_AuctionHouse.GetAvailablePostCount(location) or 0)
                if quantity < 1 then return NS.Print("no units available to list") end
                AuctionHouseFrame:SetPostItem(location)
                local chosen = frame:GetItem()
                if not frame:IsShown() or not chosen or not C_Item.DoesItemExist(chosen)
                    or C_Item.GetItemID(chosen) ~= lot.id then
                    return NS.Print("could not open the listing for " .. lot.name)
                end
                NS.HookFlipDraft(frame)
                if frame.ClearSearchResultPrice then frame:ClearSearchResultPrice() end
                local list = frame.GetCommoditiesSellList and frame:GetCommoditiesSellList()
                if list then list:SetSelectedEntry(nil) end
                frame.QuantityInput:SetQuantity(quantity)
                frame.PriceInput:SetAmount(lot.target)
                if frame.QuantityInput.InputBox then frame.QuantityInput.InputBox:SetCursorPosition(0) end
                if frame.UpdatePostState then frame:UpdatePostState() end
                NS.SetFlipSellLot(lot)
                return
            end
        end
    end
    NS.Print("collect your purchase from the mailbox and check your bags")
end

function NS.Tabs.Backlog()
    local rows, book = {}, NS.FlipLots()
    if #book == 0 then return rows, "Search in Flip Buy, then complete a purchase to record it here." end
    for i = #book, 1, -1 do
        local lot = book[i]
        local remaining, ended = NS.FlipUnlisted(lot), NS.FlipEnded(lot)
        local sold = lot.sold or 0
        local paid = lot.total and NS.Money(lot.total / lot.quantity) or "unknown"
        local verdict = GREY .. "LISTED|r  waiting for buyers"
        if ended > 0 then
            verdict = AMBER .. "ENDED|r  check your mail"
        elseif sold == lot.quantity then
            verdict = GREEN .. "SOLD|r"
        elseif remaining > 0 then
            verdict = GREEN .. "LIST " .. remaining .. "|r  at " .. NS.Money(lot.target)
        end
        local status = remaining == 0 and "Listed" or ("Target " .. NS.Money(lot.target))
        if sold == lot.quantity then status = "Sold" end
        if ended > 0 then status = "Ended • check mail" end
        local profit = lot.total and (math.floor(lot.quantity * lot.target * NS.CUT) - lot.total)
        -- With a live ladder the lot shows how much cheaper stock stands before its listing.
        local book = lot.target and liveBook(lot.id)
        local queue = "select to check"
        if book then
            queue = string.format(knowsBelow(book, lot.target) and "%d units, lowest %s" or "over %d units, lowest %s",
                unitsBelow(book, lot.target), NS.Money(book.tiers[1][1]))
        elseif nothingListed(lot.id) then
            queue = "0 units, none on sale"
        end
        rows[#rows + 1] = {
            key = lot, itemID = lot.id, title = lot.name, history = lot.historyVersion == 2 and lot.history, forecast = lot.forecast,
            left = string.format("%s x%d", lot.name, lot.quantity),
            right = "Paid " .. paid .. " ea  /  " .. status,
            onSelect = function() NS.RequestBook(lot.id) end,
            verdict = verdict,
            cells = {
                { "Bought", lot.quantity }, { "Paid", lot.total and NS.Money(lot.total) or "unknown" },
                { "Paid each", paid }, { "Sell at", NS.Money(lot.target) },
                { "Listed", (lot.quantity - remaining - sold - ended) .. (ended > 0 and (", " .. ended .. " ended") or "") },
                { "Sold", sold },
                { "Cheaper stock ahead", queue },
                { "Profit if all sell", profit and ((profit < 0 and RED or GREEN .. "+") .. NS.Money(profit) .. "|r") or "?" },
            },
            note = ended > 0 and "An auction ended while you were away. Mail had gold: /ahg sold, or /ahg sold 3 when only three units sold (counted at the listed price, oldest auction first). Mail had goods: Relist."
                or nil,
            actionText = ended > 0 and "Relist" or "List",
            action = (remaining + ended) > 0 and function() prepareResale(lot) end or nil,
        }
    end
    local realised, units, invested = 0, 0, 0
    for _, lot in ipairs(book) do
        local sold = lot.sold or 0
        if lot.total then
            local cost = lot.total / lot.quantity
            realised = realised + (lot.proceeds or sold * (lot.target or 0)) * NS.CUT - sold * cost
            units, invested = units + sold, invested + (lot.quantity - sold) * cost
        end
    end
    return rows, string.format("Sold %d units for %s profit after the cut. %s still invested. List opens a resale draft: check it, then post.",
        units, NS.Money(realised), NS.Money(invested))
end
