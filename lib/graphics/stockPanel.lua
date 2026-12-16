--自動補貨監控面板：一台主機的自動補貨回報（modules.tools.autostocker 的 report）畫成一整頁。
--自動補貨模組的「補貨監控」畫面與多螢幕的「自動補貨」面板都用它；只用回報資料，不讀模組自己的狀態。
--  stockPanel.draw(gpu, width, height, data, host)
--版面：第 1 列標題與角色；第 2 列總覽（項目、不足、製作中、追蹤、失敗、ME 電力）；
--下面是補貨清單（庫存最低的在前：燈號、名稱、長條、庫存／目標、%）；寬 ≥ 110 時右邊放最近補貨，
--否則清單放不下的列數拿來放最近補貨。
local gui = require("lib.graphics.gui")
local itemNames = require("lib.utils.itemNames")

local stockPanel = {}

local green, yellow, red, gray, white, dark = 0x33DB40, 0xFFDB00, 0xFF3333, 0x808080, 0xFFFFFF, 0x333333

local resultLabels = {
    done = {"補完", green}, failed = {"缺料", red}, canceled = {"取消", yellow},
    timeout = {"逾時取消", red}, timeoutKept = {"逾時", yellow}, lost = {"追蹤失敗", red}
}

local function put(gpu, x, y, text, color)
    gpu.setForeground(color or white)
    gpu.set(x, y, text)
end

local function number(value)
    value = tonumber(value)
    if value == nil then return "?" end
    local abs = math.abs(value)
    if abs >= 1e9 then return string.format("%.1fG", value / 1e9) end
    if abs >= 1e6 then return string.format("%.1fM", value / 1e6) end
    if abs >= 1e4 then return string.format("%.1fK", value / 1e3) end
    return tostring(math.floor(value + 0.5))
end

local function bar(gpu, x, y, width, ratio, color)
    if width < 1 then return end
    local filled = math.max(0, math.min(width, math.floor(width * (tonumber(ratio) or 0) + 0.5)))
    put(gpu, x, y, string.rep("█", filled), color)
    put(gpu, x + filled, y, string.rep("█", width - filled), dark)
end

local function pad(text, width)
    text = gui.truncate(text, width)
    return text .. string.rep(" ", math.max(0, width - gui.textWidth(text)))
end

--回報裡的補貨清單（頂層鍵 item:<物品鍵>）：{name, target, stored, crafting, ratio, color, state}
local function items(data)
    local list = {}
    for key, item in pairs(data) do
        if type(key) == "string" and key:sub(1, 5) == "item:" and type(item) == "table" then
            local english = tostring(item.n or key:sub(6):match("^(.*)|") or key:sub(6))
            local target, stored = tonumber(item.t) or 0, tonumber(item.s)
            local ratio = (stored and target > 0) and math.min(1, stored / target) or 0
            local color, state = green, "足夠"
            if item.c then color, state = yellow, "製作中"
            elseif stored == nil then color, state = gray, "未查"
            elseif stored < target then color, state = red, "不足" end
            table.insert(list, {english = english, name = itemNames.display(english), target = target,
                stored = stored, crafting = item.c and true or false, ratio = ratio, color = color, state = state})
        end
    end
    table.sort(list, function(a, b)
        if a.ratio ~= b.ratio then return a.ratio < b.ratio end
        return a.name < b.name
    end)
    return list
end

local function history(data)
    local entries = {}
    for seq, entry in pairs(type(data.history) == "table" and data.history or {}) do
        if type(seq) == "number" and type(entry) == "table" then table.insert(entries, {seq = seq, entry = entry}) end
    end
    table.sort(entries, function(a, b) return a.seq > b.seq end)
    return entries
end

local function drawHistory(gpu, x, top, width, bottom, data)
    put(gpu, x, top, "最近補貨", gui.primaryColor())
    local row = top + 1
    local entries = history(data)
    if #entries == 0 then put(gpu, x, row, "還沒有紀錄", gray) return end
    for _, e in ipairs(entries) do
        if row > bottom then break end
        local label = resultLabels[e.entry.result] or {tostring(e.entry.result), white}
        put(gpu, x, row, label[1], label[2])
        local name = itemNames.display(tostring(e.entry.item or ""))
        put(gpu, x + 9, row, gui.truncate(number(e.entry.amount) .. "x " .. name, width - 10))
        row = row + 1
    end
