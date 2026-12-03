local _, NS = ...

-- Keep purchase lots separate, including multiple fills at different prices.
local selected, buying, confirmed, sellLot, submission
local function lots()
    local player = UnitGUID("player")
    if not player or not AHGoldDB then return nil end
    AHGoldDB.flipBooks = AHGoldDB.flipBooks or {}
    AHGoldDB.flipBooks[player] = AHGoldDB.flipBooks[player] or {}
    return AHGoldDB.flipBooks[player]
end

local function refresh()
    if NS.RefreshFlip then NS.RefreshFlip() end
end

function NS.SelectFlipPurchase(id, name, target, forecast, stamp)
    buying = nil
    local outlook
    if forecast and forecast[19] then
        outlook = {}
        for i = 12, 21 do outlook[i] = forecast[i] end
    end
    local data = NS.Data()
    selected = { history = data and data.flipHistoryVersion == 2 and data.flipHistory and data.flipHistory[id], id = id, name = name, target = target, ceiling = forecast and forecast[5],
                 forecast = outlook, forecastTime = outlook and stamp }
end

function NS.FlipLots()
    return lots() or {}
end

function NS.FlipUnlisted(lot)
    local quantity = lot.quantity - (lot.sold or 0)
    for _, listing in pairs(lot.listings or {}) do quantity = quantity - listing.quantity end
    return math.max(quantity, 0)
end

function NS.FlipEnded(lot)
    local quantity = 0
    for _, listing in pairs(lot.listings or {}) do
        if listing.ended then quantity = quantity + listing.quantity end
    end
    return quantity
end

function NS.FlipQuote(id)
    if buying and buying.id == id then return buying.total, buying.quantity, buying.tierVerdict end
end

function NS.ClearFlipPurchase()
    selected, buying = nil, nil
end

function NS.SetFlipSellLot(lot)
    sellLot, submission = lot, nil
end

local hookedFrame
function NS.HookFlipDraft(frame)
    if hookedFrame == frame then return end
    hookedFrame = frame
    if frame.SetItem then
        hooksecurefunc(frame, "SetItem", function() sellLot = nil end)
    end
    if frame.UpdatePriceSelection then
        hooksecurefunc(frame, "UpdatePriceSelection", function(self)
            if sellLot and self:GetDefaultPrice() == sellLot.target and self:GetUnitPrice() ~= sellLot.target
                and self:GetSearchResultPrice() == self:GetUnitPrice() then
                self:GetCommoditiesSellList():SetSelectedEntry(nil)
                self:ClearSearchResultPrice()
                self.PriceInput:SetAmount(sellLot.target)
                self:UpdatePostState()
            end
        end)
    end
end

local function hook(name, fn)
    if C_AuctionHouse and C_AuctionHouse[name] then hooksecurefunc(C_AuctionHouse, name, fn) end
end

-- A new browse supersedes any unconfirmed order quote.
hook("SendBrowseQuery", function(query)
    local hadQuote = buying ~= nil
    buying = nil
    if NS.FlipBrowseStarted and NS.FlipBrowseStarted(query) or hadQuote then refresh() end
end)

hook("StartCommoditiesPurchase", function(id, quantity)
    buying = nil
    if selected and selected.id == id and quantity and quantity > 0 then
        buying = { historyVersion = 2, history = selected.history, id = id, name = selected.name, target = selected.target, quantity = quantity,
                   ceiling = selected.ceiling, forecast = selected.forecast, forecastTime = selected.forecastTime }
    end
end)
-- A server quote gives an order total. Check the marginal tier against the per-unit ceiling too.
local function quoteVerdict(order)
    if order.total > order.ceiling * order.quantity then return "DON’T BUY" end
    local ah = C_AuctionHouse
    if not ah.GetNumCommoditySearchResults or not ah.GetCommoditySearchResultInfo then return "CHECK TIERS" end
    local remaining, total, highest = order.quantity, 0, 0
    for i = 1, ah.GetNumCommoditySearchResults(order.id) do
        local tier = ah.GetCommoditySearchResultInfo(order.id, i)
        if not tier or not tier.unitPrice or not tier.quantity then break end
        local take = math.min(remaining, tier.quantity)
        if take > 0 then
            total, remaining = total + take * tier.unitPrice, remaining - take
            highest = math.max(highest, tier.unitPrice)
        end
        if remaining == 0 then
            if total ~= order.total then return "CHECK TIERS" end
            return highest <= order.ceiling and "BUY" or "DON’T BUY"
        end
    end
    return "CHECK TIERS"
