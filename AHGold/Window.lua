local _, NS = ...

local ROW_HEIGHT = 38
local WIDTH, HEIGHT = 900, 565
local current, rows, offset = "Sell", {}, 0

local win = CreateFrame("Frame", "AHGoldWindow", UIParent, "BackdropTemplate")
win:SetSize(WIDTH, HEIGHT)
win:SetPoint("CENTER", UIParent, "CENTER", 120, 0)
win:SetFrameStrata("HIGH")
win:SetBackdrop({ bgFile = "Interface\\Buttons\\WHITE8x8", edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
    edgeSize = 14, insets = { left = 3, right = 3, top = 3, bottom = 3 } })
win:SetBackdropColor(0.05, 0.05, 0.07, 0.95)
win:SetBackdropBorderColor(0.8, 0.65, 0.1)
win:SetMovable(true)
win:EnableMouse(true)
win:EnableMouseWheel(true)
win:RegisterForDrag("LeftButton")
win:SetScript("OnDragStart", win.StartMoving)
local function saveGeometry()
    win:StopMovingOrSizing()
    if AHGoldDB then
        local x, y = win:GetCenter()
        if x and y then
            AHGoldDB.window = {width = win:GetWidth(), height = win:GetHeight(),
                x = x - UIParent:GetWidth()/2, y = y - UIParent:GetHeight()/2}
        end
    end
end
win:SetScript("OnDragStop", saveGeometry)
win:SetResizable(true)
local grip = CreateFrame("Button", nil, win)
grip:SetSize(22, 22)
grip:SetPoint("BOTTOMRIGHT", -2, 2)
grip:SetNormalTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Up")
grip:SetScript("OnMouseDown", function(_, mouse) if mouse == "LeftButton" then win:StartSizing("BOTTOMRIGHT") end end)
grip:SetScript("OnMouseUp", function(_, mouse) if mouse == "LeftButton" then saveGeometry() end end)
win:SetClampedToScreen(true)
win:Hide()
table.insert(UISpecialFrames, "AHGoldWindow")

local title = win:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
title:SetPoint("TOPLEFT", 12, -10)
title:SetText("|cffffd700AH|rGold")

local close = CreateFrame("Button", nil, win, "UIPanelCloseButton")
close:SetPoint("TOPRIGHT", 0, 0)

local header = win:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
header:SetPoint("TOPLEFT", 12, -62)
header:SetWidth(WIDTH - 24)
header:SetJustifyH("LEFT")

local function button(text, width, onClick)
    local b = CreateFrame("Button", nil, win, "UIPanelButtonTemplate")
    b:SetSize(width, 22)
    b:SetText(text)
    b:SetScript("OnClick", onClick)
    return b
end

-- Auctionator exposes prices through API v1. Its own scan button selects the
-- user's configured scanner and handles scan-in-progress and cooldown messages.
local function auctionatorAPI()
    return Auctionator and Auctionator.API and Auctionator.API.v1
end

local function auctionatorReference(id)
    local api = auctionatorAPI()
    if not id or not api or not api.GetAuctionPriceByItemID then return nil end
    local price = api.GetAuctionPriceByItemID("AHGold", id)
    if not price or price <= 0 then return "Auctionator: no cached price for this item." end
    local age = api.GetAuctionAgeByItemID and api.GetAuctionAgeByItemID("AHGold", id)
    local seen = age == 0 and "today" or (age and (age .. "d ago") or "age unknown")
    return "Auctionator cached: " .. NS.Money(price) .. " each (" .. seen .. ")"
end

local scan = button("Auctionator Scan", 124, function()
    local ah = AuctionHouseFrame
    if not ah or not ah:IsShown() then return NS.Print("open the auction house to scan") end
    if ah.BuyDialog and ah.BuyDialog:IsShown() then return NS.Print("finish or cancel the current purchase first") end
    local config = ah.AuctionatorConfigFrame or AuctionatorConfigFrame
    local native = config and config.ScanButton
    if not native or not native.OnClick then return NS.Print("use Full Scan in the Auctionator tab on this version") end
    if native.IsEnabled and not native:IsEnabled() then return NS.Print("Auctionator scan is currently unavailable") end
    NS.ClearFlipSearch()
    NS.RefreshFlip()
    native:OnClick()
end)
scan:SetPoint("LEFT", title, "RIGHT", 18, 0)
local subscribed, scanHooked = false, false

