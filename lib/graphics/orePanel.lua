--礦物處理監控面板（照定案草稿 artifact「Daedalus 礦物處理模擬」）：一台主機的礦物處理回報畫成一整頁。
--  orePanel.draw(gpu, width, height, data, host)   data = modules.tools.OreProcessing 的回報
--  （{total, kinds = {[種類] = 數量}, machines = {[位址] = {name, state, problems, eu}}, euPerTick, needMaintenance}）
--內容：子網路礦物總數、各階段（礦石→洗淨粉，長條＝占總數比例）、礦物機器（燈號與狀態）、總耗電與需要維修台數。
--不做各礦物比重（使用者定案：產物回主網，子網路裡幾乎都是 0）。
--版面：寬 < 90 一欄；更寬兩欄（左總數＋各階段，右機器）。
local gui = require("lib.graphics.gui")

local orePanel = {}

local frame, white, label, green, red, yellow, cyan, dim =
    0x5A5A5A, 0xFFFFFF, 0x7A7A7A, 0x4EE07A, 0xFF5A5A, 0xFFC940, 0x40D8FF, 0x2A2A2A

local kindOrder = {"ore", "rawOre", "crushed", "crushedPurified", "crushedCentrifuged", "dustImpure", "dustPure"}
local kindLabels = {ore = "礦石", rawOre = "粗礦", crushed = "粉碎礦石", crushedPurified = "洗淨礦石",
    crushedCentrifuged = "離心礦石", dustImpure = "含雜粉", dustPure = "洗淨粉"}

local gpu
local function put(x, y, text, color)
    gpu.setForeground(color or white)
    gpu.set(x, y, text)
end
local function putRight(x, y, w, text, color)
    text = gui.truncate(text, w)
    put(x + w - gui.textWidth(text), y, text, color)
end
local function number(value)
    value = tonumber(value)
    if value == nil then return "?" end
    local text = tostring(math.floor(math.abs(value) + 0.5)):reverse():gsub("(%d%d%d)", "%1,"):reverse()
    if text:sub(1, 1) == "," then text = text:sub(2) end
    return (value < 0 and "-" or "") .. text
end
local function drawFrame(w, h, title)
    put(1, 1, "┌─", frame)
    put(3, 1, " " .. title .. " ", white)
    local used = 2 + gui.textWidth(title) + 2
    put(1 + used, 1, string.rep("─", math.max(0, w - used - 1)) .. "┐", frame)
    for row = 2, h - 1 do
        put(1, row, "│", frame)
        put(w, row, "│", frame)
    end
    put(1, h, "└" .. string.rep("─", w - 2) .. "┘", frame)
end

local function machineState(m)
    local problems = tonumber(m.problems) or 0
    if problems > 0 then return "維修 " .. problems, red, red end
    if m.state == "BROKEN" then return "故障", red, red end
    if m.state == "ON" then return "運轉", green, green end
    if m.state == "IDLE" then return "閒置", yellow, yellow end
    if m.state == "NOT FOUND" then return "找不到", label, label end
    return "停機", label, label
end

local function drawStages(x, y, w, bottom, data)
    local total = tonumber(data.total) or 0
    put(x, y, "子網路礦物", label)
    putRight(x, y, w, number(total), white)
    local row = y + 2
    if row > bottom then return row end
    put(x, row, "各階段", white)
    row = row + 1
    local kinds = type(data.kinds) == "table" and data.kinds or {}
    local barW = math.max(4, w - 10 - 18)
    for _, kind in ipairs(kindOrder) do
        if row > bottom then break end
        local count = tonumber(kinds[kind]) or 0
        local share = total > 0 and count / total or 0
        put(x, row, kindLabels[kind], white)
        local filled = math.floor(barW * share + 0.5)
        put(x + 10, row, string.rep("█", filled), cyan)
        put(x + 10 + filled, row, string.rep("░", barW - filled), dim)
        put(x + 10 + barW + 1, row, string.format("%10s", number(count)), white)
        putRight(x, row, w, math.floor(share * 100 + 0.5) .. "%", label)
        row = row + 1
    end
    return row + 1
end

local function drawMachines(x, y, w, bottom, data)
    local list = {}
    for _, m in pairs(type(data.machines) == "table" and data.machines or {}) do
        if type(m) == "table" then table.insert(list, m) end
    end
    table.sort(list, function(a, b) return tostring(a.name) < tostring(b.name) end)
    if y > bottom then return y end
    put(x, y, #list > 0 and ("機器 " .. #list .. " 台") or "機器", white)
    local row = y + 1
    if #list == 0 and row <= bottom then
        put(x, row, gui.truncate("還沒有勾選礦物機器（在礦物處理設定頁）", w), label)
        return row + 1
    end
    for i, m in ipairs(list) do
        if row > bottom then break end
        if i < #list and row == bottom then
            put(x, row, gui.truncate("……還有 " .. (#list - i + 1) .. " 台", w), label)
            row = row + 1
            break
        end
        local text, dot, color = machineState(m)
        put(x, row, "●", dot)
        put(x + 2, row, gui.truncate(tostring(m.name or "?"), math.max(1, w - 12)), white)
        putRight(x, row, w, text, color)
        row = row + 1
    end
    return row + 1
end

local function drawFooter(x, y, w, data)
    put(x, y, "總耗電", label)
    put(x + 8, y, number(data.euPerTick) .. " EU/t", yellow)
    local need = tonumber(data.needMaintenance) or 0
    if need > 0 then putRight(x, y, w, need .. " 台需要維修", red) end
end

function orePanel.draw(target, width, height, data, host)
    gpu = target
    data = type(data) == "table" and data or {}
    pcall(gpu.setActiveBuffer, 0)
    gpu.setBackground(0x000000)
    gpu.fill(1, 1, width, height, " ")
    drawFrame(width, height, "礦物處理" .. (host and ("（" .. tostring(host) .. "）") or ""))
    local x0, w0, bottom = 3, width - 4, height - 1
    if width < 90 then
        local row = drawStages(x0, 3, w0, bottom - 2, data)
        drawMachines(x0, row, w0, bottom - 2, data)
        drawFooter(x0, bottom, w0, data)
    else
        local half = math.floor((w0 - 3) / 2)
        drawStages(x0, 3, half, bottom - 2, data)
        for row = 3, bottom - 2 do put(x0 + half + 1, row, "│", frame) end
        drawMachines(x0 + half + 3, 3, w0 - half - 3, bottom - 2, data)
        drawFooter(x0, bottom, w0, data)
    end
    gpu.setForeground(white)
end

return orePanel
