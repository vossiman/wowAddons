-- Behavioral tests for Sell posting. Run from the repo root with:
-- texlua AHGold/tests/sell_test.lua

local failures = 0
local messages, frames = {}, {}
local state

local function resetState()
    messages = {}
    state = {
        age = 10,
        currentItemID = 101,
        itemExists = true,
        sellItemValid = true,
        postResult = true,
        postCalls = 0,
    }
end

local function check(name, fn)
    resetState()
    local ok, err = pcall(fn)
    if ok then
        print("PASS " .. name)
    else
        failures = failures + 1
        print("FAIL " .. name .. ": " .. tostring(err))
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
        "SetSize", "SetPoint", "SetFrameStrata", "SetBackdrop", "SetBackdropColor",
        "SetBackdropBorderColor", "SetMovable", "EnableMouse", "EnableMouseWheel",
        "RegisterForDrag", "SetClampedToScreen", "SetWidth", "SetJustifyH", "SetWordWrap",
        "SetJustifyV", "SetEnabled",
    }) do
        frame[method] = noop
    end
    function frame.SetScript(self, event, fn) self.scripts[event] = fn end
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
_G.UISpecialFrames = {}
_G.SlashCmdList = {}
_G.GameTooltip = { Hide = noop }
_G.AHGoldDB = { kph = 80, zoneOnly = true, mineOnly = true }
_G.Enum = { ItemCommodityStatus = { Commodity = 1 } }
_G.ItemLocation = {
    CreateFromBagAndSlot = function(bag, slot) return { bag = bag, slot = slot } end,
}
_G.AuctionHouseFrame = {
    IsShown = function() return true end,
    CommoditiesSellFrame = { CachePendingPost = noop },
}
_G.C_Item = {
    DoesItemExist = function() return state.itemExists end,
    GetItemID = function() return state.currentItemID end,
}
_G.C_AuctionHouse = {
    IsThrottledMessageSystemReady = function() return true end,
    IsSellItemValid = function() return state.sellItemValid end,
    GetItemCommodityStatus = function() return Enum.ItemCommodityStatus.Commodity end,
    GetAvailablePostCount = function() return 5 end,
    PostCommodity = function()
        state.postCalls = state.postCalls + 1
        return state.postResult
    end,
}
_G.C_Container = {
    GetContainerNumSlots = function(bag) return bag == 0 and 1 or 0 end,
    GetContainerItemInfo = function(bag, slot)
        if bag ~= 0 or slot ~= 1 then return nil end
        return { itemID = 101, stackCount = 5, hyperlink = "Test commodity", isBound = false }
    end,
}

local NS = {
    P = { LOW = 1, POST = 2, SOLD = 3, VENDOR = 4, COMMODITY = 5 },
    F = {},
    R = {},
    CUT = 0.95,
    Print = function(msg) messages[#messages + 1] = msg end,
    DataAgeMinutes = function() return state.age end,
    Price = function() return { 100, 200, 20, 0, 1 } end,
    Money = function(copper) return tostring(copper) end,
    On = noop,
    Tabs = {},
}

assert(loadfile("AHGold/Tabs.lua"))(nil, NS)
assert(loadfile("AHGold/Window.lua"))(nil, NS)

local function sellAction()
    local rows = NS.Tabs.Sell()
    equal(1, #rows, "Sell row count")
    return rows[1].action
end

check("moved bag slot cannot post a different item", function()
    state.currentItemID = 202
    local ok = sellAction()()
    equal(false, ok, "post result")
    equal(0, state.postCalls, "PostCommodity calls")
end)

check("stale price data blocks posting", function()
    state.age = 91
    local ok = sellAction()()
    equal(false, ok, "post result")
    equal(0, state.postCalls, "PostCommodity calls")
end)

check("accepted post returns success", function()
    local ok = sellAction()()
    equal(true, ok, "post result")
    equal(1, state.postCalls, "PostCommodity calls")
end)

check("rejected post returns failure", function()
    state.postResult = false
    local ok = sellAction()()
    equal(false, ok, "post result")
    equal(1, state.postCalls, "PostCommodity calls")
end)

check("Post next skips a failed row and stops after success", function()
    local originalSell = NS.Tabs.Sell
    local calls = { 0, 0, 0 }
    NS.Tabs.Sell = function()
        return {
            { action = function() calls[1] = calls[1] + 1; return false end },
            { action = function() calls[2] = calls[2] + 1; return true end },
            { action = function() calls[3] = calls[3] + 1; return true end },
        }, "test"
    end
    AHGoldWindow:Show()
    local postNext
    for _, frame in ipairs(frames) do
        if frame.text == "Post next" then postNext = frame end
    end
    equal("table", type(postNext), "Post next button")
    postNext.scripts.OnClick(postNext)
    equal(1, calls[1], "failed row calls")
    equal(1, calls[2], "successful row calls")
    equal(0, calls[3], "later row calls")
    NS.Tabs.Sell = originalSell
end)

if failures > 0 then
    print(failures .. " test(s) failed")
    os.exit(1)
end
print("all Sell tests passed")