local Refresh
local selected = {}
local flipMode = "Buy"

local tabButtons, last = {}, nil
for _, name in ipairs({ "Flip", "Sell", "Craft", "Farm" }) do
    local b = button(name, 70, function()
        current, offset = name, 0
        Refresh()
    end)
    if last then b:SetPoint("LEFT", last, "RIGHT", 4, 0) else b:SetPoint("TOPLEFT", 10, -34) end
    tabButtons[name], last = b, b
end

-- One click here is one auction. The handler calls the post directly so the click reaches the game.
local postNext = button("Post next", 90, function()
    local attempted = false
    for _, row in ipairs(rows) do
        -- A good on hold is only posted by its own Post button, never by the batch.
        -- Only a hold confirmed by live prices is skipped. A provisional one still fetches its price,
        -- and the row's own check then keeps the batch from selling into a dip.
        if row.action and not (row.hold and row.holdLive) then
            attempted = true
            local handled, stop = row.action(true)
            if handled or stop then return end
        end
    end
    NS.Print(attempted and "nothing could be posted" or "nothing to post")
end)
postNext:SetPoint("TOPRIGHT", -34, -34)

local filter = button("Filter", 90, function()
    if current == "Farm" then AHGoldDB.zoneOnly = not AHGoldDB.zoneOnly end
    if current == "Craft" then AHGoldDB.mineOnly = not AHGoldDB.mineOnly end
    offset = 0
    Refresh()
end)
filter:SetPoint("TOPRIGHT", -34, -34)

local reset = button("Reset tracker", 100, function()
    NS.ResetSession()
    Refresh()
end)
reset:SetPoint("RIGHT", filter, "LEFT", -4, 0)

local function setFlipMode(mode)
    flipMode, offset = mode, 0
    if mode == "Backlog" and AuctionHouseFrame and AuctionHouseFrame:IsShown() and C_AuctionHouse.QueryOwnedAuctions then
        C_AuctionHouse.QueryOwnedAuctions({})
    end
    Refresh()
end
local flipBuy = button("Buy", 58, function() setFlipMode("Buy") end)
local backlog = button("Backlog", 80, function() setFlipMode("Backlog") end)
backlog:SetPoint("TOPRIGHT", -34, -34)
flipBuy:SetPoint("RIGHT", backlog, "LEFT", -4, 0)

local list = CreateFrame("Frame", nil, win)
list:SetPoint("TOPLEFT", 12, -86)
local divider = win:CreateTexture(nil, "BACKGROUND")
divider:SetColorTexture(0.35, 0.36, 0.39, 0.8)
divider:SetWidth(1)
divider:SetPoint("TOPLEFT", list, "TOPRIGHT", 18, 0)
divider:SetPoint("BOTTOMLEFT", list, "BOTTOMRIGHT", 18, 0)

local slider = CreateFrame("Slider", nil, win)
slider:SetPoint("TOPLEFT", list, "TOPRIGHT", 2, -2)
slider:SetPoint("BOTTOMLEFT", list, "BOTTOMRIGHT", 2, 2)
slider:SetWidth(12)
slider:SetOrientation("VERTICAL")
slider:SetValueStep(1)
slider:SetObeyStepOnDrag(true)
local rail = slider:CreateTexture(nil, "BACKGROUND")
rail:SetAllPoints()
rail:SetColorTexture(0.17, 0.18, 0.2, 1)
local thumb = slider:CreateTexture(nil, "ARTWORK")
thumb:SetSize(10, 30)
thumb:SetColorTexture(0.54, 0.52, 0.43, 1)
slider:SetThumbTexture(thumb)

