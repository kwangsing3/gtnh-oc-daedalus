--合成計時面板：AE 合成 CPU 裡各物品每批的耗時（資料是 modules.tools.craftTiming 的回報）。
--  craftPanel.draw(gpu, width, height, data, host)   錯誤由呼叫端 pcall；回傳 {clock = 更新時間那一格}（panelKit.drawClock）
--外框「合成計時」，右上「更新 HH:MM:SS」；第 2 列 追蹤台數、輪詢間隔、一輪花多久（錯誤時紅字）。
--自動清空過卡單時第 3 列起每筆一列（最多 3 筆）：時間、哪台 CPU、退回幾種；CPU 清單往下移。
--每台 CPU 一段：● 名稱 → 成品、已跑多久、精度；下面每個物品一列（在途的排前，等最久的最上面）：
--  寬 ≥ 90：物品｜在途（批數/數量）｜最久在途｜完成批數｜平均｜最長｜上一批
--  更窄：  物品｜在途批數｜平均
--成品那一列標「成品」；CPU 沒接合成監控器時寫「成品不明」（成品也混在列表裡），開著卡單自動清空時寫「無法判斷卡單」。
--寬 ≥ 120 時「最近完成」放右欄，否則接在最下面（放得下才畫）。只用傳進來的 gpu 畫（panelKit）。
local gui = require("lib.graphics.gui")
local panelKit = require("lib.graphics.panelKit")

local craftPanel = {}

local c = panelKit.colors
local pen = panelKit.pen({empty = c.dim})
local put, putRight, line, drawFrame = pen.put, pen.putRight, pen.line, pen.frame

