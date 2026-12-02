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
    selected = { id = id, name = name, target = target, forecast = forecast, forecastTime = stamp }
end

function NS.FlipLots()
    return lots() or {}
end

function NS.FlipUnlisted(lot)
    local quantity = lot.quantity
    for _, listing in pairs(lot.listings) do quantity = quantity - listing.quantity end
    return math.max(quantity, 0)
end

function NS.SetFlipSellLot(lot)
    sellLot = lot
end

local function hook(name, fn)
    if C_AuctionHouse and C_AuctionHouse[name] then hooksecurefunc(C_AuctionHouse, name, fn) end
end

hook("StartCommoditiesPurchase", function(id, quantity)
    buying = nil
    if selected and selected.id == id then
        buying = { id = id, name = selected.name, target = selected.target, quantity = quantity,
                   forecast = selected.forecast, forecastTime = selected.forecastTime }
    end
end)
NS.On("COMMODITY_PRICE_UPDATED", function(_, total)
    if buying then buying.total = total and total > 0 and total or nil end
end)
hook("CancelCommoditiesPurchase", function() buying = nil end)
NS.On("COMMODITY_PRICE_UNAVAILABLE", function() buying = nil end)
hook("ConfirmCommoditiesPurchase", function(id, quantity)
    confirmed = nil
    if buying and buying.id == id and buying.quantity == quantity then confirmed = buying end
    buying = nil
end)
NS.On("COMMODITY_PURCHASE_FAILED", function() buying, confirmed = nil, nil end)
local function finishPurchase(id, quantity)
    if not confirmed or confirmed.id ~= id or confirmed.quantity ~= quantity then return end
    local book = lots()
    if not book then return end
    confirmed.bought = time()
    confirmed.listings = {}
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
    if sellLot and C_Item.DoesItemExist(location) and C_Item.GetItemID(location) == sellLot.id then
        submission = { lot = sellLot, quantity = quantity, price = unitPrice }
    end
end
hook("PostCommodity", observePost)
hook("ConfirmPostCommodity", observePost)
hook("PostItem", function() submission = nil end)
NS.On("AUCTION_HOUSE_POST_ERROR", function() submission = nil end)
NS.On("AUCTION_HOUSE_AUCTION_CREATED", function(auctionID)
    local post = submission
    submission = nil
    local info = post and auctionID and C_AuctionHouse.GetAuctionInfoByID and C_AuctionHouse.GetAuctionInfoByID(auctionID)
    if info and info.itemKey and info.itemKey.itemID ~= post.lot.id then return end
    if post and auctionID and not post.lot.listings[auctionID] then
        local quantity = math.min(post.quantity, NS.FlipUnlisted(post.lot))
        if quantity > 0 then post.lot.listings[auctionID] = { quantity = quantity, price = post.price } end
        sellLot = nil
        refresh()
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

function NS.CloseFlipLedger()
    selected, buying, sellLot = nil, nil, nil
end