end
NS.On("COMMODITY_PRICE_UPDATED", function(_, total)
    if buying then
        buying.total = total and total > 0 and total or nil
        local ceiling = buying.ceiling
        if buying.total and ceiling then
            local verdict = quoteVerdict(buying)
            buying.tierVerdict = verdict
            NS.Print(string.format("%s: %d x %s costs %s; maximum %s total.", verdict,
                buying.quantity, buying.name, NS.Money(buying.total), NS.Money(ceiling * buying.quantity)))
        end
        refresh()
    end
end)
hook("CancelCommoditiesPurchase", function() buying = nil; refresh() end)
NS.On("COMMODITY_PRICE_UNAVAILABLE", function() buying = nil; refresh() end)
hook("ConfirmCommoditiesPurchase", function(id, quantity)
    confirmed = nil
    if buying and buying.id == id and buying.quantity == quantity then confirmed = buying end
    buying = nil
    refresh()
end)
NS.On("COMMODITY_PURCHASE_FAILED", function() buying, confirmed = nil, nil; refresh() end)
local function finishPurchase(id, quantity)
    if not confirmed or confirmed.id ~= id or confirmed.quantity ~= quantity then return end
    local book = lots()
    if not book then return end
    confirmed.bought = time()
    confirmed.listings = {}
    -- The resale target belongs to this auction house, so the lot is only ever listed here.
    confirmed.house = NS.CurrentHouse and NS.CurrentHouse() or nil
    book[#book + 1] = confirmed
    NS.Print(string.format("Backlog: bought %d x %s for %s total.", quantity, confirmed.name,
        confirmed.total and NS.Money(confirmed.total) or "an unknown price"))
    confirmed = nil
    refresh()
end
NS.On("COMMODITY_PURCHASED", finishPurchase)
NS.On("COMMODITY_PURCHASE_SUCCEEDED", function()
    if confirmed then finishPurchase(confirmed.id, confirmed.quantity) end
end)

local function observePost(location, _, quantity, unitPrice)
    submission = nil
    if sellLot and location and C_Item.DoesItemExist(location) and C_Item.GetItemID(location) == sellLot.id then
        submission = { lot = sellLot, quantity = quantity, price = unitPrice }
    end
end
hook("PostCommodity", observePost)
hook("ConfirmPostCommodity", observePost)
local function clearSubmission() submission = nil end
hook("PostItem", clearSubmission)
hook("ConfirmPostItem", clearSubmission)
NS.On("AUCTION_HOUSE_POST_WARNING", clearSubmission)
NS.On("AUCTION_HOUSE_SHOW_ERROR", clearSubmission)
NS.On("AUCTION_HOUSE_THROTTLED_MESSAGE_DROPPED", clearSubmission)
NS.On("AUCTION_HOUSE_POST_ERROR", function() submission = nil end)
local function recordListing(post, auctionID, itemID)
    if post.lot.id == itemID and not post.lot.listings[auctionID] then
        local free = NS.FlipUnlisted(post.lot)
        local quantity = math.min(post.quantity, free + NS.FlipEnded(post.lot))
        local reclaim = quantity - free
        for id, listing in pairs(post.lot.listings) do
            if reclaim > 0 and listing.ended then
                local used = math.min(listing.quantity, reclaim)
                listing.quantity, reclaim = listing.quantity - used, reclaim - used
                if listing.quantity == 0 then post.lot.listings[id] = nil end
            end
        end
        if quantity > 0 then post.lot.listings[auctionID] = { quantity = quantity, price = post.price, created = time() } end
        refresh()
    end
end
NS.On("AUCTION_HOUSE_AUCTION_CREATED", function(auctionID)
    local post = submission
    submission = nil
    if not post or not auctionID then return end
    if sellLot == post.lot then sellLot = nil end
    local info = C_AuctionHouse.GetAuctionInfoByID and C_AuctionHouse.GetAuctionInfoByID(auctionID)
    if info and info.itemKey then
        recordListing(post, auctionID, info.itemKey.itemID)
    else
        -- The draft was checked to hold this lot's item, so the listing is saved at once and survives a reload.
        -- The next owned-auctions result confirms the item or removes the record.
        recordListing(post, auctionID, post.lot.id)
        if post.lot.listings[auctionID] then post.lot.listings[auctionID].unverified = true end
        if C_AuctionHouse.QueryOwnedAuctions then C_AuctionHouse.QueryOwnedAuctions({}) end
    end
end)
local function returned(auctionID)
    for _, lot in ipairs(NS.FlipLots()) do
        if lot.listings[auctionID] then
            lot.listings[auctionID] = nil
            refresh()
            return
        end
    end
end
NS.On("AUCTION_CANCELED", returned)
NS.On("AUCTION_HOUSE_AUCTIONS_EXPIRED", returned)

-- Sales made before proceeds were recorded count at the lot's resale target.
local function credit(lot, quantity, price)
    lot.proceeds = (lot.proceeds or (lot.sold or 0) * (lot.target or 0)) + quantity * (price or lot.target or 0)
    lot.sold = (lot.sold or 0) + quantity
end

-- An auction that ended while the character was offline is ambiguous. The owner settles it from the mail:
-- gold means sold at the listed price, goods mean returned (Relist picks those up from the bags).
-- `limit` caps the units counted as sold, oldest auction first. The rest stay ended and can be relisted.
function NS.FlipMarkSold(lot, limit)
    local ids, units = {}, 0
    for id, listing in pairs(lot.listings or {}) do
        if listing.ended then ids[#ids + 1] = id end
    end
    table.sort(ids)
    for _, id in ipairs(ids) do
        local listing = lot.listings[id]
        local take = math.min(listing.quantity, (limit or math.huge) - units)
        if take > 0 then
            credit(lot, take, listing.price)
            units, listing.quantity = units + take, listing.quantity - take
            if listing.quantity == 0 then lot.listings[id] = nil end
        end
    end
    if units > 0 then refresh() end
    return units
end

function NS.CloseFlipLedger()
    selected, buying, sellLot, submission = nil, nil, nil, nil
end

NS.On("OWNED_AUCTIONS_UPDATED", function()
    if not C_AuctionHouse.HasFullOwnedAuctionResults or not C_AuctionHouse.HasFullOwnedAuctionResults() then return end
    local owned = {}
    for _, auction in ipairs(C_AuctionHouse.GetOwnedAuctions() or {}) do owned[auction.auctionID] = auction end
    for _, lot in ipairs(NS.FlipLots()) do
        for id, listing in pairs(lot.listings) do
            local auction = owned[id]
            if listing.unverified and auction and auction.itemKey then
                listing.unverified = nil
                if auction.itemKey.itemID ~= lot.id then
                    lot.listings[id] = nil -- another item's auction, not this lot's
                    auction = nil
                end
            end
            if not lot.listings[id] then
                -- removed above
            elseif auction and Enum.AuctionStatus and auction.status == Enum.AuctionStatus.Sold then
                credit(lot, listing.quantity, listing.price)
                lot.listings[id] = nil
            elseif auction and auction.quantity then
                listing.ended = nil
                local remaining = math.min(listing.quantity, auction.quantity)
                credit(lot, listing.quantity - remaining, listing.price)
                listing.quantity = remaining
            elseif time() - (listing.created or 0) >= 60 then
                listing.ended = true -- Sold or returned while offline. Relist only from actual bags.
            end
        end
    end
    refresh()
end)
