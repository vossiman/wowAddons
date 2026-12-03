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
    local age = NS.DataAgeMinutes()
    if age and age > 90 then
        return postFailed("price data is over 90 minutes old; /reload for the latest export", true)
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

function NS.Tabs.Sell()
    local rows, total = {}, 0
    for _, entry in ipairs(bagItems()) do
        local p = NS.Price(entry.id)
        if p and p[P.COMMODITY] == 1 then
            local post = math.ceil(p[P.POST] / 100) * 100
            local row = { itemID = entry.id, key = entry.id, left = string.format("%s x%d", entry.link or entry.id, entry.count), sort = post * entry.count }
            if p[P.VENDOR] >= post * NS.CUT then
                row.right = "vendor it: " .. NS.Money(p[P.VENDOR] * entry.count)
                row.sort = p[P.VENDOR] * entry.count
            else
                row.right = string.format("%s each = %s", NS.Money(post), NS.Money(post * entry.count))
                row.tip = string.format("Lowest now %s, %d sold per day.\nPosts your whole stack for 24 hours.",
                    NS.Money(p[P.LOW]), p[P.SOLD])
                row.action, row.actionText = function() return postCommodity(entry, post) end, "Post"
                total = total + post * entry.count * NS.CUT
            end
            rows[#rows + 1] = row
        end
    end
    table.sort(rows, function(a, b) return a.sort > b.sort end)
    local age = NS.DataAgeMinutes()
    local header = string.format("Bags %s after cut. Prices %s min old.", NS.Money(total), age or "?")
    if age and age > 90 then header = header .. " |cffff4040/reload for fresh prices.|r" end
    if not ahOpen() then header = header .. " Open the auction house to post." end
    local mismatch = NS.MarketMismatch()
    if mismatch then header = "|cffff4040Do not post from here: " .. mismatch .. ".|r " .. header end
    return rows, header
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
    if not scanStamp or GetTime() - scanStamp > SCAN_FRESH_SECONDS or scanHouse ~= currentHouse() then return nil end
    return math.floor((GetTime() - scanStamp) / 60)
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
    if id == searchedItem then bookReady = true end
end

function NS.FlipBrowseFailed()
    browseFailed, browseReady, bookReady = true, false, false
end

function NS.FlipBrowseUpdated()
    if not searchedItem then return false end
    browseReady, browseFailed, bookReady = true, false, false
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
    ah:SetDisplayMode(AuctionHouseFrameDisplayMode.Buy)
    local categories = ah.GetCategoriesList and ah:GetCategoriesList()
    if categories and categories.SetSelectedCategory then categories:SetSelectedCategory(nil) end
    local filters = ah.SearchBar.FilterButton
    if filters and filters.Reset then filters:Reset() end
    ah:SetSearchText(name)
    NS.RefreshFlip()
    ah.SearchBar:StartSearch()
end

local function forecastLine(f, first, horizon, quantity, spend)
    local n, low, middle, high = f[first] or 0, f[first+1], f[first+2], f[first+3]
    if f[horizon == 6 and 20 or 21] == 1 then
        return string.format("+%dh: no supported forecast for this entry price", horizon)
    end
    if not NS.ValidForecast(f, first, horizon == 6 and 20 or 21) then
        return string.format("+%dh: insufficient history (%d comparable days)", horizon, n)
    end
    local text = string.format("+%dh: %s each (%s – %s, %d similar days)", horizon,
        NS.Money(middle), NS.Money(low), NS.Money(high), n)
    if quantity > 0 and spend then
        text = text .. "   Profit if sold: " .. NS.Money(math.floor(quantity * middle * NS.CUT) - spend)
    end
    return text
end

local function flipPlan(f, price, live, available, quotedTotal, quotedQty, scanned)
    if not f[19] then return "Refresh the export for wallet sizing and forecasts." end
    local wallet = GetMoney and NS.Safe(GetMoney())
    if not wallet then return "Wallet unavailable." end
    -- Size one position conservatively; the browse total spans multiple price tiers.
    local quantity = planQuantity(f, price, wallet, not (live or scanned), available)
    local spend = quantity * price
    local description = live and "Est. at lowest ask: up to"
        or (scanned and "Scan estimate: up to" or "Snapshot estimate: up to")
    if quotedTotal and quotedQty and quotedQty > 0 then
        quantity, spend = quotedQty, quotedTotal
        description = "Quoted order:"
    end
    return string.format("Wallet %s   •   %s %d units   •   Spend %s   •   Left %s",
        NS.Money(wallet), description, quantity, NS.Money(spend), NS.Money(wallet - spend))
        .. "\nAt resale target (if all sell): " .. NS.Money(math.floor(quantity * f[6] * NS.CUT) - spend) .. " profit before deposits"
        .. "\nSnapshot outlook " .. forecastLine(f, 12, 6, quantity, spend)
        .. "\n" .. forecastLine(f, 16, 24, quantity, spend)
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
    local liveAsk, liveHeader, livePlan, available
    local ah = AuctionHouseFrame
    local box = ah and ah.SearchBar and ah.SearchBar.SearchBox
    if searchedItem and box and box.GetSearchString and box:GetSearchString() ~= searchedName then
        NS.ClearFlipSearch()
    end
    if searchedItem and bookReady and ahOpen() and C_AuctionHouse.GetCommoditySearchResultInfo then
        local first = C_AuctionHouse.GetCommoditySearchResultInfo(searchedItem, 1)
        if first and first.unitPrice and first.unitPrice > 0 and first.quantity and first.quantity > 0 then
            liveAsk, available = first.unitPrice, first.quantity
        end
    elseif searchedItem and browseReady and ahOpen() and C_AuctionHouse.GetBrowseResults then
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
        local plan = flipPlan(f, effective, isLive, stock, quote, orderQty, scanned ~= nil)
        -- The row ranks by the same price, quantity and verdict its plan shows.
        local buyable = planQuantity(f, effective, wallet, not (isLive or scanned), stock)
        if orderVerdict and orderVerdict ~= "BUY" then buyable = 0 end
        if searchedItem == id then
            if quotedAsk or liveAsk then
                local price = quotedAsk or liveAsk
                local verdict = price <= ceiling and "|cff65db88BUY|r" or "|cffff6666DON’T BUY|r"
                if quotedAsk and orderVerdict then
                    verdict = (orderVerdict == "BUY" and "|cff65db88" or "|cffff9966") .. orderVerdict .. "|r"
                end
                label = verdict .. "  " .. name
                range = (quotedAsk and "Quoted avg " or "Live ") .. NS.Money(price) .. " / max " .. NS.Money(ceiling)
                liveHeader = label .. "   " .. range .. " each"
                livePlan = plan
            elseif browseFailed then
                liveHeader = name .. "   Search failed. Click Search to retry."
            elseif bookReady or browseReady then
                liveHeader = name .. "   No matching live price in the current results."
            else
                liveHeader = name .. "   Checking live price…"
            end
        end
        rows[#rows + 1] = {
            sort = buyable * (target * NS.CUT - effective),
            itemID = id, key = id, title = name, history = data.flipHistoryVersion == 2 and (data.flipHistory or {})[id], forecast = f,
            detailStatus = searchedItem == id and liveHeader or range,
            left = label,
            right = range,
            actionText = "Search",
            action = function() searchFlip(id, name, target, f, data.t) end,
            tip = (scanned and string.format("Auctionator scan: %s each, %d min ago\n", NS.Money(scanned), scanAge) or "")
                .. string.format("|cffffd270Market prices|r\nSnapshot ask: %s each\nBuy range: %s – %s (cheaper is fine)\nResale target: %s each\nMargin at ceiling after AH cut: %s each, before deposits\n7-day median ask: %s (%d hourly samples)\n%d units traded in 24h; ask at target or higher with sales in %d sampled hours.",
                NS.Money(ask), NS.Money(low), NS.Money(ceiling), NS.Money(target),
                NS.Money(target * NS.CUT - ceiling), NS.Money(median), samples, volume, hits) .. "\n\n|cffffd270Trade plan|r\n" .. plan
                .. "\nFrom snapshot time; range = middle 50%. Limits: a quarter of your gold under 100g (a tenth above), 1% of daily volume and near-price depth. Assumes all units fill at this price and resell; excludes lost deposits.",
        }
        end
    end
    -- Rank by the gold one position can make, so the best use of the wallet is on top.
    table.sort(rows, function(a, b)
        if a.sort ~= b.sort then return a.sort > b.sort end
        return a.itemID < b.itemID
    end)
    if liveHeader then return rows, liveHeader, livePlan end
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
        local paid = lot.total and NS.Money(lot.total / lot.quantity) or "unknown"
        local outlook = ""
        if lot.forecast and lot.forecast[19] and lot.forecastTime then
            outlook = "\nOriginal outlook from " .. date("%m/%d %H:%M", lot.forecastTime)
                .. "\n" .. forecastLine(lot.forecast, 12, 6, lot.quantity, lot.total)
                .. "\n" .. forecastLine(lot.forecast, 16, 24, lot.quantity, lot.total)
        end
        local status = remaining == 0 and "Listed" or ("Target " .. NS.Money(lot.target))
        if (lot.sold or 0) == lot.quantity then status = "Sold" end
        if ended > 0 then status = "Ended • check mail" end
        rows[#rows + 1] = {
            key = lot, itemID = lot.id, title = lot.name, history = lot.historyVersion == 2 and lot.history, forecast = lot.forecast,
            left = string.format("%s x%d", lot.name, lot.quantity),
            right = "Paid " .. paid .. " ea  /  " .. status,
            tip = string.format("Bought: %s\n%d units for %s total (average %s each)\nSold: %d   /   Listed or awaiting outcome: %d\nResale target: %s each",
                date("%Y-%m-%d %H:%M", lot.bought), lot.quantity,
                lot.total and NS.Money(lot.total) or "unknown", paid, lot.sold or 0, lot.quantity - remaining - (lot.sold or 0), NS.Money(lot.target))
                .. (lot.total and ("\nProfit if all sell at target after AH cut, before deposits: "
                    .. NS.Money(math.floor(lot.quantity * lot.target * NS.CUT) - lot.total)) or "") .. outlook
                .. (ended > 0 and "\n\n|cffffd270An auction ended while you were away.|r If the mail held gold, select this lot and type /ahg sold, or /ahg sold 3 when only three units sold. They count at the listed price, oldest auction first. Use Relist for goods that came back."
                    or ""),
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
