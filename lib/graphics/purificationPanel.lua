--淨水廠監控面板（照草稿 artifact「淨水廠監控面板草稿」）：一台主機的淨水廠回報畫成一整頁。
--  purificationPanel.draw(gpu, width, height, data, host) -> {clock = 更新時間那一格}
--      data = modules.tools.purification 的回報（欄位見那個檔的 report()）
--  purificationPanel.click(host, width, height, x, y) -> 動作 或 nil
--      點一級展開那級的每台單元、展開時點任一處回總覽（這兩種自己處理，回傳 "redraw"）；
--      按「交回自動」「這台不管理」回傳 {unit = 位址, id, value}，由 panelMonitor 送出
--  purificationPanel.signature(host)   展開哪一級、輪到哪台主控（畫面簽章用）
--版面：寬 ≥ 90 照草稿的 96×24（更寬時關鍵值欄變寬、更高時事件多列幾筆）；更窄時每級一列。
local computer = require("computer")
local gui = require("lib.graphics.gui")
local panelKit = require("lib.graphics.panelKit")

local panel = {}

local c = panelKit.colors
local colors = {r = c.red, y = c.yellow, g = c.label, w = c.white}
local names = {"澄清", "臭氧", "絮凝", "中和", "電漿", "紫外", "除氣", "重子"}
local pen = panelKit.pen()
local put, putRight, bar, box = pen.put, pen.putRight, pen.bar, pen.box

local detail = {}   --[主機] = 展開的級
local plantCount = {}
local hits = {}     --[主機|寬x高] = {{x1, y1, x2, y2, action}}
local area = nil

local function clip(x, y, w, text, color)
    if w > 0 and text ~= nil and text ~= "" then put(x, y, gui.truncate(tostring(text), w), color) end
end

local function short(value)
    value = tonumber(value)
    if value == nil then return "?" end
    local abs = math.abs(value)
    if abs >= 1e9 then return string.format("%.1fG", value / 1e9) end
    if abs >= 1e6 then return string.format("%.1fM", value / 1e6) end
    if abs >= 1e4 then return string.format("%dk", math.floor(value / 1e3 + 0.5)) end
    return tostring(math.floor(value + 0.5))
end

local function hit(x, y, w, h, action)
    table.insert(area, {x, y, x + w - 1, y + h - 1, action})
end

local function list(value) return type(value) == "table" and value or {} end

local function unitsOf(data, tier)
    local result = {}
    for key, unit in pairs(data) do
        if type(key) == "string" and key:sub(1, 2) == "u|" and type(unit) == "table" and (tier == nil or unit.t == tier) then
            table.insert(result, unit)
        end
    end
    table.sort(result, function(a, b)
        if a.t ~= b.t then return (a.t or 0) < (b.t or 0) end
        return tostring(a.n) < tostring(b.n)
    end)
    return result
end

local function problems(data)
    local count = 0
    for _, unit in ipairs(unitsOf(data)) do
        if unit.c == "r" then count = count + 1 end
    end
    for _, plant in ipairs(list(data.plants)) do
        if plant.pr then count = count + 1 end
    end
    return count
end

local function plantIndex(host)
    local count = plantCount[host] or 1
    if count < 2 then return 1 end
    return math.floor(computer.uptime() / 10) % count + 1
end

function panel.signature(host)
    return tostring(detail[host] or "") .. ":" .. plantIndex(host)
end

--下一輪：文字與顏色
local function nextText(tier)
    if (tier.n or 0) == 0 then return "", c.label end
    local on = tier.on or 0
    if on == tier.n then return tier.n > 1 and ("開 " .. on .. "/" .. tier.n) or "開", c.green end
    local why = tier.why and (" " .. tier.why) or ""
    local color = c.label
    if tier.why == "缺料" or tier.why == "接線" then
        color = c.red
    elseif tier.why and tier.why ~= "水足" then
        color = c.yellow
    end
    if on > 0 then return "開 " .. on .. "/" .. tier.n .. why, color == c.label and c.green or color end
    return "關" .. why, color
end

local function tierState(tier)
    if (tier.n or 0) == 0 then return "—", c.label end
    if tier.n > 1 and (tier.color == "w" or tier.color == "g") and (tier.run or 0) > 0 then
        return tier.run .. "/" .. tier.n .. " 運轉", c.white
    end
    return tier.worst or "", colors[tier.color] or c.white
