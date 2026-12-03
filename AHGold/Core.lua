local _, NS = ...

NS.CUT = 0.95
-- Index names for the positional rows that ahgold.py export writes.
NS.P = { LOW = 1, POST = 2, SOLD = 3, VENDOR = 4, COMMODITY = 5 }
NS.F = { NAME = 1, ZONE = 2, LO = 3, HI = 4, LOOT = 5, SKIN = 6, CAP = 7, TOP = 8, AREA = 9 }
NS.R = { NAME = 1, PROF = 2, ITEM = 3, COST = 4, PROFIT = 5, SOLD = 6, SKILL = 7, COOLDOWN = 8 }

local DEFAULTS = { kph = 80, zoneOnly = true, mineOnly = true, extras = false }

function NS.Print(msg)
    print("|cffffd700AHGold|r: " .. msg)
end

function NS.Safe(v)
    if v ~= nil and issecretvalue and issecretvalue(v) then return nil end
    return v
end

function NS.Data()
    return AHGoldData
end

function NS.Price(itemID)
    local data = AHGoldData
    return data and data.prices[itemID]
end

function NS.DataAgeMinutes()
    local data = AHGoldData
    if not data then return nil end
    return math.floor(((GetServerTime and GetServerTime() or time()) - data.t) / 60)
end

function NS.Money(copper)
    copper = math.floor(copper + 0.5)
    local sign = copper < 0 and "-" or ""
    copper = math.abs(copper)
    local g, s, c = math.floor(copper / 10000), math.floor(copper / 100) % 100, copper % 100
    if g > 0 and c > 0 then return string.format("%s%d|cffffd700g|r %02d|cffc7c7cfs|r %02d|cffeda55fc|r", sign, g, s, c) end
    if g > 0 then return string.format("%s%d|cffffd700g|r %02d|cffc7c7cfs|r", sign, g, s) end
    if s > 0 then return string.format("%s%d|cffc7c7cfs|r %02d|cffeda55fc|r", sign, s, c) end
    return string.format("%s%d|cffeda55fc|r", sign, c)
end

-- What one unit is worth to a seller: the auction price after the cut when it trades, else the vendor price.
function NS.SellValue(itemID)
    local p = NS.Price(itemID)
    if not p then
        local getInfo = C_Item and C_Item.GetItemInfo or GetItemInfo
        if getInfo then return select(11, getInfo(itemID)) or 0 end
        return 0
    end
    if p[NS.P.COMMODITY] == 1 and p[NS.P.SOLD] >= 20 then return p[NS.P.LOW] * NS.CUT end
    return p[NS.P.VENDOR]
end

-- Rank-one profession spells supply the client-localized skill names.
local professionSpells = {
    Alchemy = 2259, Blacksmithing = 2018, Cooking = 2550, Enchanting = 7411,
    Engineering = 4036, ["First Aid"] = 3273, Fishing = 7620, Herbalism = 2366,
    Leatherworking = 2108, Mining = 2575, Skinning = 8613, Tailoring = 3908,
}

function NS.Skills()
    local out = {}
    local getInfo = C_SkillInfo and C_SkillInfo.GetSkillLineInfo or GetSkillLineInfo
    local getCount = C_SkillInfo and C_SkillInfo.GetNumSkillLines or GetNumSkillLines
    if not getInfo or not getCount then return out end
    for i = 1, getCount() do
        local name, _, _, rank = getInfo(i)
        if type(name) == "table" then name, rank = name.name, name.rank end
        if name and rank then out[name] = rank end
    end
    local spellName = C_Spell and C_Spell.GetSpellName or GetSpellInfo
    if spellName then
        for english, id in pairs(professionSpells) do
            local localized = spellName(id)
            if localized and out[localized] then out[english] = out[localized] end
        end
    end
    return out
end

local session = { value = 0, started = nil }
NS.session = session

function NS.ResetSession()
    session.value, session.started = 0, nil
end

local function addLoot(copper)
    if copper <= 0 then return end
    session.started = session.started or GetTime()
    session.value = session.value + copper
    if NS.RefreshFarm then NS.RefreshFarm() end
end

function NS.SessionText()
    if not session.started then return "Loot tracker: nothing looted yet" end
    local minutes = math.max((GetTime() - session.started) / 60, 1)
    return string.format("Looted %s in %d min = %s per hour", NS.Money(session.value), minutes,
        NS.Money(session.value / minutes * 60))
end

local LOOT_PREFIX = LOOT_ITEM_SELF and LOOT_ITEM_SELF:match("^(.-)%%s")

local function coinPattern(fmt)
    return fmt and fmt:gsub("%%d", "(%%d+)")
end
local GOLD_PATTERN, SILVER_PATTERN, COPPER_PATTERN =
    coinPattern(GOLD_AMOUNT), coinPattern(SILVER_AMOUNT), coinPattern(COPPER_AMOUNT)

local handlers = {}

function handlers.ADDON_LOADED(name)
    if name ~= "AHGold" then return end
    AHGoldDB = AHGoldDB or {}
    for k, v in pairs(DEFAULTS) do
        if AHGoldDB[k] == nil then AHGoldDB[k] = v end
    end
    if not AHGoldData then
        NS.Print("no price data found. Run: python3 ahgold/ahgold.py export, then /reload")
    end
end

function handlers.CHAT_MSG_LOOT(msg)
    msg = NS.Safe(msg)
    if not msg or not LOOT_PREFIX or msg:sub(1, #LOOT_PREFIX) ~= LOOT_PREFIX then return end
    local itemID = tonumber(msg:match("item:(%d+)"))
    if not itemID then return end
    local count = tonumber(msg:match("|h|rx(%d+)")) or 1
    addLoot(NS.SellValue(itemID) * count)
end

function handlers.CHAT_MSG_MONEY(msg)
    msg = NS.Safe(msg)
    if not msg then return end
    local g = GOLD_PATTERN and tonumber(msg:match(GOLD_PATTERN)) or 0
    local s = SILVER_PATTERN and tonumber(msg:match(SILVER_PATTERN)) or 0
    local c = COPPER_PATTERN and tonumber(msg:match(COPPER_PATTERN)) or 0
    addLoot(g * 10000 + s * 100 + c)
end

local frame = CreateFrame("Frame")
frame:SetScript("OnEvent", function(_, event, ...)
    local fn = handlers[event]
    if fn then fn(...) end
end)

function NS.On(event, fn)
    handlers[event] = fn
    pcall(frame.RegisterEvent, frame, event)
end

for event in pairs(handlers) do frame:RegisterEvent(event) end

if TooltipDataProcessor and Enum and Enum.TooltipDataType then
    TooltipDataProcessor.AddTooltipPostCall(Enum.TooltipDataType.Item, function(tooltip, data)
        if tooltip ~= GameTooltip and tooltip ~= ItemRefTooltip then return end
        local id = data and NS.Safe(data.id)
        local p = id and NS.Price(id)
        if not p then return end
        tooltip:AddDoubleLine("|cffffd700AHGold|r lowest", NS.Money(p[NS.P.LOW]) .. "  (" .. p[NS.P.SOLD] .. " sold/day)", 1, 1, 1, 1, 1, 1)
        if p[NS.P.POST] > p[NS.P.LOW] then
            tooltip:AddDoubleLine("|cffffd700AHGold|r post at", NS.Money(p[NS.P.POST]), 1, 1, 1, 1, 1, 1)
        end
    end)
end