end

function stockPanel.draw(gpu, width, height, data, host)
    data = type(data) == "table" and data or {}
    pcall(gpu.setActiveBuffer, 0)
    gpu.setBackground(0x000000)
    gpu.fill(1, 1, width, height, " ")

    local role = data.role == "standby" and ("待命（負責：" .. tostring(data.owner or "?") .. "）")
        or (data.enabled and "負責下單" or "自動下單關閉")
    local roleColor = data.role == "standby" and yellow or (data.enabled and green or gray)
    local titleText = "自動補貨" .. (host and ("（" .. tostring(host) .. "）") or "")
    put(gpu, 2, 1, titleText, gui.primaryColor())
    put(gpu, 4 + gui.textWidth(titleText), 1, gui.truncate(role, math.max(1, width - 5 - gui.textWidth(titleText))), roleColor)

    local list = items(data)
    local low, crafting = 0, 0
    for _, item in ipairs(list) do
        if item.crafting then crafting = crafting + 1 elseif item.state == "不足" then low = low + 1 end
    end
    local summary = "項目 " .. #list .. "　不足 " .. low .. "　製作中 " .. crafting ..
        "　追蹤中的單 " .. tostring(data.tracking or 0) .. "　失敗 " .. tostring(data.failed or 0)
    local p = type(data.power) == "table" and data.power or {}
    if next(p) then
        summary = summary .. "　ME 電力：產 " .. number(p.injection) .. "／耗 " .. number(p.usage) .. " AE/t"
    end
    put(gpu, 2, 2, gui.truncate(summary, width - 3), gray)
    gpu.setForeground(dark)
    gpu.set(1, 3, string.rep("─", width))

    --右邊放最近補貨（寬時），否則清單下面
    local side = width >= 110 and 40 or 0
    local listWidth = width - 2 - (side > 0 and side + 2 or 0)
    local top = 4
    local historyRows = side > 0 and 0 or math.min(8, math.max(0, height - top - #list - 1))
    local bottom = height - (historyRows > 0 and historyRows + 1 or 0)

    if #list == 0 then
        put(gpu, 2, top, "還沒有設定補貨目標量（在自動補貨畫面選樣板、填數量）", gray)
    else
        --名稱 | 長條 | 庫存／目標 | %
        local numbersWidth = 22
        local nameWidth = math.max(10, math.min(32, math.floor(listWidth * 0.4)))
        local barWidth = listWidth - 2 - nameWidth - numbersWidth - 2
        local shown = 0
        for i, item in ipairs(list) do
            local row = top + i - 1
            if row > bottom then break end
            shown = i
            put(gpu, 2, row, "●", item.color)
            put(gpu, 4, row, pad(item.name, nameWidth), item.crafting and yellow or white)
            local x = 4 + nameWidth + 1
            if barWidth >= 6 then
                bar(gpu, x, row, barWidth, item.ratio, item.color)
                x = x + barWidth + 1
            end
            local amounts = (item.stored and number(item.stored) or "?") .. " / " .. number(item.target)
            put(gpu, x, row, pad(amounts, 14), item.state == "不足" and red or white)
            put(gpu, x + 15, row, pad(item.stored and (math.floor(item.ratio * 100) .. "%") or "", 5), gray)
            if item.crafting then put(gpu, x + 20, row, "製", yellow) end
        end
        if shown < #list then
            put(gpu, width - 14, bottom, "還有 " .. (#list - shown) .. " 項…", gray)
        end
    end

    if side > 0 then
        local x = width - side
        gpu.setForeground(dark)
        for row = top, height do gpu.set(x - 2, row, "│") end
        drawHistory(gpu, x, top, side - 1, height, data)
    elseif historyRows > 0 then
        drawHistory(gpu, 2, height - historyRows + 1, width - 3, height, data)
    end
    gpu.setForeground(white)
end

return stockPanel