local panel = CreateFrame("Frame", nil, win)
panel:SetPoint("TOPLEFT", list, "TOPRIGHT", 32, 0)
panel:SetPoint("BOTTOMRIGHT", -16, 22)
local heading = panel:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
heading:SetPoint("TOPLEFT")
heading:SetJustifyH("LEFT")
heading:SetWordWrap(false)
local action = button("Search", 90, function() end)
action:ClearAllPoints()
action:SetPoint("TOPRIGHT", panel)
heading:SetPoint("RIGHT", action, "LEFT", -8, 0)
local scroll = CreateFrame("ScrollFrame", "AHGoldDetailScroll", panel, "UIPanelScrollFrameTemplate")
scroll:SetPoint("TOPLEFT", 0, -32)
scroll:SetPoint("BOTTOMRIGHT", -22, 0)
local content = CreateFrame("Frame", nil, scroll)
scroll:SetScrollChild(content)
local chart = NS.CreatePriceChart(content)
chart:SetPoint("TOPLEFT", 0, -20)
local legend = content:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
legend:SetPoint("TOPLEFT")
legend:SetJustifyH("LEFT")
local body = content:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
body:SetJustifyH("LEFT")
body:SetJustifyV("TOP")
body:SetSpacing(3)
-- A trade row shows one verdict line and a two-column table of label and value pairs.
local verdict = content:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
verdict:SetPoint("TOPLEFT")
verdict:SetJustifyH("LEFT")
verdict:SetWordWrap(false)
local CELL_HEIGHT = 20
local cells = {}
local function cell(i)
    if not cells[i] then
        local label = content:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
        local value = content:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
        label:SetJustifyH("LEFT")
        value:SetJustifyH("RIGHT")
        label:SetWordWrap(false)
        value:SetWordWrap(false)
        cells[i] = { label = label, value = value }
    end
    return cells[i]
end

