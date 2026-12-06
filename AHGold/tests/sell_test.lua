-- Behavioral tests for Sell posting. Run from the repo root with:
-- texlua AHGold/tests/sell_test.lua

local failures = 0
local messages, frames = {}, {}
local state

local function resetState()
    messages = {}
    state = {
        age = 10,
        slots = 1,
        currentItemID = nil,
        itemExists = true,
        sellItemValid = true,
        needsConfirmation = false,
        postPrice = 200,
        postCalls = 0,
        cacheCalls = 0,
        lastUnitPrice = nil,
        ladder = { { 100, 50 } }, -- { unit price, quantity, own units }
        searches = {},
    }
    if C_AuctionHouse then
        C_AuctionHouse.GetNumCommoditySearchResults = function() return #state.ladder end
        C_AuctionHouse.GetCommoditySearchResultInfo = function(_, i)
            local tier = state.ladder[i]
            return tier and { unitPrice = tier[1], quantity = tier[2], numOwnerItems = tier[3] }
        end
        C_AuctionHouse.SendSearchQuery = function(key) state.searches[#state.searches + 1] = key.itemID end
        C_AuctionHouse.MakeItemKey = function(id) return { itemID = id } end
        C_AuctionHouse.HasFullCommoditySearchResults = nil
        C_AuctionHouse.RequestMoreCommoditySearchResults = nil
        C_AuctionHouse.HasSearchResults = nil
    end
end

local function check(name, fn)
    resetState()
    local ok, err = pcall(fn)
    if ok then
        print("PASS " .. name)
    else
        failures = failures + 1
        print("FAIL " .. name .. ": " .. tostring(err))
        if #messages > 0 then print("  messages: " .. table.concat(messages, " | ")) end
    end
end

local function equal(expected, actual, message)
    if expected ~= actual then
        error((message or "values differ") .. ": expected " .. tostring(expected) .. ", got " .. tostring(actual), 2)
    end
end

local function noop() end

local function newFrame(frameType, name, parent)
    local frame = {
        frameType = frameType,
        parent = parent,
        scripts = {},
        shown = true,
    }
    for _, method in ipairs({
        "SetSize", "SetHeight", "SetPoint", "SetFrameStrata", "SetBackdrop", "SetBackdropColor",
        "SetBackdropBorderColor", "SetMovable", "EnableMouse", "EnableMouseWheel",
        "RegisterForDrag", "SetClampedToScreen", "SetWidth", "SetJustifyH", "SetWordWrap",
        "SetJustifyV", "SetEnabled", "SetResizable", "SetResizeBounds", "ClearAllPoints",
        "SetNormalTexture", "SetTexture", "SetColorTexture", "SetAllPoints", "SetSpacing",
        "SetThumbTexture", "SetOrientation", "SetObeyStepOnDrag", "SetValueStep", "SetMinMaxValues",
        "SetHighlightTexture", "SetScrollChild", "SetVerticalScroll", "SetThickness", "SetStartPoint", "SetEndPoint",
    }) do
        frame[method] = noop
    end
    function frame.SetSize(self,w,h) self.width,self.height=w,h end
    function frame.GetWidth(self) return self.width or 500 end
    function frame.GetHeight(self) return self.height or 400 end
    function frame.SetHeight(self,h) self.height=h end
    function frame.SetWidth(self,w) self.width=w end
    function frame.SetValue(self,v)
        v = math.max(self.min or 0, math.min(self.max or v, v))
        if self.value == v then return end
        self.value = v
        if self.scripts.OnValueChanged then self.scripts.OnValueChanged(self,v) end
    end
    function frame.SetMinMaxValues(self,lo,hi)
        self.min,self.max = lo,hi
        self:SetValue(self.value or lo)
    end
    function frame.CreateTexture(self) return newFrame("Texture",nil,self) end
    function frame.CreateLine(self) return newFrame("Line",nil,self) end
    function frame.SetScript(self, event, fn) self.scripts[event] = fn end
    function frame.GetStringHeight() return 64 end
    function frame.SetText(self, text) self.text = text end
    function frame.SetShown(self, shown) self.shown = shown end
    function frame.IsShown(self) return self.shown end
    function frame.Hide(self) self.shown = false end
    function frame.Show(self)
        self.shown = true
        if self.scripts.OnShow then self.scripts.OnShow(self) end
    end
    function frame.GetParent(self) return self.parent end
    function frame.CreateFontString(self, ...)
        return newFrame("FontString", nil, self)
    end
    if name then _G[name] = frame end
    frames[#frames + 1] = frame
    return frame
end

_G.CreateFrame = newFrame
_G.UIParent = newFrame("Frame")
UIParent:SetSize(1440,900)
_G.UISpecialFrames = {}
_G.SlashCmdList = {}
_G.GameTooltip = { Hide = noop }
_G.AHGoldDB = { kph = 80, zoneOnly = true, mineOnly = true }
_G.Enum = { ItemCommodityStatus = { Commodity = 1 } }
_G.ItemLocation = {
    CreateFromBagAndSlot = function(_, bag, slot) return { bag = bag, slot = slot } end,
}
_G.AuctionHouseFrame = {
    IsShown = function() return true end,
    CommoditiesSellFrame = {
        CachePendingPost = function() state.cacheCalls = state.cacheCalls + 1 end,
    },
}
_G.C_Item = {
    DoesItemExist = function() return state.itemExists end,
    GetItemID = function(location)
        if not state.itemExists then error("GetItemID called for an empty slot") end
        return state.currentItemID or 100 + location.slot
    end,
}
_G.C_AuctionHouse = {
    IsThrottledMessageSystemReady = function() return true end,
    IsSellItemValid = function() return state.sellItemValid end,
    GetItemCommodityStatus = function() return Enum.ItemCommodityStatus.Commodity end,
    GetAvailablePostCount = function() return 5 end,
    PostCommodity = function(_, _, _, unitPrice)
        state.postCalls = state.postCalls + 1
        state.lastUnitPrice = unitPrice
        return state.needsConfirmation
    end,
}
_G.C_Container = {
    GetContainerNumSlots = function(bag) return bag == 0 and state.slots or 0 end,
    GetContainerItemInfo = function(bag, slot)
        if bag ~= 0 or slot > state.slots then return nil end
        return { itemID = 100 + slot, stackCount = 5, hyperlink = "Test commodity", isBound = false }
    end,
}

local NS = {
    P = { LOW = 1, POST = 2, SOLD = 3, VENDOR = 4, COMMODITY = 5 },
    F = {},
    R = {},
    CUT = 0.95,
    Print = function(msg) messages[#messages + 1] = msg end,
    DataAgeMinutes = function() return state.age end,
    Data = function() return nil end,
    Price = function() return { 100, state.postPrice, state.sold or 20, 0, 1 } end,
    Money = function(copper) return tostring(copper) end,
    On = noop,
    Tabs = {},
}

local events, hooks = {}, {}
NS.On = function(event, fn) events[event] = fn end
UnitGUID = function() return "bank-alt" end
local function hordeCharacter() return "Horde" end
UnitFactionGroup = hordeCharacter
time, date = os.time, os.date
GetTime = os.clock
for _, method in ipairs({"SendBrowseQuery", "StartCommoditiesPurchase", "ConfirmCommoditiesPurchase", "CancelCommoditiesPurchase", "ConfirmPostCommodity"}) do
    C_AuctionHouse[method] = noop
end
hooksecurefunc = function(_, method, fn) hooks[method] = fn end
assert(loadfile("AHGold/FlipLedger.lua"))(nil, NS)
assert(loadfile("AHGold/Tabs.lua"))(nil, NS)
assert(loadfile("AHGold/PriceChart.lua"))(nil, NS)
assert(loadfile("AHGold/Window.lua"))(nil, NS)

local function cellOf(row, label)
    for _, pair in ipairs(row.cells or {}) do
        if pair[1] == label then return tostring(pair[2]) end
    end
end

local function flipRow(id, name, ask, ceiling, target)
    return { id, name, ask, 350, ceiling or 420, target or 500, 530, 900, 90, 168, 9, 8, 320, 400, 490, 8, 390, 500, 600 }
end

-- The game delivers the price ladder of item 101 before the Sell row is used.
local function sellAction()
    events.COMMODITY_SEARCH_RESULTS_UPDATED(101)
    local rows = NS.Tabs.Sell()
    equal(1, #rows, "Sell row count")
    return rows[1].action
end

local function clickPostNext()
    AHGoldWindow:Hide()
    AHGoldWindow:Show()
    local postNext
    for _, frame in ipairs(frames) do
        if frame.text == "Post next" then postNext = frame end
    end
    equal("table", type(postNext), "Post next button")
    postNext.scripts.OnClick(postNext)
end

check("moved bag slot cannot post a different item", function()
    state.currentItemID = 202
    local ok = sellAction()()
    equal(false, ok, "post result")
    equal(0, state.postCalls, "PostCommodity calls")
end)

check("empty bag slot fails before GetItemID", function()
    state.itemExists = false
    local ok = sellAction()()
    equal(false, ok, "post result")
    equal(0, state.postCalls, "PostCommodity calls")
end)

check("without a live price the first Post click only fetches it", function()
    local base = os.clock() + 100000 -- far past any price ladder an earlier test captured
    GetTime = function() return base end
    local rows = NS.Tabs.Sell()
    equal(true, rows[1].right:find("100", 1, true) ~= nil, "the snapshot price is shown meanwhile")
    equal("select to check", cellOf(rows[1], "Post at"))
    local ok, stop = rows[1].action()
    equal(false, ok, "post result")
    equal(true, stop, "stops Post next")
    equal(0, state.postCalls, "PostCommodity calls")
    equal(101, state.searches[1], "asked the auction house for the item")
    equal(true, (messages[#messages] or ""):find("click Post again", 1, true) ~= nil)
    -- The answer arrives, and the second click posts at the live lowest price to the copper.
    state.ladder = { { 114, 8413 }, { 125, 20 } }
    events.COMMODITY_SEARCH_RESULTS_UPDATED(101)
    rows = NS.Tabs.Sell()
    equal("114", cellOf(rows[1], "Post at"))
    equal("0", cellOf(rows[1], "Cheaper units ahead"))
    equal(true, rows[1].action(), "second click posts")
    equal(114, state.lastUnitPrice, "matches the lowest live price, no rounding")
    equal(1, #state.searches, "no second lookup while the ladder is fresh")
    GetTime = os.clock
end)

check("immediate post is handled without confirmation cache", function()
    state.needsConfirmation = false
    local ok = sellAction()()
    equal(true, ok, "handled result")
    equal(1, state.postCalls, "PostCommodity calls")
    equal(0, state.cacheCalls, "CachePendingPost calls")
end)

check("confirmation pending post is handled and cached", function()
    state.needsConfirmation = true
    local ok = sellAction()()
    equal(true, ok, "handled result")
    equal(1, state.postCalls, "PostCommodity calls")
    equal(1, state.cacheCalls, "CachePendingPost calls")
    equal(true, (messages[#messages] or ""):find("confirm", 1, true) ~= nil, "confirmation message")
end)

check("the snapshot's rounded post price is never used for posting", function()
    state.postPrice = 201
    state.ladder = { { 137, 12 } }
    local ok = sellAction()()
    equal(true, ok, "handled result")
    equal(137, state.lastUnitPrice, "unit price")
end)

check("Post skips a few cheap units and matches the first real price level", function()
    -- Light Leather on 2026-12-06: 13 units at 1s 02c under a block of 8,331 at 1s 15c, 31,818 sold a day.
    state.sold = 31818
    state.ladder = { { 102, 13 }, { 115, 8331 }, { 120, 500 } }
    local action = sellAction()
    local row = NS.Tabs.Sell()[1]
    equal(true, cellOf(row, "Lowest now"):find("102", 1, true) ~= nil)
    equal("115", cellOf(row, "Post at"))
    equal("13", cellOf(row, "Cheaper units ahead"), "a quarter of an hour sells 331 units")
    equal(true, row.verdict:find("115", 1, true) ~= nil, row.verdict)
    equal(true, action())
    equal(115, state.lastUnitPrice)
    -- A cheap block bigger than a quarter of an hour of sales is real competition: match it.
    state.ladder = { { 102, 400 }, { 115, 8331 } }
    equal(true, sellAction()())
    equal(102, state.lastUnitPrice)
    -- A thin ladder cannot carry the price more than a quarter above the lowest listing.
    state.ladder = { { 102, 13 }, { 115, 100 }, { 500, 1 } }
    equal(true, sellAction()())
    equal(115, state.lastUnitPrice)
    state.ladder = { { 102, 13 }, { 140, 9000 } }
    equal(true, sellAction()())
    equal(102, state.lastUnitPrice, "the next level is too far up")
    -- A good that barely sells: every listing counts, so the lowest is matched.
    state.sold = 20
    state.ladder = { { 102, 1 }, { 115, 8331 } }
    equal(true, sellAction()())
    equal(102, state.lastUnitPrice)
    -- A scan price alone is shown but never posted.
    local base = os.clock() + 200000
    GetTime = function() return base end
    NS.AuctionatorScanned({ { itemKey = { itemID = 101 }, minPrice = 90, totalQuantity = 5 } })
    row = NS.Tabs.Sell()[1]
    equal(true, cellOf(row, "Lowest now"):find("scan", 1, true) ~= nil)
    local posted = state.postCalls
    equal(false, row.action())
    equal(posted, state.postCalls, "no post from a scan price")
    NS.AuctionatorScanned({})
    GetTime = os.clock
end)

check("Post checks hold, vendor and an empty market on the price it posts at", function()
    local clock = 6000000
    GetTime = function() return clock end
    state.slots = 2
    -- Item 101 has a Flip ceiling of 420 and sells to a vendor for 200. Drawn at 450 it is a SELL row.
    local price = NS.Price
    NS.Price = function() return { 100, 100, 20, 200, 1 } end
    NS.Data = function() return { flips = { flipRow(101, "Good", 450) } } end
    state.ladder = { { 450, 900 } }
    events.COMMODITY_SEARCH_RESULTS_UPDATED(101)
    local row = NS.Tabs.Sell()[1]
    equal(true, row.verdict:find("SELL", 1, true) ~= nil, row.verdict)
    -- Before the click the price falls under the ceiling. Post next holds it, the row's own button still sells.
    state.ladder = { { 300, 900 } }
    events.COMMODITY_SEARCH_RESULTS_UPDATED(101)
    local ok, stop = row.action(true)
    equal(false, ok)
    equal(nil, stop, "the batch moves on to the next good")
    equal(true, (messages[#messages] or ""):find("held", 1, true) ~= nil, messages[#messages])
    equal(0, state.postCalls)
    equal(true, row.action())
    equal(300, state.lastUnitPrice)
    -- A price that fell to vendor value is refused, also from the row's own button.
    state.ladder = { { 205, 900 } }
    events.COMMODITY_SEARCH_RESULTS_UPDATED(101)
    equal(false, (row.action()))
    equal(true, (messages[#messages] or ""):find("vendor", 1, true) ~= nil)
    equal(1, state.postCalls)
    NS.Price = price
    -- Nobody sells item 101: Post next skips it and posts item 102.
    state.ladder = {}
    events.COMMODITY_SEARCH_RESULTS_UPDATED(101)
    state.ladder = { { 100, 50 } }
    events.COMMODITY_SEARCH_RESULTS_UPDATED(102)
    NS.Data = function() return nil end
    SlashCmdList.AHGOLD("sell")
    clickPostNext()
    equal(2, state.postCalls, "the empty market did not block the batch")
    equal(0, #state.searches, "an answered empty market is not asked again")
    GetTime = os.clock
end)

check("Post next stops after one immediate post", function()
    state.slots = 2
    state.needsConfirmation = false
    events.COMMODITY_SEARCH_RESULTS_UPDATED(101)
    events.COMMODITY_SEARCH_RESULTS_UPDATED(102)
    clickPostNext()
    equal(1, state.postCalls, "PostCommodity calls")
end)

check("Post next skips a failed row and stops after a handled row", function()
    local originalSell = NS.Tabs.Sell
    local calls = { 0, 0, 0 }
    NS.Tabs.Sell = function()
        return {
            { action = function() calls[1] = calls[1] + 1; return false end },
            { action = function() calls[2] = calls[2] + 1; return true end },
            { action = function() calls[3] = calls[3] + 1; return true end },
        }, "test"
    end
    clickPostNext()
    equal(1, calls[1], "failed row calls")
    equal(1, calls[2], "handled row calls")
    equal(0, calls[3], "later row calls")
    NS.Tabs.Sell = originalSell
end)

check("Post next stops after a global failure", function()
    local originalSell = NS.Tabs.Sell
    local calls = { 0, 0 }
    NS.Tabs.Sell = function()
        return {
            { action = function() calls[1] = calls[1] + 1; return false, true end },
            { action = function() calls[2] = calls[2] + 1; return true end },
        }, "test"
    end
    clickPostNext()
    equal(1, calls[1], "global failure calls")
    equal(0, calls[2], "later row calls")
    NS.Tabs.Sell = originalSell
end)

check("Flip opens a live search for the clicked row", function()
    unpack = unpack or table.unpack
    NS.Data = function() return { flips = { { 4371, "Bronze Tube", 399, 350, 420, 500, 530, 900, 90, 168, 9, 8, 320, 400, 490, 8, 390, 500, 600, 0, 0 } } } end
    AuctionHouseFrameDisplayMode = { Buy = "Buy" }
    local selection, search, starts = nil, nil, 0
    AuctionHouseFrame.SetDisplayMode = function(_, mode) selection = mode end
    AuctionHouseFrame.SetSearchText = function(_, name) search = name end
    AuctionHouseFrame.SearchBar = { StartSearch = function() starts = starts + 1 end }
    SlashCmdList.AHGOLD("flip")
    for _, frame in ipairs(frames) do
        if frame.row and frame.row.actionText == "Search" then
            frame.scripts.OnClick(frame)
            break
        end
    end
    equal(0, starts, "selecting a row only opens its details")
    for _, frame in ipairs(frames) do
        if frame.text == "Search" and frame.shown and frame.scripts.OnClick then
            frame.scripts.OnClick(frame)
            break
        end
    end
    GetMoney = function() return 10000 end
    NS.Safe = function(v) return v end
    local _, pending = NS.Tabs.Flip()
    equal(true, pending:find("Checking live price", 1, true) ~= nil)
    local price
    C_AuctionHouse.GetBrowseResults = function()
        return { { itemKey = { itemID = 9999 }, minPrice = 2 }, { itemKey = { itemID = 4371 }, minPrice = price } }
    end
    events.AUCTION_HOUSE_BROWSE_RESULTS_UPDATED()
    local _, unavailable = NS.Tabs.Flip()
    equal(true, unavailable:find("No matching live price", 1, true) ~= nil)
    -- The browse answer alone gives a price but no stock count: the verdict waits, and the ladder is requested.
    price = 400
    local waiting = NS.Tabs.Flip()[1]
    equal(true, waiting.verdict:find("CHECKING", 1, true) ~= nil, waiting.verdict)
    equal(4371, state.searches[1], "Search fetched the price ladder")
    events.AUCTION_HOUSE_BROWSE_RESULTS_UPDATED()
    NS.Tabs.Flip()
    equal(1, #state.searches, "the same question is not sent again while its answer is on the way")
    for _, quote in ipairs({ {421, "DON’T BUY"}, {420, "BUY"}, {355, "BUY"} }) do
        price = quote[1]
        state.ladder = { { price, 100 } }
        events.COMMODITY_SEARCH_RESULTS_UPDATED(4371)
        local rows, header, plan = NS.Tabs.Flip()
        local units = price <= 420 and math.floor(2500 / price) or 0 -- a quarter of the 1g wallet
        equal(tostring(units), cellOf(rows[1], "Quantity"))
        equal(tostring(units * price), cellOf(rows[1], "Cost"))
        equal(true, rows[1].verdict:find(quote[2], 1, true) ~= nil, rows[1].verdict)
        equal(true, rows[1].left:find(quote[2] .. "|r", 1, true) ~= nil)
        equal(true, header:find(rows[1].left, 1, true) ~= nil)
        equal(true, header:find("Live " .. price .. " / max 420", 1, true) ~= nil)
    end
    C_AuctionHouse.GetCommoditySearchResultInfo = function() return { unitPrice = 800, quantity = 4 } end
    events.COMMODITY_SEARCH_RESULTS_UPDATED(4371)
    local _, detail = NS.Tabs.Flip()
    equal(true, detail:find("Live 800 / max 420", 1, true) ~= nil)
    hooks.SendBrowseQuery({searchString = ""})
    equal(false, NS.FlipBrowseUpdated(), "full scan drops the tracked browse")
    local _, cleared = NS.Tabs.Flip()
    equal(nil, cleared:find("Live 800", 1, true))
    NS.ClearFlipSearch()
    equal("Buy", selection)
    equal("Bronze Tube", search)
    equal(1, starts)
    equal(0, state.postCalls)
    state.age = 91
    equal(0, #NS.Tabs.Flip())
end)

check("Backlog records a confirmed lot once at its quoted total and prepares a capped resale", function()
    local id = 101
    AHGoldDB.flipBooks = nil
    NS.SelectFlipPurchase(id, "Turtle Scale", 500)
    hooks.StartCommoditiesPurchase(id, 3)
    events.COMMODITY_PRICE_UPDATED(355, 1066)
    hooks.ConfirmCommoditiesPurchase(id, 3)
    events.COMMODITY_PURCHASED(id, 3)
    events.COMMODITY_PURCHASE_SUCCEEDED()
    local book = NS.FlipLots()
    equal(1, #book)
    equal(1066, book[1].total)
    equal(3, NS.FlipUnlisted(book[1]))
    local quantity, price
    local sell = AuctionHouseFrame.CommoditiesSellFrame
    sell.IsShown = function() return true end
    sell.QuantityInput = { SetQuantity = function(_, n) quantity = n end }
    sell.PriceInput = { SetAmount = function(_, n) price = n end }
    AuctionHouseFrame.SetPostItem = function(_, location) sell.GetItem = function() return location end end
    SlashCmdList.AHGOLD("backlog")
    NS.Tabs.Backlog()[1].action()
    equal(3, quantity)
    equal(500, price)
    equal(0, state.postCalls)
    C_AuctionHouse.GetAuctionInfoByID = function() return {itemKey = {itemID = id}} end
    hooks.PostCommodity({bag=0,slot=1}, 3, 2, price)
    equal(3, NS.FlipUnlisted(book[1]))
    events.AUCTION_HOUSE_AUCTION_CREATED(999)
    equal(1, NS.FlipUnlisted(book[1]))
    events.AUCTION_CANCELED(999)
    equal(3, NS.FlipUnlisted(book[1]))
    hooks.StartCommoditiesPurchase(id, 1)
    events.COMMODITY_PRICE_UPDATED(355, 355)
    hooks.ConfirmCommoditiesPurchase(id, 1)
    events.COMMODITY_PURCHASE_FAILED()
    events.COMMODITY_PURCHASE_SUCCEEDED()
    equal(1, #book)
    UnitGUID = function() return "other-alt" end
    equal(0, #NS.FlipLots())
end)

check("A sold auction is final and late identity cannot detach the next draft", function()
    local a = {id=101, quantity=3, listings={}}
    local b = {id=102, quantity=2, listings={}}
    AHGoldDB.flipBooks = {[UnitGUID("player")]={a,b}}
    Enum.AuctionStatus = {Sold=1}
    C_AuctionHouse.HasFullOwnedAuctionResults = function() return true end
    C_AuctionHouse.GetAuctionInfoByID = function() return nil end
    NS.SetFlipSellLot(a)
    hooks.PostCommodity({bag=0, slot=1}, 3, 3, 500)
    events.AUCTION_HOUSE_AUCTION_CREATED(7001)
    NS.SetFlipSellLot(b)
    C_AuctionHouse.GetOwnedAuctions = function()
        return {{auctionID=7001, itemKey={itemID=101}, status=1, quantity=3}}
    end
    events.OWNED_AUCTIONS_UPDATED()
    equal(3, a.sold)
    C_AuctionHouse.GetOwnedAuctions = function() return {} end
    events.OWNED_AUCTIONS_UPDATED()
    equal(0, NS.FlipEnded(a))
    equal(0, NS.FlipUnlisted(a))
    C_AuctionHouse.GetAuctionInfoByID = function() return {itemKey={itemID=102}} end
    hooks.PostCommodity({bag=0, slot=2}, 3, 2, 500)
    events.AUCTION_HOUSE_AUCTION_CREATED(7002)
    equal(2, b.listings[7002].quantity)
end)

check("Mixed tiers above the unit ceiling never produce BUY", function()
    NS.SelectFlipPurchase(101, "Test", 500, {[5]=420})
    C_AuctionHouse.GetNumCommoditySearchResults = function() return 2 end
    C_AuctionHouse.GetCommoditySearchResultInfo = function(_, i)
        return i == 1 and {quantity=10, unitPrice=300} or {quantity=5, unitPrice=600}
    end
    hooks.StartCommoditiesPurchase(101, 15)
    events.COMMODITY_PRICE_UPDATED(400, 6000)
    local _, _, verdict = NS.FlipQuote(101)
    equal("DON’T BUY", verdict)
    NS.SelectFlipPurchase(101, "Test", 500, {[5]=420})
    equal(nil, NS.FlipQuote(101), "new search clears previous order")
    NS.ClearFlipSearch()
    equal(nil, NS.FlipQuote(101))
end)

check("Switching to a shorter list resets a clamped scrollbar", function()
    local function list(n, prefix)
        local result = {}
        for i = 1, n do result[i] = {left = prefix .. i, key = i} end
        return result, prefix
    end
    local sell, farm = NS.Tabs.Sell, NS.Tabs.Farm
    AHGoldDB.extras = true
    NS.Tabs.Sell = function() return list(90, "Sell ") end
    NS.Tabs.Farm = function() return list(30, "Farm ") end
    SlashCmdList.AHGOLD("sell")
    AHGoldWindow.scripts.OnMouseWheel(AHGoldWindow, -20)
    SlashCmdList.AHGOLD("farm")
    local first
    for _, widget in ipairs(frames) do
        if widget.row and widget.shown then first = widget.row.left; break end
    end
    equal("Farm 1", first)
    NS.Tabs.Sell, NS.Tabs.Farm = sell, farm
    AHGoldDB.extras = false
    SlashCmdList.AHGOLD("farm")
    equal(true, (messages[#messages] or ""):find("parked", 1, true) ~= nil, "Farm stays parked without extras")
end)

check("Trader chart shows recorded prices and supported horizons, then clears on empty data", function()
    local chart = NS.CreatePriceChart(UIParent)
    chart:SetSize(380, 140)
    local f = { [12]=6, [13]=300, [14]=340, [15]=370, [16]=0 }
    chart:Draw({290, 300, 0, 320}, f)
    local drawn = 0
    for _, widget in ipairs(frames) do
        if widget.parent == chart and widget.frameType == "Line" and widget.shown then drawn = drawn + 1 end
    end
    equal(9, drawn, "grid, one historical segment and two isolated/start points, one forecast range and median")
    chart:Draw({}, {})
    for _, widget in ipairs(frames) do
        if widget.parent == chart and widget.frameType == "Line" then equal(false, widget.shown) end
    end
end)

check("Buy and Sell reuse Auctionator prices; only the scan button starts its scanner", function()
    local scans, registrations, update, price = 0, 0, nil, 355
    Auctionator = {API={v1={
        GetAuctionPriceByItemID=function(caller, id)
            equal("AHGold", caller)
            return id and price
        end,
        GetAuctionAgeByItemID=function() return 0 end,
        RegisterForDBUpdate=function(_, callback) registrations, update = registrations + 1, callback end,
    }}}
    AuctionatorConfigFrame = {ScanButton={OnClick=function() scans = scans+1 end}}
    C_Timer = {After=function(_, callback) callback() end}
    local function cachedText()
        for _, widget in ipairs(frames) do
            if widget.text and widget.text:find("Auctionator cached:", 1, true) then return widget.text end
        end
        return ""
    end
    for _, tab in ipairs({"flip","sell"}) do
        SlashCmdList.AHGOLD(tab)
        equal(true, cachedText():find("355 each (today)", 1, true) ~= nil)
    end
    equal(0, scans)
    equal(1, registrations)
    for _, widget in ipairs(frames) do
        if widget.text == "Auctionator Scan" then widget.scripts.OnClick(widget) end
    end
    equal(1, scans)
    price = 375
    update()
    equal(true, cachedText():find("375 each", 1, true) ~= nil)
    Auctionator = nil
    SlashCmdList.AHGOLD("sell")
    equal("", cachedText())
end)

check("Flip lists only goods at or below their ceiling, and a completed scan replaces the snapshot", function()
    local clock = 100000 -- long after any scan an earlier test reported
    GetTime = function() return clock end
    GetMoney = function() return 200000 end
    NS.Data = function()
        return { flips = { flipRow(1, "Cheap now", 400), flipRow(2, "Dear now", 480), flipRow(3, "Scan bargain", 470),
                           flipRow(4, "Sold out", 410) } }
    end
    local rows, header = NS.Tabs.Flip()
    equal(2, #rows, "snapshot rows")
    equal(true, header:find("2 of 4 tracked goods", 1, true) ~= nil)
    equal(true, header:find("Scan for live prices", 1, true) ~= nil)
    -- The scan lists item 3 cheaper than its snapshot and item 1 dearer. Items 2 and 4 are not on sale any more.
    NS.AuctionatorScanned({
        { itemKey = { itemID = 1 }, minPrice = 450, totalQuantity = 5 },
        { itemKey = { itemID = 3 }, minPrice = 320, totalQuantity = 2 },
        { itemKey = { itemID = 3 }, minPrice = 300, totalQuantity = 9 },
        { itemKey = { itemID = 4 }, minPrice = 100, totalQuantity = 0 },
    })
    clock = clock + 120
    rows, header = NS.Tabs.Flip()
    equal(1, #rows, "scan rows: a sold-out good under its snapshot ceiling is gone")
    equal(3, rows[1].itemID)
    equal(true, rows[1].left:find("(scan)", 1, true) ~= nil)
    equal(true, header:find("Auctionator scan: 2 min old", 1, true) ~= nil)
    equal("9", cellOf(rows[1], "Quantity"), "a quarter of 20g, capped by 1% of volume")
    equal(true, cellOf(rows[1], "Price now"):find("scan", 1, true) ~= nil)
    equal(true, rows[1].verdict:find("CANDIDATE", 1, true) ~= nil)
    -- Stale export levels still work with a fresh scan, and the scan expires after 30 minutes.
    state.age = 200
    equal(1, #NS.Tabs.Flip(), "fresh scan with a stale snapshot")
    clock = clock + 1800
    equal(0, #NS.Tabs.Flip(), "expired scan with a stale snapshot")
    state.age = 10
    equal(2, #NS.Tabs.Flip(), "back to snapshot prices")
    -- An ordinary search reaches Auctionator's database callback but is not a scan.
    equal(nil, NS.Tabs.Flip()[1].left:find("(scan)", 1, true))
    -- The best use of the wallet ranks first, counted in whole units the plan can buy.
    NS.Data = function() return { flips = { flipRow(1, "Small edge", 415), flipRow(2, "Big edge", 300) } } end
    equal(2, NS.Tabs.Flip()[1].itemID)
    GetMoney = function() return 1000 end -- a quarter is 250 copper: not one unit of the dear good
    NS.Data = function() return { flips = { flipRow(5, "Too dear to buy", 300), flipRow(6, "Affordable", 20, 30, 40) } } end
    rows = NS.Tabs.Flip()
    equal(6, rows[1].itemID)
    equal("0", cellOf(rows[2], "Quantity"))
    equal(true, rows[2].right:find("too dear", 1, true) ~= nil)
    NS.Data = function() return nil end
end)

check("Prices from another market block posting and flips", function()
    NS.Data = function() return { faction = "Horde", region = "eu", ruleset = "PvP", flips = { flipRow(1, "Cheap now", 400) } } end
    GetMoney = function() return 200000 end
    local faction, subzone, region, pvp, hardcore = "Horde", "", 3, true, false
    UnitFactionGroup = function() return faction end
    GetSubZoneText = function() return subzone end
    GetCurrentRegion = function() return region end
    C_Map = { GetAreaInfo = function(area) return area == 35 and "Booty Bay" or "Elsewhere" end }
    Enum.GameRule = { PvPRuleset = 1, RPRuleset = 2, HardcoreRuleset = 3 }
    C_GameRules = { IsGameRuleActive = function(rule) return (rule == 1 and pvp) or (rule == 3 and hardcore) end }
    local function blocked(reason)
        local ok, stop = sellAction()()
        equal(false, ok, "post result")
        equal(true, stop, "stops Post next")
        equal(true, (messages[#messages] or ""):find(reason, 1, true) ~= nil, messages[#messages])
        local rows, header = NS.Tabs.Flip()
        equal(0, #rows)
        equal(true, header:find(reason, 1, true) ~= nil, header)
        local _, sellHeader = NS.Tabs.Sell()
        equal(true, sellHeader:find("Do not post from here", 1, true) ~= nil)
    end
    equal(true, sellAction()(), "matching market posts")
    equal(1, #NS.Tabs.Flip())
    faction = "Alliance"; blocked("Horde auction house")
    faction, subzone = "Horde", "Booty Bay"; blocked("neutral auction house is not supported")
    -- Even an export of the neutral house is not traded there.
    local horde = NS.Data()
    NS.Data = function() return { faction = "Neutral", region = "eu", ruleset = "PvP", flips = horde.flips } end
    blocked("neutral auction house is not supported")
    NS.Data = function() return horde end
    subzone, region = "", 1; blocked("EU region")
    region, pvp = 3, false; blocked("PvP realms, this one is PvE")
    -- Hardcore is its own market, and an export of a group nobody could name matches no character.
    local export = NS.Data()
    NS.Data = function() export.ruleset = "PvE"; return export end
    equal(true, sellAction()(), "a PvE export posts on a PvE character")
    hardcore = true; blocked("PvE realms, this one is HC")
    hardcore = false
    NS.Data = function() export.ruleset = "unknown"; return export end
    blocked("unknown realms")
    NS.Data = function() export.ruleset = "PvP"; return export end
    pvp = true
    equal(2, state.postCalls, "only the matching markets posted")
    -- A lot bought at the faction house is not listed from the neutral one.
    local bought = {id=101, name="Turtle Scale", quantity=3, total=900, target=500, listings={}, bought=0, house="Horde"}
    AHGoldDB.flipBooks = {[UnitGUID("player")]={ bought }}
    local drafted = 0
    local sell = AuctionHouseFrame.CommoditiesSellFrame
    local setQuantity = sell.QuantityInput.SetQuantity
    sell.QuantityInput.SetQuantity = function(...) drafted = drafted + 1; return setQuantity(...) end
    subzone = "Booty Bay"
    NS.Tabs.Backlog()[1].action()
    equal(0, drafted, "no resale draft at the neutral house")
    equal(true, (messages[#messages] or ""):find("not listing here", 1, true) ~= nil)
    subzone = ""
    NS.Tabs.Backlog()[1].action()
    equal(1, drafted, "resale draft at the lot's own house")
    -- The lot remembers its house, so the check holds with no export loaded and for a lot of unknown origin.
    local export2 = NS.Data
    NS.Data = function() return nil end
    faction = "Alliance"
    NS.Tabs.Backlog()[1].action()
    equal(1, drafted, "no draft at another faction's house without an export")
    faction, bought.house = "Horde", nil
    NS.Tabs.Backlog()[1].action()
    equal(1, drafted, "no draft for a lot whose house was never recorded")
    equal(true, (messages[#messages] or ""):find("not recorded", 1, true) ~= nil)
    bought.house = "Horde"
    NS.Data = export2
    sell.QuantityInput.SetQuantity = setQuantity
    -- A scan made at the neutral house says nothing about the faction house.
    local clock = 900000
    GetTime = function() return clock end
    subzone = "Booty Bay"
    NS.AuctionatorScanned({ { itemKey = { itemID = 1 }, minPrice = 300, totalQuantity = 4 } })
    subzone = ""
    local rows = NS.Tabs.Flip()
    equal(nil, rows[1].left:find("(scan)", 1, true), "the neutral scan is not used at the faction house")
    NS.AuctionatorScanned({ { itemKey = { itemID = 1 }, minPrice = 300, totalQuantity = 4 } })
    equal(true, NS.Tabs.Flip()[1].left:find("(scan)", 1, true) ~= nil, "a scan at this house is used")
    clock = clock + 4000
    UnitFactionGroup, GetSubZoneText, GetCurrentRegion, C_Map, C_GameRules, Enum.GameRule = hordeCharacter, nil, nil, nil, nil, nil
    NS.Data = function() return nil end
end)

check("An auction that ended offline is settled as sold by the owner", function()
    local lot = {id=101, name="Turtle Scale", quantity=4, total=1200, target=500, sold=1, proceeds=450,
                 listings={[7] = {quantity=2, price=480, ended=true}, [8] = {quantity=1, price=500}}, bought=0}
    AHGoldDB.flipBooks = {[UnitGUID("player")]={ lot }}
    local rows, header = NS.Tabs.Backlog()
    equal(true, rows[1].note:find("/ahg sold", 1, true) ~= nil, "the lot explains how to settle it")
    equal(true, rows[1].verdict:find("ENDED", 1, true) ~= nil)
    equal(true, header:find("Sold 1 units", 1, true) ~= nil, header)
    SlashCmdList.AHGOLD("backlog")
    -- Only one of the two ended units sold: the other stays ended and can be relisted.
    SlashCmdList.AHGOLD("sold 1")
    equal(2, lot.sold)
    equal(450 + 480, lot.proceeds, "credited at the listed price")
    equal(1, NS.FlipEnded(lot))
    SlashCmdList.AHGOLD("sold 0")
    equal(2, lot.sold, "zero settles nothing")
    SlashCmdList.AHGOLD("sold")
    equal(3, lot.sold)
    equal(450 + 2 * 480, lot.proceeds)
    equal(nil, lot.listings[7])
    equal(1, lot.listings[8].quantity, "a live auction is untouched")
    equal(0, NS.FlipEnded(lot))
    SlashCmdList.AHGOLD("sold")
    equal(true, (messages[#messages] or ""):find("select a Backlog lot", 1, true) ~= nil, "nothing left to settle")
    equal(3, lot.sold)
    AHGoldDB.flipBooks = nil
end)

check("A posted listing is saved before the game confirms its item, and a foreign auction is dropped", function()
    local lot = {id=101, name="Turtle Scale", quantity=5, total=1500, target=500, listings={}, bought=0, house="Horde"}
    AHGoldDB.flipBooks = {[UnitGUID("player")]={ lot }}
    Enum.AuctionStatus = {Sold=1}
    C_AuctionHouse.HasFullOwnedAuctionResults = function() return true end
    C_AuctionHouse.GetAuctionInfoByID = function() return nil end
    NS.SetFlipSellLot(lot)
    hooks.PostCommodity({bag=0, slot=1}, 3, 2, 500)
    events.AUCTION_HOUSE_AUCTION_CREATED(8001)
    -- A reload here keeps the record: it lives in the saved lot, not in session memory.
    equal(2, lot.listings[8001].quantity)
    equal(true, lot.listings[8001].unverified)
    equal(3, NS.FlipUnlisted(lot))
    C_AuctionHouse.GetOwnedAuctions = function() return {{auctionID=8001, itemKey={itemID=101}, quantity=2}} end
    events.OWNED_AUCTIONS_UPDATED()
    equal(nil, lot.listings[8001].unverified, "confirmed by the owned auctions")
    NS.SetFlipSellLot(lot)
    hooks.PostCommodity({bag=0, slot=1}, 3, 1, 500)
    events.AUCTION_HOUSE_AUCTION_CREATED(8002)
    C_AuctionHouse.GetOwnedAuctions = function()
        return {{auctionID=8001, itemKey={itemID=101}, quantity=2}, {auctionID=8002, itemKey={itemID=999}, quantity=1}}
    end
    events.OWNED_AUCTIONS_UPDATED()
    equal(nil, lot.listings[8002], "an auction of another item is not this lot's")
    equal(3, NS.FlipUnlisted(lot))
    AHGoldDB.flipBooks = nil
end)

check("A plan never exceeds the stock a scan saw, and a rejected search does not rank first", function()
    local clock = 2000000
    GetTime = function() return clock end
    GetMoney = function() return 200000 end
    NS.Safe = function(v) return v end
    NS.Data = function() return { flips = { flipRow(1, "One unit left", 400), flipRow(2, "Plenty", 410) } } end
    NS.AuctionatorScanned({ { itemKey = { itemID = 1 }, minPrice = 300, totalQuantity = 1 },
                            { itemKey = { itemID = 2 }, minPrice = 310, totalQuantity = 40 } })
    local rows = NS.Tabs.Flip()
    equal(2, rows[1].itemID, "nine units of the second good beat one unit of the first")
    equal("1", cellOf(rows[2], "Quantity"))
    -- A searched good whose live price is above the ceiling stays visible but ranks below a buyable one.
    NS.Data = function() return { flips = { flipRow(1, "Looked cheap", 300), flipRow(2, "Still fine", 410) } } end
    NS.AuctionatorScanned({})
    clock = clock + 4000
    AuctionHouseFrameDisplayMode = { Buy = "Buy" }
    AuctionHouseFrame.SetDisplayMode = function() end
    AuctionHouseFrame.SetSearchText = function() end
    AuctionHouseFrame.SearchBar = { StartSearch = function() end }
    equal(1, NS.Tabs.Flip()[1].itemID, "by snapshot price it ranks first")
    NS.Tabs.Flip()[1].action()
    C_AuctionHouse.GetBrowseResults = function() return { { itemKey = { itemID = 1 }, minPrice = 480 } } end
    events.AUCTION_HOUSE_BROWSE_RESULTS_UPDATED()
    rows = NS.Tabs.Flip()
    equal(2, rows[1].itemID, "the live price is above the ceiling, so the other good leads")
    equal(true, rows[2].left:find("DON", 1, true) ~= nil)
    NS.ClearFlipSearch()
    NS.Data = function() return nil end
end)

check("A resale that waits behind days of cheaper stock is SLOW, not BUY", function()
    local clock = 3000000
    GetTime = function() return clock end
    GetMoney = function() return 200000 end
    NS.Safe = function(v) return v end
    -- 900 sold per day. The resale target is 500.
    NS.Data = function() return { flips = { flipRow(1, "Deep dip", 400) } } end
    AuctionHouseFrameDisplayMode = { Buy = "Buy" }
    AuctionHouseFrame.SetDisplayMode = function() end
    AuctionHouseFrame.SetSearchText = function() end
    AuctionHouseFrame.SearchBar = { StartSearch = function() end }
    NS.Tabs.Flip()[1].action()
    state.ladder = { { 400, 300 }, { 450, 2500 }, { 520, 40 } } -- 2,800 units below the target
    events.COMMODITY_SEARCH_RESULTS_UPDATED(1)
    local row = NS.Tabs.Flip()[1]
    equal(true, row.verdict:find("SLOW", 1, true) ~= nil, row.verdict)
    equal(true, row.verdict:find("3.1 days", 1, true) ~= nil, row.verdict)
    equal(true, cellOf(row, "Cheaper stock ahead"):find("2791 units", 1, true) ~= nil, cellOf(row, "Cheaper stock ahead"))
    -- With little stock below the target the same price is a BUY.
    state.ladder = { { 400, 300 }, { 520, 40 } }
    events.COMMODITY_SEARCH_RESULTS_UPDATED(1)
    row = NS.Tabs.Flip()[1]
    equal(true, row.verdict:find("BUY", 1, true) ~= nil, row.verdict)
    equal(true, cellOf(row, "Cheaper stock ahead"):find("291 units", 1, true) ~= nil)
    -- Own auctions in the ladder are not competition.
    state.ladder = { { 400, 300, 300 }, { 520, 40 } }
    events.COMMODITY_SEARCH_RESULTS_UPDATED(1)
    equal(true, cellOf(NS.Tabs.Flip()[1], "Cheaper stock ahead"):find("0 units", 1, true) ~= nil)
    NS.ClearFlipSearch()
    NS.Data = function() return nil end
end)

check("Sell lists bank goods, advises HOLD in a dip, and Post next leaves held goods alone", function()
    local clock = 4000000
    GetTime = function() return clock end
    state.slots = 2 -- items 101 and 102 in the bags, five units each
    Enum.BagIndex = { CharacterBankTab_1 = 6 }
    local bank = { { itemID = 103, stackCount = 40 }, { itemID = 101, stackCount = 7 }, { itemID = 104, stackCount = 1, isBound = true } }
    local bags = C_Container
    C_Container = {
        GetContainerNumSlots = function(bag) return bag == 6 and #bank or bags.GetContainerNumSlots(bag) end,
        GetContainerItemInfo = function(bag, slot)
            if bag == 6 then return bank[slot] end
            return bags.GetContainerItemInfo(bag, slot)
        end,
    }
    local _, before = NS.Tabs.Sell()
    equal(true, before:find("Open your bank once", 1, true) ~= nil, before)
    events.BANKFRAME_OPENED()
    events.BANKFRAME_CLOSED()
    bank[1].stackCount = 999 -- a change after the bank closed is not seen
    events.BAG_UPDATE_DELAYED()
    -- Item 102 sits in a dip under its ceiling of 420. Item 101 does not.
    NS.Data = function() return { flips = { flipRow(102, "Dipped good", 100), flipRow(101, "Normal good", 100, 50, 60) } } end
    local rows, header = NS.Tabs.Sell()
    equal(3, #rows, "two bag goods and one bank-only good, the bound one left out")
    equal(103, rows[1].itemID, "largest value first: 40 in the bank")
    equal("40", cellOf(rows[1], "In bank"))
    equal(nil, rows[1].action, "a bank-only good has no Post button")
    equal(true, rows[1].right:find("in bank", 1, true) ~= nil)
    equal(101, rows[2].itemID)
    equal("5", cellOf(rows[2], "In bags"))
    equal("7", cellOf(rows[2], "In bank"))
    equal(true, rows[2].verdict:find("SELL", 1, true) ~= nil, rows[2].verdict)
    equal(true, rows[3].verdict:find("HOLD", 1, true) ~= nil, rows[3].verdict)
    equal(true, header:find("bank", 1, true) ~= nil, header)
    -- Selecting a row asks for its live prices once.
    rows[2].onSelect()
    rows[2].onSelect()
    equal(101, state.searches[1])
    events.COMMODITY_SEARCH_RESULTS_UPDATED(101)
    events.COMMODITY_SEARCH_RESULTS_UPDATED(102)
    rows[2].onSelect()
    equal(1, #state.searches, "a repeated select waits for the answer, and a fresh ladder needs no new one")
    -- Post next posts the SELL row and never the held one.
    SlashCmdList.AHGOLD("sell")
    clickPostNext()
    clickPostNext()
    equal(2, state.postCalls)
    local held = NS.Tabs.Sell()[3]
    equal(true, held.hold)
    equal(true, held.action(), "its own Post button still posts")
    C_Container = bags
    Enum.BagIndex = nil
    AHGoldDB.bank = nil
    NS.Data = function() return nil end
    GetTime = os.clock
end)

check("The stock ahead is only judged from a whole live ladder", function()
    local clock = 7000000
    GetTime = function() return clock end
    GetMoney = function() return 200000 end
    NS.Safe = function(v) return v end
    NS.Data = function() return { flips = { flipRow(1, "Deep dip", 400) } } end
    -- A scan that saw 3,000 units on sale says nothing about how many are below the target.
    NS.AuctionatorScanned({ { itemKey = { itemID = 1 }, minPrice = 400, totalQuantity = 3000 } })
    local row = NS.Tabs.Flip()[1]
    equal(nil, row.right:find("slow", 1, true), row.right)
    equal(true, cellOf(row, "Cheaper stock ahead"):find("3000 on sale", 1, true) ~= nil)
    AuctionHouseFrameDisplayMode = { Buy = "Buy" }
    AuctionHouseFrame.SetDisplayMode = function() end
    AuctionHouseFrame.SetSearchText = function() end
    AuctionHouseFrame.SearchBar = { StartSearch = function() end }
    row.action()
    -- The first page ends below the target of 500, with more to come: no verdict yet, and more is requested.
    local more = 0
    C_AuctionHouse.HasFullCommoditySearchResults = function() return false end
    C_AuctionHouse.RequestMoreCommoditySearchResults = function() more = more + 1 end
    state.ladder = { { 400, 9 }, { 450, 20 } }
    events.COMMODITY_SEARCH_RESULTS_UPDATED(1)
    row = NS.Tabs.Flip()[1]
    equal(1, more, "asked for the next page")
    equal(true, row.verdict:find("LOADING", 1, true) ~= nil, row.verdict)
    equal(true, cellOf(row, "Cheaper stock ahead"):find("over 20 units", 1, true) ~= nil, cellOf(row, "Cheaper stock ahead"))
    -- A partial ladder that already holds days of stock is slow whatever follows.
    state.ladder = { { 400, 9 }, { 450, 2500 } }
    events.COMMODITY_SEARCH_RESULTS_UPDATED(1)
    equal(true, NS.Tabs.Flip()[1].verdict:find("SLOW", 1, true) ~= nil)
    -- A loaded page that reaches the target is enough to count.
    state.ladder = { { 400, 9 }, { 450, 20 }, { 520, 5 } }
    events.COMMODITY_SEARCH_RESULTS_UPDATED(1)
    row = NS.Tabs.Flip()[1]
    equal(true, row.verdict:find("BUY", 1, true) ~= nil, row.verdict)
    equal(true, cellOf(row, "Cheaper stock ahead"):find("20 units", 1, true) ~= nil)
    NS.ClearFlipSearch()
    NS.AuctionatorScanned({})
    clock = clock + 4000
    NS.Data = function() return nil end
end)

check("A rejected order names its real reason", function()
    local clock = 8000000
    GetTime = function() return clock end
    GetMoney = function() return 2000000 end
    NS.Safe = function(v) return v end
    NS.Data = function() return { flips = { flipRow(101, "Tiered", 300) } } end
    AuctionHouseFrameDisplayMode = { Buy = "Buy" }
    AuctionHouseFrame.SetDisplayMode = function() end
    AuctionHouseFrame.SetSearchText = function() end
    AuctionHouseFrame.SearchBar = { StartSearch = function() end }
    NS.Tabs.Flip()[1].action()
    -- Ten units at 300 and five at 600: the average of 400 is under the ceiling of 420, one step is not.
    state.ladder = { { 300, 10 }, { 600, 5 } }
    events.COMMODITY_SEARCH_RESULTS_UPDATED(101)
    hooks.StartCommoditiesPurchase(101, 15)
    events.COMMODITY_PRICE_UPDATED(400, 6000)
    local row = NS.Tabs.Flip()[1]
    equal(true, row.verdict:find("DON", 1, true) ~= nil, row.verdict)
    equal(nil, row.verdict:find("is above", 1, true), row.verdict)
    equal(true, row.verdict:find("part of this order costs more than 420", 1, true) ~= nil, row.verdict)
    hooks.CancelCommoditiesPurchase()
    NS.ClearFlipSearch()
    NS.Data = function() return nil end
end)

check("The bank is read when its slots arrive, and ended auctions are not counted as listed", function()
    Enum.BagIndex = { CharacterBankTab_1 = 6 }
    local filled = false
    local bags = C_Container
    C_Container = {
        GetContainerNumSlots = function(bag) return bag == 6 and (filled and 1 or 0) or bags.GetContainerNumSlots(bag) end,
        GetContainerItemInfo = function(bag, slot)
            if bag == 6 then return { itemID = 103, stackCount = 12 } end
            return bags.GetContainerItemInfo(bag, slot)
        end,
    }
    AHGoldDB.bank = nil
    events.BANKFRAME_OPENED()
    equal(nil, AHGoldDB.bank, "no slots yet: nothing is recorded")
    filled = true
    events.PLAYERBANKSLOTS_CHANGED()
    equal(12, AHGoldDB.bank[UnitGUID("player")].items[103])
    events.BANKFRAME_CLOSED()
    C_Container = bags
    Enum.BagIndex = nil
    AHGoldDB.bank = nil
    local lot = {id=101, name="Turtle Scale", quantity=4, total=1200, target=500, sold=1,
                 listings={[7] = {quantity=2, price=480, ended=true}, [8] = {quantity=1, price=500}}, bought=0}
    AHGoldDB.flipBooks = {[UnitGUID("player")]={ lot }}
    equal("1, 2 ended", cellOf(NS.Tabs.Backlog()[1], "Listed"))
    AHGoldDB.flipBooks = nil
end)

check("Post waits for a ladder that is still arriving, and an unanswered search is not an empty market", function()
    local clock = 9000000
    GetTime = function() return clock end
    state.sold = 31818
    -- Only the first page is in: 13 cheap units. The real level may be on the next page.
    C_AuctionHouse.HasFullCommoditySearchResults = function() return false end
    C_AuctionHouse.RequestMoreCommoditySearchResults = function() end
    state.ladder = { { 102, 13 } }
    events.COMMODITY_SEARCH_RESULTS_UPDATED(101)
    local row = NS.Tabs.Sell()[1]
    local ok, stop = row.action()
    equal(false, ok)
    equal(true, stop)
    equal(0, state.postCalls, "no post from an unsettled ladder")
    equal(true, (messages[#messages] or ""):find("still arriving", 1, true) ~= nil)
    -- The next page shows the block at 115: now the level is proven even though more pages follow.
    state.ladder = { { 102, 13 }, { 115, 8331 } }
    events.COMMODITY_SEARCH_RESULTS_UPDATED(101)
    equal(true, NS.Tabs.Sell()[1].action())
    equal(115, state.lastUnitPrice)
    -- An update that fires before the client holds the answer is not "nobody sells it".
    clock = clock + 1000
    C_AuctionHouse.HasFullCommoditySearchResults = nil
    C_AuctionHouse.HasSearchResults = function() return false end
    state.ladder = {}
    events.COMMODITY_SEARCH_RESULTS_UPDATED(101)
    row = NS.Tabs.Sell()[1]
    equal(nil, row.verdict:find("NO LISTINGS", 1, true), row.verdict)
    equal(false, (row.action()))
    equal(101, state.searches[#state.searches], "the lookup is retried")
    -- A real empty answer shows as such.
    C_AuctionHouse.HasSearchResults = function() return true end
    events.COMMODITY_SEARCH_RESULTS_UPDATED(101)
    row = NS.Tabs.Sell()[1]
    equal(true, row.verdict:find("NO LISTINGS", 1, true) ~= nil, row.verdict)
    -- A ladder longer than the local limit is not whole.
    C_AuctionHouse.HasSearchResults = nil
    C_AuctionHouse.GetNumCommoditySearchResults = function() return 2001 end
    C_AuctionHouse.GetCommoditySearchResultInfo = function(_, i) return { unitPrice = 100 + i, quantity = 1 } end
    clock = clock + 1000
    NS.Data = function() return { flips = { flipRow(101, "Long ladder", 100, 5000, 6000) } } end
    AHGoldDB.flipBooks = {[UnitGUID("player")]={ {id=101, name="Lot", quantity=1, total=100, target=6000, listings={}, bought=0, house="Horde"} }}
    events.COMMODITY_SEARCH_RESULTS_UPDATED(101)
    equal(true, cellOf(NS.Tabs.Backlog()[1], "Cheaper stock ahead"):find("over 2000 units", 1, true) ~= nil,
        cellOf(NS.Tabs.Backlog()[1], "Cheaper stock ahead"))
    AHGoldDB.flipBooks = nil
    NS.Data = function() return nil end
    GetTime = os.clock
end)

check("A provisional hold still fetches its live price, own auctions are not buyable, the outlook names its price", function()
    local clock = 9500000
    GetTime = function() return clock end
    GetMoney = function() return 200000 end
    NS.Safe = function(v) return v end
    -- Snapshot price 100 under a ceiling of 120 draws HOLD, but nobody has looked at live prices yet.
    NS.Data = function() return { flips = { flipRow(101, "Held on paper", 100, 120, 150) } } end
    SlashCmdList.AHGOLD("sell")
    local row = NS.Tabs.Sell()[1]
    equal(true, row.hold)
    equal(false, row.holdLive)
    clickPostNext()
    equal(101, state.searches[1], "Post next asked for the live price")
    equal(0, state.postCalls)
    -- Live it is 200, above the ceiling: no hold, and the batch posts.
    state.ladder = { { 200, 500 } }
    events.COMMODITY_SEARCH_RESULTS_UPDATED(101)
    clickPostNext()
    equal(1, state.postCalls)
    equal(200, state.lastUnitPrice)
    -- A flip whose cheapest step is all your own stock: nothing to buy there.
    NS.Data = function() return { flips = { flipRow(7, "Own stock", 400) } } end
    AuctionHouseFrameDisplayMode = { Buy = "Buy" }
    AuctionHouseFrame.SetDisplayMode = function() end
    AuctionHouseFrame.SetSearchText = function() end
    AuctionHouseFrame.SearchBar = { StartSearch = function() end }
    NS.Tabs.Flip()[1].action()
    state.ladder = { { 400, 10, 10 }, { 450, 1805 } }
    events.COMMODITY_SEARCH_RESULTS_UPDATED(7)
    row = NS.Tabs.Flip()[1]
    equal(true, row.verdict:find("DON", 1, true) ~= nil, row.verdict)
    equal(true, cellOf(row, "Price now"):find("450", 1, true) ~= nil, "the first price someone else sells at")
    NS.ClearFlipSearch()
    -- The outlook warning is about the snapshot price: a 24h guess of 330 is above the snapshot 300.
    local rising = flipRow(8, "Rising", 300)
    rising[18] = 330
    NS.ValidForecast = function() return true end
    NS.Data = function() return { flips = { rising } } end
    equal(nil, NS.Tabs.Flip()[1].note:find("similar dips", 1, true))
    rising[18] = 250
    equal(true, NS.Tabs.Flip()[1].note:find("At the snapshot price of 300, similar dips were still near 250", 1, true) ~= nil,
        NS.Tabs.Flip()[1].note)
    local money = NS.Money
    NS.Money = function(copper) return tostring(copper) .. "|cffeda55fc|r" end
    equal(true, NS.Tabs.Flip()[1].note:find("300|cffeda55fc|r|cffffc952, similar dips", 1, true) ~= nil, NS.Tabs.Flip()[1].note)
    NS.Money = money
    NS.Data = function() return nil end
    GetTime = os.clock
end)

check("Search drops a remembered ladder, and an empty market is settled without a loop", function()
    local clock = 11000000
    GetTime = function() return clock end
    GetMoney = function() return 200000 end
    NS.Safe = function(v) return v end
    NS.Data = function() return { flips = { flipRow(9, "Cached", 400) } } end
    AuctionHouseFrameDisplayMode = { Buy = "Buy" }
    AuctionHouseFrame.SetDisplayMode = function() end
    AuctionHouseFrame.SetSearchText = function() end
    AuctionHouseFrame.SearchBar = { StartSearch = function() end }
    -- A ladder from two minutes ago says 400, under the ceiling of 420.
    state.ladder = { { 400, 50 }, { 520, 5 } }
    events.COMMODITY_SEARCH_RESULTS_UPDATED(9)
    clock = clock + 120
    -- Search must not answer from it. The browse now shows 480.
    NS.Tabs.Flip()[1].action()
    C_AuctionHouse.GetBrowseResults = function() return { { itemKey = { itemID = 9 }, minPrice = 480 } } end
    events.AUCTION_HOUSE_BROWSE_RESULTS_UPDATED()
    local row = NS.Tabs.Flip()[1]
    equal(true, row.verdict:find("DON", 1, true) ~= nil, row.verdict)
    equal(9, state.searches[1], "a new ladder was requested")
    NS.ClearFlipSearch()
    -- Empty answers: the game may report "no results" both before the answer and for an empty market.
    C_AuctionHouse.HasSearchResults = function() return false end
    C_AuctionHouse.GetBrowseResults = nil
    NS.Data = function() return nil end
    clock = clock + 1000
    state.ladder = {}
    SlashCmdList.AHGOLD("sell")
    local sell = NS.Tabs.Sell()[1]
    local before = #state.searches
    equal(false, (sell.action()))
    events.COMMODITY_SEARCH_RESULTS_UPDATED(101)
    equal(nil, NS.Tabs.Sell()[1].verdict:find("NO LISTINGS", 1, true), "one empty answer is not proof yet")
    clock = clock + 10
    equal(false, (NS.Tabs.Sell()[1].action()))
    events.COMMODITY_SEARCH_RESULTS_UPDATED(101)
    sell = NS.Tabs.Sell()[1]
    equal(true, sell.verdict:find("NO LISTINGS", 1, true) ~= nil, sell.verdict)
    equal(2, #state.searches - before, "two questions, then it is settled")
    equal("none on sale", cellOf(sell, "Lowest now"))
    equal(nil, sell.action, "nothing to post at")
    -- NO LISTINGS wins over a HOLD that old prices would suggest.
    NS.Data = function() return { flips = { flipRow(101, "Sold out", 100, 120, 150) } } end
    equal(true, NS.Tabs.Sell()[1].verdict:find("NO LISTINGS", 1, true) ~= nil)
    NS.Data = function() return nil end
    GetTime = os.clock
end)

check("A dropped page request is retried, and a capped ladder still gives a price", function()
    local clock = 12000000
    GetTime = function() return clock end
    state.sold = 31818
    local ready, more = false, 0
    C_AuctionHouse.IsThrottledMessageSystemReady = function() return ready end
    C_AuctionHouse.HasFullCommoditySearchResults = function() return false end
    C_AuctionHouse.RequestMoreCommoditySearchResults = function() more = more + 1 end
    state.ladder = { { 102, 13 } }
    events.COMMODITY_SEARCH_RESULTS_UPDATED(101)
    equal(0, more, "the auction house was busy: no page request went out")
    ready = true
    local row = NS.Tabs.Sell()[1]
    equal(false, (row.action()))
    equal(1, more, "Post asked for the next page again")
    equal(0, state.postCalls)
    equal(false, (row.action()))
    equal(1, more, "and not twice while that answer is on its way")
    -- A ladder cut off at the local limit can never be whole. Its price still counts.
    C_AuctionHouse.GetNumCommoditySearchResults = function() return 2500 end
    C_AuctionHouse.GetCommoditySearchResultInfo = function(_, i) return { unitPrice = 100, quantity = 0 } end
    clock = clock + 1000
    events.COMMODITY_SEARCH_RESULTS_UPDATED(101)
    equal(true, NS.Tabs.Sell()[1].action())
    equal(100, state.lastUnitPrice)
    C_AuctionHouse.IsThrottledMessageSystemReady = function() return true end
    GetTime = os.clock
end)

check("An old empty answer does not settle a new question, and a sold-out Search says so", function()
    local clock = 13000000
    GetTime = function() return clock end
    GetMoney = function() return 200000 end
    NS.Safe = function(v) return v end
    C_AuctionHouse.HasSearchResults = function() return false end
    state.ladder = {}
    SlashCmdList.AHGOLD("sell")
    -- One premature empty update, then nothing for a minute.
    events.COMMODITY_SEARCH_RESULTS_UPDATED(101)
    clock = clock + 60
    -- A new question gets one premature empty update too. That is still only one answer to this question.
    events.COMMODITY_SEARCH_RESULTS_UPDATED(101)
    equal(nil, NS.Tabs.Sell()[1].verdict:find("NO LISTINGS", 1, true), "the count from a minute ago is not reused")
    -- Closing the auction house forgets the count as well.
    events.AUCTION_HOUSE_CLOSED()
    events.COMMODITY_SEARCH_RESULTS_UPDATED(101)
    equal(nil, NS.Tabs.Sell()[1].verdict:find("NO LISTINGS", 1, true))
    -- A settled empty market is whole even when the game's "full results" flag says no: no page is requested.
    local more = 0
    C_AuctionHouse.HasFullCommoditySearchResults = function() return false end
    C_AuctionHouse.RequestMoreCommoditySearchResults = function() more = more + 1 end
    events.COMMODITY_SEARCH_RESULTS_UPDATED(101)
    equal(true, NS.Tabs.Sell()[1].verdict:find("NO LISTINGS", 1, true) ~= nil)
    equal(0, more)
    -- A Backlog lot of that good shows the answer too.
    AHGoldDB.flipBooks = {[UnitGUID("player")]={ {id=101, name="Lot", quantity=1, total=100, target=500, listings={}, bought=0, house="Horde"} }}
    equal("0 units, none on sale", cellOf(NS.Tabs.Backlog()[1], "Cheaper stock ahead"))
    AHGoldDB.flipBooks = nil
    -- A Search whose listing sold out between the summary and the ladder ends with "no live listing".
    C_AuctionHouse.HasFullCommoditySearchResults = nil
    NS.Data = function() return { flips = { flipRow(5, "Gone", 400) } } end
    AuctionHouseFrameDisplayMode = { Buy = "Buy" }
    AuctionHouseFrame.SetDisplayMode = function() end
    AuctionHouseFrame.SetSearchText = function() end
    AuctionHouseFrame.SearchBar = { StartSearch = function() end }
    NS.Tabs.Flip()[1].action()
    C_AuctionHouse.GetBrowseResults = function() return { { itemKey = { itemID = 5 }, minPrice = 400, totalQuantity = 3 } } end
    events.AUCTION_HOUSE_BROWSE_RESULTS_UPDATED()
    C_AuctionHouse.HasSearchResults = function() return true end
    events.COMMODITY_SEARCH_RESULTS_UPDATED(5)
    local row = NS.Tabs.Flip()[1]
    equal(true, row.verdict:find("No live listing found", 1, true) ~= nil, row.verdict)
    NS.ClearFlipSearch()
    C_AuctionHouse.GetBrowseResults = nil
    -- A busy auction house is named as such.
    clock = clock + 1000
    NS.Data = function() return nil end
    state.ladder = { { 100, 50 } }
    C_AuctionHouse.IsThrottledMessageSystemReady = function() return false end
    local ok = NS.Tabs.Sell()[1].action()
    equal(false, ok)
    equal(true, (messages[#messages] or ""):find("busy", 1, true) ~= nil, messages[#messages])
    C_AuctionHouse.IsThrottledMessageSystemReady = function() return true end
    GetTime = os.clock
end)

check("/ahg backlog asks the game for the current owned auctions", function()
    local queries = 0
    C_AuctionHouse.QueryOwnedAuctions = function() queries = queries + 1 end
    SlashCmdList.AHGOLD("backlog")
    equal(1, queries)
    SlashCmdList.AHGOLD("flip")
    equal(1, queries)
    C_AuctionHouse.QueryOwnedAuctions = nil
end)

check("Only a completed Auctionator scan refreshes the Flip prices", function()
    local listener, events, updates = nil, nil, 0
    Auctionator = {
        API = { v1 = { RegisterForDBUpdate = function() updates = updates + 1 end,
                       GetAuctionPriceByItemID = function() return 1 end, GetAuctionAgeByItemID = function() return 0 end } },
        IncrementalScan = { Events = { ScanComplete = "scan_complete", PricesProcessed = "prices_processed" } },
        EventBus = { Register = function(_, l, e) listener, events = l, e end },
    }
    C_Timer = { After = function(_, callback) callback() end }
    local clock = 500000
    GetTime = function() return clock end
    GetMoney = function() return 200000 end
    NS.Data = function() return { flips = { flipRow(3, "Scan bargain", 470) } } end
    SlashCmdList.AHGOLD("flip")
    equal("scan_complete", events and events[1], "listens for the completed scan only")
    equal(1, #events)
    equal(0, #NS.Tabs.Flip(), "the cached Auctionator price alone lists nothing")
    listener:ReceiveEvent("scan_complete", { { itemKey = { itemID = 3 }, minPrice = 300, totalQuantity = 4 } })
    equal(3, NS.Tabs.Flip()[1].itemID)
    Auctionator = nil
    NS.Data = function() return nil end
end)

check("Backlog reports realised profit from recorded sale prices", function()
    AHGoldDB.flipBooks = {[UnitGUID("player")]={ {id=101, name="Turtle Scale", quantity=4, total=1200, target=500, sold=2, proceeds=900, listings={}, bought=0} }}
    local _, header = NS.Tabs.Backlog()
    equal(true, header:find("Sold 2 units for 255", 1, true) ~= nil, header)
    equal(true, header:find("600", 1, true) ~= nil, header)
end)

if failures > 0 then
    print(failures .. " test(s) failed")
    os.exit(1)
end
print("all Sell tests passed")
