local _, NS = ...

function NS.ValidForecast(f, first, flag)
    if not f then return false end
    local n, low, middle, high = f[first], f[first+1], f[first+2], f[first+3]
    return type(n) == "number" and n >= 5 and f[flag] ~= 1 and type(low) == "number"
        and type(middle) == "number" and type(high) == "number" and low > 0 and low <= middle
        and middle <= high and high < math.huge
end

-- Hour zero is the export snapshot. Missing quotes leave gaps in the observed series.
function NS.CreatePriceChart(parent)
    local chart = CreateFrame("Frame", nil, parent)
    local strokes, used = {}, 0
    local function label(anchor, relative, x, y)
        local text = chart:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        text:SetPoint(anchor, chart, relative, x, y)
        return text
    end
    local highLabel = label("TOPLEFT", "TOPLEFT", 0, -2)
    local lowLabel = label("BOTTOMLEFT", "BOTTOMLEFT", 0, 16)
    label("BOTTOMLEFT", "BOTTOMLEFT", 0, 0):SetText("-23h")
    label("BOTTOM", "BOTTOM", 0, 0):SetText("Snapshot")
    label("BOTTOMRIGHT", "BOTTOMRIGHT", 0, 0):SetText("+24h")
    local function line(x1, y1, x2, y2, r, g, b, thickness)
        used = used + 1
        local stroke = strokes[used] or chart:CreateLine(nil, "ARTWORK")
        strokes[used] = stroke
        stroke:SetStartPoint("BOTTOMLEFT", chart, x1, y1)
        stroke:SetEndPoint("BOTTOMLEFT", chart, x2, y2)
        stroke:SetColorTexture(r, g, b)
        stroke:SetThickness(thickness)
        stroke:Show()
    end
    function chart:Draw(history, forecast)
        for _, stroke in ipairs(strokes) do stroke:Hide() end
        used = 0
        local lo, hi
        local function include(v)
            if v and v > 0 then lo, hi = math.min(lo or v, v), math.max(hi or v, v) end
        end
        for _, price in ipairs(history or {}) do include(price) end
        local predictions = {}
        for _, point in ipairs({{6, 12, 20}, {24, 16, 21}}) do
            local h, i, flag = unpack(point)
            if NS.ValidForecast(forecast, i, flag) then
                predictions[#predictions+1] = { h, forecast[i+1], forecast[i+2], forecast[i+3] }
                include(forecast[i+1])
                include(forecast[i+3])
            end
        end
        if not lo then
            highLabel:SetText("No recorded prices")
            lowLabel:SetText("")
            return
        end
        if not self:IsShown() then return end
        local padding = math.max(1, (hi - lo) * 0.1)
        lo, hi = math.max(0, math.floor(lo - padding)), math.ceil(hi + padding)
        local w, h = math.max(1, self:GetWidth() - 3), self:GetHeight()
        local function x(hour) return 1 + w * (hour + 23) / 47 end
        local function y(price) return 30 + (h - 52) * (price - lo) / (hi - lo) end
        highLabel:SetText(NS.Money(hi))
        lowLabel:SetText(NS.Money(lo))
        for _, v in ipairs({lo, (lo+hi)/2, hi}) do line(1, y(v), w, y(v), 0.24, 0.27, 0.30, 1) end
        line(x(0), y(lo), x(0), y(hi), 0.49, 0.50, 0.53, 1)
        local last
        for i, price in ipairs(history or {}) do
            if price > 0 then
                local t = i - #history
                if last then line(x(t-1), y(last), x(t), y(price), 0.24, 0.83, 0.85, 2)
                else line(x(t), y(price), x(t)+2, y(price), 0.24, 0.83, 0.85, 3) end
                last = price
            else last = nil end
        end
        for _, p in ipairs(predictions) do
            local px = math.min(w-4, x(p[1]))
            line(px, y(p[2]), px, math.max(y(p[2])+1, y(p[4])), 0.94, 0.71, 0.29, 2)
            line(px-3, y(p[3]), px+3, y(p[3]), 1, 0.79, 0.32, 4)
        end
    end
    return chart
end