local lines, view, chosen = {}, nil, nil
local visible, maxOffset, detailKey = 1, 0, nil
local function drawDetails(row)
    chosen = row
    local key = row and (row.key or row.left)
    if key ~= detailKey then scroll:SetVerticalScroll(0); detailKey = key end
    heading:SetPoint("RIGHT", row and row.action and action or panel, row and row.action and "LEFT" or "RIGHT", -8, 0)
    heading:SetText(row and (row.title or row.left) or "")
    action:SetShown(row ~= nil and row.action ~= nil)
    action:SetText(row and row.actionText or "")
    local history = row and row.history
    local width = math.max(80, win:GetWidth() - list:GetWidth() - 12 - 32 - 16 - 22)
    content:SetWidth(width)
    local height = 0
    local grid = row and row.cells
    verdict:SetShown(grid and row.verdict ~= nil or false)
    if grid and row.verdict then
        verdict:SetWidth(width)
        verdict:SetText(row.verdict)
        height = 28
    end
    local hasGraph = history and #history > 0
    chart:SetShown(hasGraph and true or false)
    legend:SetShown(hasGraph and true or false)
    if hasGraph then
        local f = row.forecast or {}
        -- A Backlog lot keeps the history of its purchase day, and each horizon is drawn only when supported.
        local six, day = NS.ValidForecast(f, 12, 20), NS.ValidForecast(f, 16, 21)
        local horizons = six and day and "+6h and +24h" or (six and "+6h") or (day and "+24h")
        legend:SetText("|cff40d4d8Lowest price, 24h before the snapshot|r"
            .. (horizons and ("     |cffffc952History's guess for " .. horizons .. "|r") or ""))
        legend:ClearAllPoints()
        legend:SetPoint("TOPLEFT", 0, -height)
        chart:ClearAllPoints()
        chart:SetPoint("TOPLEFT", 0, -(height + 20))
        chart:SetSize(width, math.min(175, math.max(110, math.floor(win:GetHeight()*0.26))))
        chart:Draw(history, f)
        height = height + 32 + chart:GetHeight()
    end
    local used = 0
    if grid then
        local columns = width >= 440 and 2 or 1
        local span = math.floor(width / columns)
        local labelWidth = math.floor(span * 0.42)
        for i, pair in ipairs(grid) do
            local c, column, line = cell(i), (i - 1) % columns, math.floor((i - 1) / columns)
            c.label:ClearAllPoints()
            c.label:SetPoint("TOPLEFT", content, "TOPLEFT", column * span, -(height + line * CELL_HEIGHT))
            c.label:SetWidth(labelWidth)
            c.value:ClearAllPoints()
            c.value:SetPoint("TOPLEFT", content, "TOPLEFT", column * span + labelWidth, -(height + line * CELL_HEIGHT))
            c.value:SetWidth(span - labelWidth - 18)
            c.label:SetText(pair[1])
            c.value:SetText(tostring(pair[2]))
            c.label:Show()
            c.value:Show()
            used = i
        end
        height = height + math.ceil(#grid / columns) * CELL_HEIGHT + 10
    end
    for i = used + 1, #cells do
        cells[i].label:Hide()
        cells[i].value:Hide()
    end
    body:ClearAllPoints()
    body:SetPoint("TOPLEFT", 0, -height)
    body:SetWidth(width)
    local text = ""
    if grid then
        -- Under a table only the short note and Auctionator's remembered price remain. Plain parts are grey,
        -- and a part that brings its own colour keeps it.
        local reference = auctionatorReference(row.itemID)
        local note = row.note or ""
        if note ~= "" and note:sub(1, 2) ~= "|c" then note = "|cff999999" .. note .. "|r" end
        -- The money formatter closes its own colours, so grey is reopened after each of them.
        text = note .. (reference and ((note ~= "" and "\n" or "") .. "|cff999999"
            .. reference:gsub("|r", "|r|cff999999") .. "|r") or "")
    elseif row then
        text = (row.right or "") .. "\n\n" .. (row.tip or "")
    end
    body:SetText(text)
    content:SetHeight(math.max(1, height + body:GetStringHeight() + 8))
end

action:SetScript("OnClick", function()
    if chosen and chosen.action then chosen.action() end
end)

local renderList
local function makeLine(i)
    local line = CreateFrame("Button", nil, list)
    line:SetPoint("TOPLEFT", 0, -(i-1)*ROW_HEIGHT)
    line:SetPoint("TOPRIGHT", 0, -(i-1)*ROW_HEIGHT)
    line:SetHeight(ROW_HEIGHT-1)
    line:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight")
    line.fill = line:CreateTexture(nil, "BACKGROUND")
    line.fill:SetAllPoints()
    line.icon = line:CreateTexture(nil, "ARTWORK")
    line.icon:SetSize(28, 28)
    line.icon:SetPoint("LEFT", 4, 0)
    line.left = line:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    line.left:SetPoint("TOPLEFT", 38, -3)
    line.left:SetPoint("TOPRIGHT", -4, -3)
    line.right = line:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    line.right:SetPoint("BOTTOMLEFT", 38, 4)
    line.right:SetPoint("BOTTOMRIGHT", -4, 4)
    for _, text in ipairs({line.left, line.right}) do text:SetJustifyH("LEFT"); text:SetWordWrap(false) end
    line:SetScript("OnClick", function(self)
        if self.row then
            selected[view] = self.row.key or self.row.left
            -- Selecting a good asks the auction house for its live prices. The table fills in when they arrive.
            if self.row.onSelect then self.row.onSelect() end
            drawDetails(self.row)
            renderList()
        end
    end)
    line:EnableMouseWheel(true)
    line:SetScript("OnMouseWheel", function(_, delta) slider:SetValue(offset - delta*3) end)
    return line
end

renderList = function()
    for i = 1, math.max(#lines, visible) do
        lines[i] = lines[i] or makeLine(i)
        local line = lines[i]
        local row = i <= visible and rows[offset+i]
        line.row = row
        line:SetShown(row and true or false)
        if row then
            line.left:SetText(row.left)
            line.right:SetText(row.right)
            local getIcon = C_Item and C_Item.GetItemIconByID or GetItemIcon
            local icon = row.itemID and getIcon and getIcon(row.itemID)
            line.icon:SetTexture(icon or (row.itemID and 134400 or "Interface\\Icons\\Ability_Hunter_BeastCall"))
            if row == chosen then line.fill:SetColorTexture(0.32, 0.25, 0.12, 0.95)
            else line.fill:SetColorTexture(0.12, 0.14, 0.15, i%2 == 0 and 0.7 or 0.4) end
        end
    end
end
local syncingSlider
slider:SetScript("OnValueChanged", function(_, value)
    if syncingSlider then return end
    offset = math.max(0, math.min(maxOffset, math.floor(value+0.5)))
    renderList()
end)
win:SetScript("OnMouseWheel", function(_, delta) slider:SetValue(offset-delta*3) end)

local function reflow()
    if not view or not win:IsShown() then return end
    local w, h = win:GetWidth(), win:GetHeight()
    header:SetWidth(w-24)
    local top = math.max(84, 66 + header:GetStringHeight())
    list:SetPoint("TOPLEFT", 12, -top)
    list:SetSize(math.floor(w*0.36), math.max(ROW_HEIGHT, h-top-22))
    visible = math.max(1, math.floor(list:GetHeight()/ROW_HEIGHT))
    maxOffset = math.max(0, #rows-visible)
    local requestedOffset = math.max(0, math.min(offset, maxOffset))
    syncingSlider = true
    slider:SetMinMaxValues(0, math.max(1, maxOffset))
    offset = requestedOffset
    slider:SetValue(requestedOffset)
    syncingSlider = false
    slider:SetShown(maxOffset > 0)
    local pick = rows[1]
    for _, row in ipairs(rows) do
        if selected[view] == (row.key or row.left) then pick = row; break end
    end
    selected[view] = pick and (pick.key or pick.left)
    drawDetails(pick)
    renderList()
end

Refresh = function()
    if not win:IsShown() then return end
    local api = auctionatorAPI()
    if not subscribed and api and api.RegisterForDBUpdate then
        subscribed = true
        -- This callback also fires after an ordinary search, so it only refreshes the cached reference price.
        api.RegisterForDBUpdate("AHGold", function()
            -- Let all of Auctionator's database handlers finish this event first.
            C_Timer.After(0, function()
                if win:IsShown() and (view == "Flip" or view == "Backlog" or view == "Sell") then drawDetails(chosen) end
            end)
        end)
    end
    -- Only a completed summary scan carries the full list of what is on sale, with its prices.
    local bus = Auctionator and Auctionator.EventBus
    local scanEvents = Auctionator and Auctionator.IncrementalScan and Auctionator.IncrementalScan.Events
    if not scanHooked and bus and bus.Register and scanEvents and scanEvents.ScanComplete then
        scanHooked = true
        bus:Register({ ReceiveEvent = function(_, _, results)
            NS.AuctionatorScanned(results)
            C_Timer.After(0, function()
                if win:IsShown() and (view == "Flip" or view == "Sell") then Refresh() end
            end)
        end }, { scanEvents.ScanComplete })
    end
    -- Farm and Craft are parked while the owner only flips: /ahg extras brings them back.
    local extras = AHGoldDB and AHGoldDB.extras and true or false
    if not extras and (current == "Craft" or current == "Farm") then current = "Flip" end
    tabButtons.Craft:SetShown(extras)
    tabButtons.Farm:SetShown(extras)
    scan:SetShown(api ~= nil and (current == "Flip" or current == "Sell"))
    scan:SetEnabled(AuctionHouseFrame and AuctionHouseFrame:IsShown() or false)
    local previous = view
    view = current == "Flip" and flipMode == "Backlog" and "Backlog" or current
    local text
    rows, text = NS.Tabs[view]()
    if previous ~= view then detailKey = nil end
    header:SetText(text)
    reflow()
    flipBuy:SetShown(current == "Flip")
    backlog:SetShown(current == "Flip")
    flipBuy:SetEnabled(flipMode ~= "Buy")
    backlog:SetEnabled(flipMode ~= "Backlog")
    for name,b in pairs(tabButtons) do b:SetEnabled(name ~= current) end
    postNext:SetShown(current == "Sell")
    filter:SetShown(current == "Craft" or current == "Farm")
    reset:SetShown(current == "Farm")
    if current == "Farm" then filter:SetText(AHGoldDB.zoneOnly and "This zone" or "All zones") end
    if current == "Craft" then filter:SetText(AHGoldDB.mineOnly and "Mine" or "All") end
end

function NS.RefreshFarm() if current == "Farm" then Refresh() end end
win:SetScript("OnSizeChanged", reflow)
local function updateBounds()
    local sw, sh = UIParent:GetWidth(), UIParent:GetHeight()
    win:SetResizeBounds(math.min(640, sw), math.min(370, sh), sw, sh)
end
NS.On("DISPLAY_SIZE_CHANGED", updateBounds)
NS.On("UI_SCALE_CHANGED", updateBounds)
local restored = false
win:SetScript("OnShow", function()
    if not restored then
        restored = true
        -- Scan and snapshot prices expire by the clock, so an open Flip list is rebuilt every minute.
        if C_Timer and C_Timer.NewTicker then
            C_Timer.NewTicker(60, function()
                if win:IsShown() and (view == "Flip" or view == "Sell" or view == "Backlog") then Refresh() end
            end)
        end
        local sw, sh = UIParent:GetWidth(), UIParent:GetHeight()
        local minW, minH = math.min(640, sw), math.min(370, sh)
        updateBounds()
        local geometry = AHGoldDB and AHGoldDB.window or {}
        win:SetSize(math.max(minW, math.min(sw, geometry.width or WIDTH)), math.max(minH, math.min(sh, geometry.height or HEIGHT)))
        if geometry.x and geometry.y then
            win:ClearAllPoints()
            win:SetPoint("CENTER", UIParent, "CENTER", geometry.x, geometry.y)
        end
    end
    Refresh()
end)
local function open(tab)
    current, offset = tab or current, 0
    if win:IsShown() then Refresh() else win:Show() end
end

NS.On("PLAYER_MONEY", function() NS.RefreshFlip() end)
NS.On("BAG_UPDATE_DELAYED", function()
    NS.BankChanged()
    if current == "Sell" or (current == "Flip" and flipMode == "Backlog") then Refresh() end
end)
NS.On("AUCTION_HOUSE_SHOW", function() open("Flip") end)
function NS.RefreshFlip()
    if current == "Flip" then Refresh() end
end
function NS.RefreshSell()
    if current == "Sell" then Refresh() end
end
local function updateFlipPrices()
    if NS.FlipBrowseUpdated() then NS.RefreshFlip() end
end
local function updateFlipBook(id)
    NS.FlipBookUpdated(id)
    -- Sell and Backlog show the live price ladder too.
    if current == "Flip" or current == "Sell" then Refresh() end
end
NS.On("COMMODITY_SEARCH_RESULTS_UPDATED", updateFlipBook)
NS.On("COMMODITY_SEARCH_RESULTS_ADDED", updateFlipBook)
NS.On("AUCTION_HOUSE_BROWSE_FAILURE", function() NS.FlipBrowseFailed(); NS.RefreshFlip() end)
NS.On("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED", updateFlipPrices)
NS.On("AUCTION_HOUSE_BROWSE_RESULTS_ADDED", updateFlipPrices)
NS.On("AUCTION_HOUSE_CLOSED", function()
    NS.ForgetRequests()
    NS.ClearFlipSearch()
    NS.CloseFlipLedger()
    Refresh()
end)
NS.On("ZONE_CHANGED_NEW_AREA", function()
    if current == "Farm" then Refresh() end
end)

SLASH_AHGOLD1, SLASH_AHGOLD2 = "/ahg", "/ahgold"
SlashCmdList["AHGOLD"] = function(msg)
    local cmd, arg = (msg or ""):lower():match("^(%S*)%s*(.*)$")
    if cmd == "kph" and tonumber(arg) then
        AHGoldDB.kph = math.max(10, math.min(300, tonumber(arg)))
        NS.Print("farm spots now ranked at " .. AHGoldDB.kph .. " kills per hour")
        Refresh()
    elseif cmd == "backlog" or cmd == "flip" then
        open("Flip")
        setFlipMode(cmd == "backlog" and "Backlog" or "Buy") -- also asks the game for the current owned auctions
    elseif cmd == "sold" then
        local lot = view == "Backlog" and chosen and chosen.key
        local limit = tonumber(arg) and math.floor(tonumber(arg))
        local units = type(lot) == "table" and (not limit or limit >= 1) and NS.FlipMarkSold(lot, limit) or 0
        NS.Print(units > 0 and string.format("marked %d x %s as sold", units, lot.name or "item")
            or "select a Backlog lot with an ended auction first")
    elseif cmd == "extras" then
        AHGoldDB.extras = not AHGoldDB.extras
        NS.Print(AHGoldDB.extras and "Farm and Craft tabs shown. They need data from: ahgold.py export --extras"
            or "Farm and Craft tabs hidden")
        Refresh()
    elseif (cmd == "farm" or cmd == "craft") and not AHGoldDB.extras then
        NS.Print("Farm and Craft are parked. /ahg extras turns them on.")
    elseif cmd == "sell" or cmd == "farm" or cmd == "craft" then
        open(cmd:sub(1, 1):upper() .. cmd:sub(2))
    elseif cmd == "reset" then
        NS.ResetSession()
        Refresh()
    elseif win:IsShown() then
        win:Hide()
    else
        open()
    end
end