local function duration(seconds)
    seconds = tonumber(seconds)
    if seconds == nil then return "-" end
    seconds = math.floor(seconds + 0.5)
    if seconds < 60 then return seconds .. "秒" end
    if seconds < 3600 then return string.format("%d分%02d", seconds // 60, seconds % 60) end
    return string.format("%d時%02d", seconds // 3600, (seconds % 3600) // 60)
end

local function count(value)
    value = tonumber(value) or 0
    if value >= 1e6 then return string.format("%.1fM", value / 1e6) end
    if value >= 1e4 then return string.format("%.1fk", value / 1e3) end
    return tostring(math.floor(value))
end

local function cpuList(data)
    local list = {}
    for key, value in pairs(data) do
        local index = tostring(key):match("^cpu:(%d+)$")
        if index and type(value) == "table" then table.insert(list, {index = tonumber(index), cpu = value}) end
    end
    table.sort(list, function(a, b) return a.index < b.index end)
    return list
end

--表頭與每列的欄位（寬版）：{標題, 寬}，物品欄吃剩下的寬度
local wideColumns = {{"在途", 12}, {"最久", 8}, {"完成", 5}, {"平均", 8}, {"最長", 8}, {"上批", 8}}

local function drawRow(x, y, w, row, wide)
    local name = tostring(row.l or "?")
    local color = row.p and c.cyan or c.white
    if row.p then name = name .. "（成品）" end
    local waiting = tonumber(row.b) or 0
    if wide then
        local fixed = 0
        for _, column in ipairs(wideColumns) do fixed = fixed + column[2] end
        local nameWidth = math.max(8, w - fixed)
        put(x, y, gui.truncate(name, nameWidth - 1), color)
        local cx = x + nameWidth
        local cells = {
            waiting > 0 and (waiting .. "批/" .. count(row.q)) or "-",
            waiting > 0 and duration(row.w) or "-",
            tostring(row.c or 0), duration(row.a), duration(row.m), duration(row.x)
        }
        local colors = {waiting > 0 and c.yellow or c.label, waiting > 0 and c.yellow or c.label, c.white, c.green, c.label, c.label}
        for i, column in ipairs(wideColumns) do
            putRight(cx, y, column[2] - 1, cells[i], colors[i])
            cx = cx + column[2]
        end
    else
        local right = (waiting > 0 and ("在途" .. waiting .. " ") or "") .. "均" .. duration(row.a)
        line(x, y, w, name, color, right, waiting > 0 and c.yellow or c.green)
    end
end

local function drawHeader(x, y, w, wide)
    if not wide then return end
    local fixed = 0
    for _, column in ipairs(wideColumns) do fixed = fixed + column[2] end
    local nameWidth = math.max(8, w - fixed)
    put(x, y, "物品", c.label)
    local cx = x + nameWidth
    for _, column in ipairs(wideColumns) do
        putRight(cx, y, column[2] - 1, column[1], c.label)
        cx = cx + column[2]
    end
end

--畫各 CPU，回傳用到第幾列
local function drawCpus(x, y, w, bottom, cpus, purge)
    local wide = w >= 70
    for n, item in ipairs(cpus) do
        if y > bottom then
            put(x, bottom, gui.truncate("……還有 " .. (#cpus - n + 1) .. " 台 CPU（畫面放不下）", w), c.label)
            return bottom
        end
        local cpu = item.cpu
        local title = "● " .. tostring(cpu.n and cpu.n ~= "" and cpu.n or ("CPU " .. item.index))
        local target = cpu.f and ("→ " .. cpu.f) or (cpu.mon == false and (purge and "無法判斷卡單（沒接合成監控器）" or "成品不明（沒接合成監控器）") or "")
        local right = "已跑 " .. duration(cpu.age) .. (tonumber(cpu.prec) and tonumber(cpu.prec) > 0 and ("  精度 ±" .. duration(cpu.prec)) or "")
        line(x, y, w, title .. "  " .. target, c.white, right, c.label)
        put(x, y, "●", c.green)
        y = y + 1
        if wide and y <= bottom then
            drawHeader(x + 2, y, w - 2, wide)
            y = y + 1
        end
        local rows = cpu.rows or {}
        if #rows == 0 and y <= bottom then
            put(x + 2, y, "還沒看到投料或交回", c.label)
            y = y + 1
        end
        for _, row in ipairs(rows) do
            if y > bottom then break end
            drawRow(x + 2, y, w - 2, row, wide)
            y = y + 1
        end
        if cpu.more and y <= bottom then
            put(x + 2, y, "……還有 " .. tostring(cpu.more) .. " 項", c.label)
            y = y + 1
        end
        y = y + 1
    end
    return y
end

local function drawRecent(x, y, w, bottom, recent)
    if y > bottom then return end
    put(x, y, "最近完成", c.white)
    y = y + 1
    if #recent == 0 then
        if y <= bottom then put(x, y, "還沒有", c.label) end
        return
    end
    for _, entry in ipairs(recent) do
        if y > bottom then return end
        local title = tostring(entry.f or entry.n or "?")
        line(x, y, w, title, c.white, duration(entry.d) .. " · " .. tostring(entry.c or 0) .. "批 · " .. tostring(entry.e or 0) .. "分前", c.label)
        y = y + 1
        local slowest = type(entry.top) == "table" and entry.top[1] or nil
        if slowest and y <= bottom then
            line(x + 2, y, w - 2, "最慢 " .. tostring(slowest.l), c.label, "均" .. duration(slowest.a) .. " ×" .. tostring(slowest.c), c.green)
            y = y + 1
        end
    end
end

function craftPanel.draw(target, width, height, data, host)
    pen.bind(target)
    data = type(data) == "table" and data or {}
    drawFrame(width, height, "合成計時" .. (host and host ~= "" and (" · " .. host) or ""))
    local layout = {}
    local clockX = width - 1 - panelKit.clockWidth(" ")
    if clockX >= 2 then layout.clock = {x = clockX, y = 1, pad = " "} end
    panelKit.drawClock(target, layout.clock)
    local x, w, bottom = 3, width - 4, height - 1
    if data.error then
        put(x, 2, gui.truncate(tostring(data.error), w), c.red)
    else
        local text = "追蹤 " .. tostring(data.watching or 0) .. " 台 · 每 " .. tostring(data.poll or "?") .. " 秒一輪"
        if data.cost then text = text .. " · 一輪 " .. string.format("%.1f", (tonumber(data.cost) or 0) / 1000) .. " 秒" end
        if tonumber(data.skipped) and tonumber(data.skipped) > 0 then text = text .. " · 超過上限沒追蹤 " .. data.skipped .. " 台" end
        put(x, 2, gui.truncate(text, w), c.label)
    end
    local cpus = cpuList(data)
    local recent = type(data.recent) == "table" and data.recent or {}
    local top = 4
    local purged = type(data.purged) == "table" and data.purged or {}
    for i, entry in ipairs(purged) do
        local name = entry.n and entry.n ~= "" and (tostring(entry.n) .. " ") or ""
        line(x, 2 + i, w, "卡單清空 " .. tostring(entry.t or "") .. " CPU " .. name .. "#" .. tostring(entry.i or "?"), c.yellow,
            "退回 " .. tostring(entry.k or 0) .. " 種 · " .. tostring(entry.e or 0) .. "分前", c.label)
        top = 4 + i
    end
    if width >= 120 then
        local rightWidth = 40
        local leftWidth = w - rightWidth - 2
        if #cpus == 0 then put(x, top, "沒有正在合成的 CPU", c.label) else drawCpus(x, top, leftWidth, bottom, cpus, data.purge) end
        for row = top, bottom do put(x + leftWidth + 1, row, "│", c.frame) end
        drawRecent(x + leftWidth + 3, top, rightWidth - 1, bottom, recent)
    else
        local y = top
        if #cpus == 0 then
            put(x, y, "沒有正在合成的 CPU", c.label)
            y = y + 2
        else
            y = drawCpus(x, y, w, bottom, cpus, data.purge)
        end
        drawRecent(x, y, w, bottom, recent)
    end
    return layout
end

return craftPanel