end

--回報裡的 k 只在同級多台、而且有問題時才標是哪台
local function tierValue(tier)
    if (tier.n or 0) == 0 then return "" end
    if tier.n > 1 and tier.color ~= "w" and tier.color ~= "g" then return tostring(tier.who) .. " " .. tostring(tier.value or "") end
    return tier.value
end

local function drawEvents(x, y, w, h, data)
    if h < 3 then return end
    box(x, y, w, h, "最近事件")
    for i, entry in ipairs(list(data.events)) do
        if i > h - 2 then break end
        put(x + 2, y + i, tostring(entry.t or ""):sub(1, 8), c.label)
        clip(x + 12, y + i, w - 14, entry.s, colors[entry.c] or c.white)
    end
end

local function header(width, data, title)
    pen.frame(width, area.height, gui.truncate(title, math.max(8, width - 34)))
    local clockX = width - 1 - panelKit.clockWidth(" ")
    local count = problems(data)
    if count > 0 then
        local text = " " .. count .. " 項異常 "
        put(clockX - gui.textWidth(text), 1, text, c.red)
    end
    local cell = {x = clockX, y = 1, pad = " "}
    panelKit.drawClock(pen.gpu(), cell)
    return cell
end

local function powerText(plant, wide)
    local limit = plant.lim and plant.lim > 0 and short(plant.lim) or "未填"
    if wide then return "本輪 " .. short(plant.eut) .. " / 上限 " .. limit .. " EU/t" end
    return short(plant.eut) .. " / " .. limit .. " EU/t"
end

local function lscText(data)
    if data.lsc == nil then return "LSC ?", c.yellow end
    local low = data.lsc < (data.reserve or 0)
    return "LSC " .. data.lsc .. "%", low and c.yellow or c.white, low
end

