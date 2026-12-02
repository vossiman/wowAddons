local _, NS = ...

local ROWS, ROW_HEIGHT, WIDTH = 16, 20, 560
local current, rows, offset = "Sell", {}, 0

local win = CreateFrame("Frame", "AHGoldWindow", UIParent, "BackdropTemplate")
win:SetSize(WIDTH, 96 + ROWS * ROW_HEIGHT)
win:SetPoint("CENTER", 300, 0)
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
win:SetScript("OnDragStop", win.StopMovingOrSizing)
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

local planText = win:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
planText:SetPoint("TOPLEFT", header, "BOTTOMLEFT", 0, -4)
planText:SetWidth(WIDTH - 24)
planText:SetJustifyH("LEFT")

local function button(text, width, onClick)
    local b = CreateFrame("Button", nil, win, "UIPanelButtonTemplate")
    b:SetSize(width, 22)
    b:SetText(text)
    b:SetScript("OnClick", onClick)
    return b
end

local Refresh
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
        if row.action then
            attempted = true
            local handled, stop = row.action()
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

local lines = {}
for i = 1, ROWS do
    local line = CreateFrame("Frame", nil, win)
    line:SetSize(WIDTH - 24, ROW_HEIGHT)
    line:SetPoint("TOPLEFT", 12, -78 - (i - 1) * ROW_HEIGHT)
    line:EnableMouse(true)
    line.left = line:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    line.left:SetPoint("LEFT")
    line.left:SetWidth(310)
    line.left:SetJustifyH("LEFT")
    line.left:SetWordWrap(false)
    line.right = line:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    line.right:SetPoint("LEFT", line.left, "RIGHT", 6, 0)
    line.right:SetWordWrap(false)
    line.right:SetPoint("RIGHT", -56, 0)
    line.right:SetJustifyH("RIGHT")
    line.post = CreateFrame("Button", nil, line, "UIPanelButtonTemplate")
    line.post:SetSize(50, 18)
    line.post:SetPoint("RIGHT")
    line.post:SetScript("OnClick", function(self)
        local row = self:GetParent().row
        if row and row.action then row.action() end
    end)
    line:SetScript("OnMouseUp", function(self, mouse, upInside)
        if upInside ~= false and mouse == "LeftButton" and current == "Flip" and flipMode == "Buy" and self.row and self.row.action then self.row.action() end
    end)
    line:SetScript("OnEnter", function(self)
        if not self.row or not self.row.tip then return end
        GameTooltip:SetOwner(self, "ANCHOR_CURSOR")
        GameTooltip:SetText(self.row.tip, 1, 1, 1, 1, true)
        GameTooltip:Show()
    end)
    line:SetScript("OnLeave", function() GameTooltip:Hide() end)
    lines[i] = line
end

Refresh = function()
    if not win:IsShown() then return end
    local text, plan
    local view = current == "Flip" and flipMode == "Backlog" and "Backlog" or current
    rows, text, plan = NS.Tabs[view]()
    header:SetText(text)
    planText:SetText(plan or "")
    local extra = math.max(0, math.ceil(header:GetStringHeight()) - 12)
    if plan then extra = extra + math.ceil(planText:GetStringHeight()) + 6 end
    win:SetHeight(96 + ROWS * ROW_HEIGHT + extra)
    flipBuy:SetShown(current == "Flip")
    backlog:SetShown(current == "Flip")
    flipBuy:SetEnabled(flipMode ~= "Buy")
    backlog:SetEnabled(flipMode ~= "Backlog")
    offset = math.max(0, math.min(offset, #rows - ROWS))
    for name, b in pairs(tabButtons) do b:SetEnabled(name ~= current) end
    postNext:SetShown(current == "Sell")
    filter:SetShown(current == "Craft" or current == "Farm")
    reset:SetShown(current == "Farm")
    if current == "Farm" then filter:SetText(AHGoldDB.zoneOnly and "This zone" or "All zones") end
    if current == "Craft" then filter:SetText(AHGoldDB.mineOnly and "Mine" or "All") end
    for i, line in ipairs(lines) do
        line:SetPoint("TOPLEFT", 12, -78 - extra - (i - 1) * ROW_HEIGHT)
        local row = rows[i + offset]
        line.row = row
        line:SetShown(row ~= nil)
        if row then
            line.left:SetWidth(current == "Flip" and 230 or 310)
            line.left:SetText(row.left)
            line.right:SetText(row.right)
            line.post:SetShown(row.action ~= nil)
            line.post:SetText(row.actionText or "")
        end
    end
end

function NS.RefreshFarm()
    if current == "Farm" then Refresh() end
end

win:SetScript("OnShow", function() Refresh() end)
win:SetScript("OnMouseWheel", function(_, delta)
    offset = offset - delta * 3
    Refresh()
end)

local function open(tab)
    current, offset = tab or current, 0
    win:Show()
    Refresh()
end

NS.On("PLAYER_MONEY", function() NS.RefreshFlip() end)
NS.On("BAG_UPDATE_DELAYED", function()
    if current == "Sell" or (current == "Flip" and flipMode == "Backlog") then Refresh() end
end)
NS.On("AUCTION_HOUSE_SHOW", function() open("Flip") end)
function NS.RefreshFlip()
    if current == "Flip" then Refresh() end
end
local function updateFlipPrices()
    NS.FlipBrowseUpdated()
    NS.RefreshFlip()
end
local function updateFlipBook(id)
    NS.FlipBookUpdated(id)
    NS.RefreshFlip()
end
NS.On("COMMODITY_SEARCH_RESULTS_UPDATED", updateFlipBook)
NS.On("COMMODITY_SEARCH_RESULTS_ADDED", updateFlipBook)
NS.On("AUCTION_HOUSE_BROWSE_FAILURE", function() NS.FlipBrowseFailed(); NS.RefreshFlip() end)
NS.On("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED", updateFlipPrices)
NS.On("AUCTION_HOUSE_BROWSE_RESULTS_ADDED", updateFlipPrices)
NS.On("AUCTION_HOUSE_CLOSED", function()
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
        flipMode = cmd == "backlog" and "Backlog" or "Buy"
        open("Flip")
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