local function overviewWide(width, height, data, host, plant)
    local many = #list(data.plants) > 1
    local clock = header(width, data, "淨水廠 · 主控 " .. tostring(plant.n or "?") ..
        (many and ("（" .. plantIndex(host) .. "/" .. #data.plants .. "）") or ""))
    local extra = width - 96
    put(3, 2, "週期", c.label)
    if plant.pr then
        clip(8, 2, width - 10, "主控讀不到，已停止調度：" .. tostring(plant.pr), c.red)
    elseif not plant.on then
        put(8, 2, "主控沒有在跑", c.yellow)
    else
        local max = math.max(1, plant.m or 2400)
        bar(8, 2, 36, (plant.p or 0) / max, c.cyan)
        put(45, 2, math.floor((plant.p or 0) / 20) .. "/" .. math.floor(max / 20) .. " 秒")
        put(56, 2, "第 " .. (plant.r or 0) .. " 輪" .. (plant.ad and "（接手）" or ""), c.label)
        local at = math.floor(max / 20 * (data.decide or 90) / 100)
        local decided = (plant.p or 0) / 20 >= at
        putRight(width - 25, 2, 24, decided and ("下一輪 " .. short(plant.nx) .. " EU/t") or ("下一輪在 " .. at .. " 秒決定"), c.label)
    end
    put(3, 3, "電力", c.label)
    put(8, 3, powerText(plant, true), plant.full and c.white or c.yellow)
    local lsc, lscColor, low = lscText(data)
    put(44, 3, lsc, lscColor)
    if data.warn then
        clip(54, 3, width - 54 - 13, data.warn, c.yellow)
    elseif low then
        put(54, 3, "低於保留 " .. data.reserve .. "%", c.yellow)
    end
    putRight(width - 12, 3, 11, "調度 " .. (data.paused and "暫停" or "自動"), data.paused and c.yellow or c.white)
    put(2, 4, string.rep("─", width - 2), c.frame)
    local waterX, nextX = 65 + extra, 84 + extra
    for _, column in ipairs({{3, "級"}, {6, "單元"}, {12, "台數"}, {19, "狀態"}, {29, "成功率"}, {37, "關鍵值"},
        {waterX, "水量／門檻"}, {nextX, "下一輪"}}) do
        put(column[1], 5, column[2], c.label)
    end
    for k = 1, 8 do
        local tier, y = list(data.tiers)[k] or {}, 5 + k
        local empty = (tier.n or 0) == 0
        put(3, y, "T" .. k, empty and c.label or c.white)
        put(6, y, names[k], empty and c.label or c.white)
        put(12, y, empty and "—" or ("×" .. tier.n), c.label)
        local text, color = tierState(tier)
        clip(19, y, 9, text, color)
        if tier.ch then putRight(29, y, 5, tier.ch .. "%", color) end
        clip(37, y, waterX - 38, tierValue(tier), tier.color == "r" and c.red or c.white)
        local below = tier.w ~= nil and tier.w < (tier.th or 0)
        clip(waterX, y, nextX - waterX - 1, short(tier.w) .. " / " .. short(tier.th), below and c.white or c.label)
        local nextOne, nextColor = nextText(tier)
        clip(nextX, y, width - nextX, nextOne, nextColor)
        if not empty then hit(2, y, width - 2, 1, {tier = k}) end
    end
    drawEvents(2, 15, width - 2, height - 16, data)
    clip(3, height - 1, width - 4, "點一級展開每台 · 白＝正常  黃＝跳過或人工  紅＝缺料或驗收失敗", c.label)
    return clock
end

local function overviewNarrow(width, height, data, host, plant)
    local clock = header(width, data, "淨水廠 " .. tostring(plant.n or "?"))
    if plant.pr then
        clip(3, 2, width - 4, "主控讀不到，已停止調度", c.red)
    elseif not plant.on then
        put(3, 2, "主控沒有在跑", c.yellow)
    else
        local max = math.max(1, plant.m or 2400)
        local text = math.floor((plant.p or 0) / 20) .. "/" .. math.floor(max / 20) .. " 秒"
        bar(3, 2, width - 18, (plant.p or 0) / max, c.cyan)
        putRight(width - 13, 2, 12, text)
    end
    local lsc, lscColor = lscText(data)
    put(3, 3, lsc, lscColor)
    clip(12, 3, width - 13, powerText(plant, false) .. (data.paused and " · 暫停調度" or ""), plant.full and c.white or c.yellow)
    if data.warn then clip(3, 4, width - 4, data.warn, c.yellow) end
    for k = 1, 8 do
        local tier, y = list(data.tiers)[k] or {}, 4 + k
        if y > height - 1 then break end
        local text, color = tierState(tier)
        put(3, y, "T" .. k, (tier.n or 0) == 0 and c.label or c.white)
        clip(6, y, 8, text, color)
        if tier.ch then putRight(14, y, 5, tier.ch .. "%", color) end
        local nextOne, nextColor = nextText(tier)
        if tier.color == "r" then
            clip(21, y, width - 22, tierValue(tier), c.red)
        else
            clip(21, y, width - 22, nextOne, nextColor)
        end
        if (tier.n or 0) > 0 then hit(2, y, width - 2, 1, {tier = k}) end
    end
    drawEvents(2, 14, width - 2, height - 15, data)
    clip(3, height - 1, width - 4, "紅＝要處理  黃＝跳過或人工", c.label)
    return clock
end

local function drawDetail(width, height, data, k)
    local tier, units = list(data.tiers)[k] or {}, unitsOf(data, k)
    local clock = header(width, data, "淨水廠 › T" .. k .. " " .. names[k] .. " ×" .. #units)
    local wide = width >= 90
    local below = list(data.tiers)[k - 1]
    clip(3, 3, width - 4, (below and ("T" .. (k - 1) .. " 水 " .. short(below.w) .. "   ") or "") ..
        "T" .. k .. " 水 " .. short(tier.w) .. " / 門檻 " .. short(tier.th) .. "   並聯合計 " .. short(tier.p) ..
        (tier.adv and (" · 建議 " .. short(tier.adv)) or ""))
    local y = 5
    if wide then
        for _, column in ipairs({{3, "單元"}, {11, "狀態"}, {21, "並聯"}, {28, "成功率"}, {36, "關鍵值／原因"},
            {width - 34, "本輪投料"}, {width - 11, "下一輪"}}) do
            put(column[1], y, column[2], c.label)
        end
        y = y + 1
    end
    --人工的單元才有按鈕；沒有就用第一台
    local target = nil
    for _, unit in ipairs(units) do
        if unit.m and (target == nil or not target.m) then target = unit end
    end
    local boxHeight = target and 5 or 0
    local bottom = height - 2 - boxHeight
    local step = wide and 1 or 2
    for index, unit in ipairs(units) do
        if y + step - 1 > bottom then
            put(3, bottom, "……還有 " .. (#units - index + 1) .. " 台", c.label)
            break
        end
        local color = colors[unit.c] or c.white
        local plan = unit.on and "開" or ("關 " .. tostring(unit.why or ""))
        local value = tostring(unit.v or "")
        if (unit.f or 0) > 0 and not value:find("連續", 1, true) then value = value .. " · 連續失敗 " .. unit.f end
        if wide then
            clip(3, y, 7, unit.n, c.white)
            clip(11, y, 9, unit.st, color)
            clip(21, y, 6, unit.par and short(unit.par) or "?", c.white)
            if unit.ch then putRight(28, y, 5, unit.ch .. "%", color) end
            clip(36, y, width - 36 - 35, value, unit.c == "r" and c.red or c.white)
            clip(width - 34, y, 22, unit.fed or "", c.white)
            clip(width - 11, y, 10, plan, unit.on and c.green or c.label)
        else
            clip(3, y, 8, unit.n, c.white)
            clip(12, y, 9, unit.st, color)
            if unit.ch then putRight(22, y, 5, unit.ch .. "%", color) end
            clip(29, y, width - 30, "×" .. (unit.par and short(unit.par) or "?") .. " " .. plan, unit.on and c.green or c.label)
            clip(5, y + 1, width - 6, value, unit.c == "r" and c.red or c.label)
        end
        y = y + step
    end
    hit(1, 1, width, height, "back")
    if target then
        local top = height - 1 - boxHeight
        box(2, top, width - 2, boxHeight, "人工")
        clip(4, top + 1, width - 6, target.n .. " " .. tostring(target.v or ""), c.yellow)
        put(4, top + 3, "[ 交回自動 ]", c.cyan)
        put(18, top + 3, "[ 這台不管理 ]", c.white)
        hit(4, top + 3, 12, 1, {unit = target.id, id = "manual", value = false})
        hit(18, top + 3, 14, 1, {unit = target.id, id = "managed", value = false})
    end
    clip(3, height - 1, width - 4, "點任一處回總覽", c.label)
    return clock
end

function panel.draw(target, width, height, data, host)
    pen.bind(target)
    data = type(data) == "table" and data or {}
    host = tostring(host or "")
    pcall(target.setActiveBuffer, 0)
    target.setBackground(0x000000)
    target.fill(1, 1, width, height, " ")
    area = {height = height}
    hits[host .. "|" .. width .. "x" .. height] = area
    local plants = list(data.plants)
    plantCount[host] = #plants
    local clock
    if #plants == 0 then
        clock = header(width, data, "淨水廠（" .. host .. "）")
        clip(3, 3, width - 4, "還沒有主控", c.yellow)
        clip(3, 5, width - 4, "點畫面，按「淨水廠設定」，再按「掃描」", c.label)
    elseif detail[host] then
        clock = drawDetail(width, height, data, detail[host])
    elseif width >= 90 then
        clock = overviewWide(width, height, data, host, plants[plantIndex(host)] or plants[1])
    else
        clock = overviewNarrow(width, height, data, host, plants[plantIndex(host)] or plants[1])
    end
    target.setForeground(c.white)
    return {clock = clock}
end

function panel.click(host, width, height, x, y)
    host = tostring(host or "")
    local list = hits[host .. "|" .. width .. "x" .. height]
    if list == nil or x == nil or y == nil then return nil end
    --後登記的在上面（按鈕蓋過「回總覽」）
    for i = #list, 1, -1 do
        local entry = list[i]
        if x >= entry[1] and x <= entry[3] and y >= entry[2] and y <= entry[4] then
            local action = entry[5]
            if action == "back" then detail[host] = nil return "redraw" end
            if action.tier then detail[host] = action.tier return "redraw" end
            return action
        end
    end
    return nil
end

return panel
