--自動補貨監控面板（照定案草稿 artifact「Daedalus 自動補貨模擬」）：一台主機的自動補貨回報畫成一整頁。
--自動補貨模組的「補貨監控」畫面與多螢幕的「自動補貨」面板都用它；只用回報資料，不讀模組自己的狀態。
--  stockPanel.draw(gpu, width, height, data, host)   回傳 {clock = 更新時間那一格}（資料沒變時只重畫它，panelKit.drawClock）
--不列逐項庫存（使用者定案）：外框「自動補貨 · ME」，負責／待命、ME 一行「產 耗 淨 儲」、補貨達成率與
--狀態計數（達標、合成中、排隊、缺料、逾時）、需要處理、合成中、排隊、CPU、最近補貨；寬的版面加 ME 近 1 小時產／耗趨勢。
--缺料清單（存檔的缺料紀錄）鋪滿左欄 ME 下面的整塊；一欄時在最下面（使用者定案 2027-01-01）。
--版面依寬度：< 90 一欄；< 125 兩欄（左 ME＋缺料＋最近補貨，右補貨）；更寬三欄（ME＋缺料｜補貨｜最近補貨＋合成 CPU）。
--ME 容量與物品種類數不顯示（使用者定案）。
local gui = require("lib.graphics.gui")
local panelKit = require("lib.graphics.panelKit")
local itemNames = require("lib.utils.itemNames")

local stockPanel = {}

local frame, white, label, green, red, yellow, cyan, magenta, dim =
    0x5A5A5A, 0xFFFFFF, 0x7A7A7A, 0x4EE07A, 0xFF5A5A, 0xFFC940, 0x40D8FF, 0xFF40FF, 0x2A2A2A

local resultLabels = {
    done = {"補完", green}, failed = {"缺料", red}, canceled = {"取消", yellow},
    timeout = {"逾時取消", red}, timeoutKept = {"逾時", yellow}, lost = {"追蹤失敗", red},
    nocpu = {"沒CPU", yellow}, ended = {"已結束", white}
}
local timeoutResults = {timeout = "逾時已取消", timeoutKept = "逾時未取消", lost = "追蹤失敗"}

local gpu
local pen = panelKit.pen({empty = dim})
local put, putRight, line, drawFrame = pen.put, pen.putRight, pen.line, pen.frame

local function number(value)
    value = tonumber(value)
    if value == nil then return "?" end
    local text = tostring(math.floor(math.abs(value) + 0.5)):reverse():gsub("(%d%d%d)", "%1,"):reverse()
    if text:sub(1, 1) == "," then text = text:sub(2) end
    return (value < 0 and "-" or "") .. text
end

local function name(english)
    return itemNames.display(tostring(english or "?"))
end

--右對齊放在 x..x+w-1 的最右邊

--一列「左邊文字 …… 右邊文字」

--右上「更新 HH:MM:SS」（使用者定案：三種版面都有）。row 2 右邊放得下就放那裡，否則放在外框頂線右邊。
--回傳那一格的位置，放不下時 nil。
local function drawClock(w, usedUntil)
    local tw = panelKit.clockWidth()
    local cell = nil
    if usedUntil + 2 + tw <= w - 2 then
        cell = {x = w - 1 - tw, y = 2}
    elseif w >= tw + 20 then
        cell = {x = w - tw - 3, y = 1, pad = " "}
    end
    panelKit.drawClock(gpu, cell)
    return cell
end


--把回報整理成畫面要的東西
local function summarize(data)
    local s = {total = 0, ok = 0, crafting = 0, queued = 0, failed = 0, timeout = 0,
        need = {}, queue = {}, crafts = {}, history = {}, short = {}}
    --最近補貨，新的在前
    for seq, entry in pairs(type(data.history) == "table" and data.history or {}) do
        if type(seq) == "number" and type(entry) == "table" then table.insert(s.history, {seq = seq, entry = entry}) end
    end
    table.sort(s.history, function(a, b) return a.seq > b.seq end)
    local latest = {} --每個物品最近一筆紀錄的結果
    for i = #s.history, 1, -1 do
        latest[tostring(s.history[i].entry.item)] = s.history[i].entry.result
    end

    for key, item in pairs(data) do
        if type(key) == "string" and key:sub(1, 5) == "item:" and type(item) == "table" then
            local english = tostring(item.n or key:sub(6):match("^(.*)|") or key:sub(6))
            local target, stored = tonumber(item.t) or 0, tonumber(item.s)
            local reached = stored ~= nil and stored >= target
            s.total = s.total + 1
            if reached then s.ok = s.ok + 1 end
            --缺料清單（左欄 ME 下面，drawShortages）：缺料紀錄還在就一直列著，不放「需要處理」
            if item.f then
                s.failed = s.failed + 1
                table.insert(s.short, {name = name(english), since = tonumber(item.fs), n = tonumber(item.fn),
                    amount = tonumber(item.fa)})
            end
            if item.c then
                s.crafting = s.crafting + 1
            elseif item.f then
                -- 已列在缺料清單
            elseif timeoutResults[latest[english]] and not reached then
                s.timeout = s.timeout + 1
                table.insert(s.need, {name = name(english), short = "逾時", long = timeoutResults[latest[english]]})
            elseif item.q then
                s.queued = s.queued + 1
                table.insert(s.queue, name(english))
            end
        end
    end
    table.sort(s.need, function(a, b) return a.name < b.name end)
    --最近開始缺料的在前；舊版主機沒帶時間的排最後
    table.sort(s.short, function(a, b)
        if (a.since or -1) ~= (b.since or -1) then return (a.since or -1) > (b.since or -1) end
        return a.name < b.name
    end)
    table.sort(s.queue)
    for _, craft in ipairs(type(data.crafts) == "table" and data.crafts or {}) do
        if type(craft) == "table" then table.insert(s.crafts, craft) end
    end
    --合成中照開始時間排（做最久的在前；使用者定案：分鐘數一起走，順序不會跳），同時開始的照名稱
    table.sort(s.crafts, function(a, b)
        local am, bm = tonumber(a.m) or 0, tonumber(b.m) or 0
        if am ~= bm then return am > bm end
        return tostring(a.i) < tostring(b.i)
    end)
    return s
end

--負責／待命：回傳 左文字, 顏色[, 右文字, 顏色]
local function roleText(data, host)
    if data.role == "standby" then
        return "待命", label, "負責 " .. tostring(data.owner or "?"), magenta
    end
    if not data.enabled then return "自動下單關閉", label end
    return "負責 " .. tostring(host or "本機"), magenta
end

--ME 一行：ME 產 X  耗 Y  淨 ±Z …… 儲 N%
local function drawMeLine(x, y, w, data)
    local p = type(data.power) == "table" and data.power or {}
    put(x, y, "ME", label)
    if p.injection == nil and p.usage == nil then
        put(x + 3, y, gui.truncate("讀不到 ME 電力", math.max(1, w - 3)), label)
        return
    end
    local cx = x + 3
    local function seg(text, color)
        if cx + gui.textWidth(text) > x + w then return end
        put(cx, y, text, color)
        cx = cx + gui.textWidth(text) + 2
    end
    seg("產 " .. number(p.injection), green)
    seg("耗 " .. number(p.usage), yellow)
    if p.injection and p.usage then
        local net = p.injection - p.usage
        seg("淨 " .. (net >= 0 and "+" or "") .. number(net), net >= 0 and green or red)
    end
    if tonumber(p.stored) and tonumber(p.maxStored) and p.maxStored > 0 then
        local text = "儲 " .. math.floor(p.stored / p.maxStored * 100 + 0.5) .. "%"
        if cx + gui.textWidth(text) <= x + w then putRight(x, y, w, text, white) end
    end
end

local function drawRate(x, y, w, s)
    local rate = s.total > 0 and s.ok / s.total or 0
    local pct = math.floor(rate * 100 + 0.5) .. "%"
    local color = rate >= 0.9 and green or (rate >= 0.6 and yellow or red)
    put(x, y, "補貨達成率", label)
    local barW = w - 12 - 6
    if barW >= 4 then
        local filled = math.floor(barW * rate + 0.5)
        put(x + 12, y, string.rep("█", filled), color)
        put(x + 12 + filled, y, string.rep("░", barW - filled), dim)
    end
    putRight(x, y, w, pct, color)
end

local function drawCounts(x, y, w, s)
    local cx = x
    for _, part in ipairs({{s.ok, "達標", green}, {s.crafting, "合成中", cyan}, {s.queued, "排隊", yellow},
        {s.failed, "缺料", red}, {s.timeout, "逾時", red}}) do
        local text = tostring(part[1])
        local need = gui.textWidth(text) + 1 + gui.textWidth(part[2])
        if cx + need > x + w then break end
        put(cx, y, text, part[3])
        put(cx + gui.textWidth(text) + 1, y, part[2], label)
        cx = cx + need + 2
    end
end

local function cpuText(cpus)
    if type(cpus) ~= "table" then return nil end
    local text = "CPU  補貨 " .. tostring(cpus.stock or 0) .. " · 空閒 " .. tostring(cpus.free or 0)
    if (cpus.reserved or 0) > 0 then
        text = text .. " · 玩家保留 " .. cpus.reserved .. "（使用中 " .. tostring(cpus.reservedBusy or 0) .. "）"
    end
    if (cpus.other or 0) > 0 then text = text .. " · 其他 " .. cpus.other end
    return text
end

--需要處理、合成中、排隊；回傳下一列。long = 寬版的說明文字
local function drawWork(x, y, w, bottom, s, long)
    local row = y
    if #s.need > 0 and row + 1 <= bottom then
        put(x, row, "需要處理", white)
        row = row + 1
        for i, need in ipairs(s.need) do
            if row > bottom then break end
            if i < #s.need and row == bottom then
                put(x, row, gui.truncate("還有 " .. (#s.need - i + 1) .. " 項", w), red)
                row = row + 1
                break
            end
            put(x, row, "●", red)
            line(x + 2, row, w - 2, need.name, white, long and need.long or need.short, red)
            row = row + 1
        end
        row = row + 1
    end
    if (#s.crafts > 0 or #s.queue > 0) and row + 1 <= bottom then
        put(x, row, "合成中", white)
        row = row + 1
        for i, craft in ipairs(s.crafts) do
            if row > bottom then break end
            if i < #s.crafts and row == bottom then
                put(x, row, gui.truncate("還有 " .. (#s.crafts - i + 1) .. " 筆", w), label)
                row = row + 1
                break
            end
            put(x, row, "●", cyan)
            local where = (craft.cpu and (tostring(craft.cpu) .. " · ") or "") .. tostring(tonumber(craft.m) or 0) .. " 分"
            line(x + 2, row, w - 2, name(craft.i), white, where, label)
            row = row + 1
        end
        if #s.queue > 0 and row <= bottom then
            put(x, row, gui.truncate("排隊 " .. #s.queue .. " 項：" .. table.concat(s.queue, "、"), w), yellow)
            row = row + 1
        end
        row = row + 1
    end
    if #s.need == 0 and #s.crafts == 0 and #s.queue == 0 and #s.short == 0 and row <= bottom then
        put(x, row, gui.truncate(s.total > 0 and "全部達標，沒有要處理的" or "還沒有設定補貨目標量", w), label)
        row = row + 2
    end
    return row
end

--缺料清單要幾列（標題＋每項一列，最多 room 列；沒有缺料時 0）
local function shortageHeight(s, room)
    if #s.short == 0 or room < 2 then return 0 end
    return math.min(room, 1 + #s.short)
end
--一項缺料的右半：放得下時「缺料 HH:MM 起 · 試 N 次 · 上次 N」，否則「缺料 · N 次」
local function shortageText(e, nameWidth, w)
    local short = "缺料" .. (e.n and (" · " .. number(e.n) .. " 次") or "")
    if not e.since then return short end
    local ok, clock = pcall(os.date, "%H:%M", e.since)
    if not ok or clock == nil then return short end
    local long = "缺料 " .. tostring(clock) .. " 起" .. (e.n and (" · 試 " .. number(e.n) .. " 次") or "") ..
        (e.amount and (" · 上次 " .. number(e.amount)) or "")
    if gui.textWidth(long) + 1 + math.min(nameWidth, 10) <= w then return long end
    return short
end
--缺料清單（使用者定案 2027-01-01：鋪滿左欄 ME 下面的整塊，中間補貨欄已經太長）：從 y 起畫 h 列（h 由 shortageHeight 算）。
--放不下時最後一列寫「還有 N 項缺料」，完整清單在補貨編輯頁
local function drawShortages(x, y, w, h, s)
    if h <= 0 then return end
    line(x, y, w, "缺料清單", white, #s.short .. " 項", red)
    local rows = h - 1
    for i, e in ipairs(s.short) do
        if i > rows then break end
        local row = y + i
        if i == rows and i < #s.short then
            put(x, row, gui.truncate("還有 " .. (#s.short - i + 1) .. " 項缺料，完整清單在補貨編輯頁", w), red)
            break
        end
        put(x, row, "●", red)
        line(x + 2, row, w - 2, e.name, white, shortageText(e, gui.textWidth(e.name), w - 2), red)
    end
end

local function drawHistory(x, y, w, bottom, s)
    if y > bottom then return end
    put(x, y, "最近補貨", white)
    local row = y + 1
    if #s.history == 0 then
        if row <= bottom then put(x, row, "還沒有紀錄", label) end
        return
    end
    for _, h in ipairs(s.history) do
        if row > bottom then break end
        local e = h.entry
        local ok, clock = pcall(os.date, "%H:%M", tonumber(e.time) or 0)
        clock = ok and tostring(clock) or "--:--"
        local result = resultLabels[e.result] or {tostring(e.result), white}
        local right = result[1] .. ((e.result == "done" and tonumber(e.amount)) and (" +" .. number(e.amount)) or "")
        put(x, row, clock, label)
        line(x + 7, row, w - 7, name(e.item), white, right, result[2])
        row = row + 1
    end
end

--經過時間：「N 分」，一小時以上「H 時 MM 分」；early（開機前就在做）前面加「≥ 」
local function duration(minutes, early)
    minutes = math.max(0, math.floor(tonumber(minutes) or 0))
    local text = minutes < 60 and (minutes .. " 分") or string.format("%d 時 %02d 分", math.floor(minutes / 60), minutes % 60)
    return (early and "≥ " or "") .. text
end
--合成 CPU（使用者定案 2027-01-01：三欄時右欄下 2/3）：每台忙碌的 CPU 一列，左邊成品，右邊 CPU 名稱、補貨／其他、
--已經做多久（Daedalus 自己的計時，做最久的在前，回報時已排好）。放不下時最後一列寫「還有 N 台」
local function drawCpuJobs(x, y, w, bottom, data)
    if y + 1 > bottom then return end
    local jobs = data.cpuJobs
    local busy = #jobs + (tonumber(data.cpuSkipped) or 0)
    local cpus = type(data.cpus) == "table" and data.cpus or {}
    local summary = "忙碌 " .. busy .. " 台" .. (cpus.free and (" · 空閒 " .. tostring(cpus.free) .. " 台") or "")
    line(x, y, w, "合成 CPU", white, summary, label)
    local row = y + 1
    if busy == 0 then
        put(x, row, gui.truncate("沒有忙碌的 CPU", w), label)
        return
    end
    for i, job in ipairs(jobs) do
        if row > bottom then break end
        if row == bottom and i < #jobs then
            put(x, row, gui.truncate("還有 " .. (#jobs - i + 1) .. " 台", w), label)
            return
        end
        if type(job) == "table" then
            local cpu = (job.n ~= nil and job.n ~= "") and tostring(job.n) or "未命名"
            local right = cpu .. " · " .. (job.a and "補貨" or "其他") .. " · " .. duration(job.m, job.e)
            put(x, row, "●", job.a and cyan or white)
            local final = job.f and name(job.f) or "成品不明"
            line(x + 2, row, w - 2, final, job.f and white or label, right, label)
        end
        row = row + 1
    end
    if (tonumber(data.cpuSkipped) or 0) > 0 and row <= bottom then
        put(x, row, gui.truncate("另有 " .. data.cpuSkipped .. " 台沒追蹤（合成計時「最多追蹤CPU」）", w), label)
    end
end

local sparks = {"▁", "▂", "▃", "▄", "▅", "▆", "▇", "█"}
--ME 產電／耗電近 1 小時；回傳下一列
local function drawTrend(x, y, w, bottom, data)
    local points = {}
    for seq, p in pairs(type(data.powerLog) == "table" and data.powerLog or {}) do
        if type(seq) == "number" and type(p) == "table" then table.insert(points, {seq = seq, p = p}) end
    end
    if #points < 2 or y + 3 > bottom then return y end
    table.sort(points, function(a, b) return a.seq < b.seq end)
    local width = math.max(4, w - 4)
    while #points > width do table.remove(points, 1) end
    local low, high = math.huge, -math.huge
    for _, e in ipairs(points) do
        for _, v in ipairs({tonumber(e.p.p) or false, tonumber(e.p.u) or false}) do
            if v then low, high = math.min(low, v), math.max(high, v) end
        end
    end
    if low == math.huge then return y end
    local function series(key)
        local text = {}
        for _, e in ipairs(points) do
            local v = tonumber(e.p[key])
            if v == nil then
                table.insert(text, " ")
            else
                local level = high > low and math.floor((v - low) / (high - low) * 7 + 0.5) + 1 or 4
                table.insert(text, sparks[level])
            end
        end
        return table.concat(text)
    end
    put(x, y, gui.truncate("ME 產電／耗電（近 1 小時）", w), white)
    put(x, y + 1, "產", label)
    put(x + 3, y + 1, series("p"), green)
    put(x, y + 2, "耗", label)
    put(x + 3, y + 2, series("u"), yellow)
    line(x, y + 3, w, "低 " .. number(low), label, "高 " .. number(high) .. " AE/t", label)
    return y + 5
end

function stockPanel.draw(target, width, height, data, host)
    gpu = target
    pen.bind(target)
    data = type(data) == "table" and data or {}
    pcall(gpu.setActiveBuffer, 0)
    gpu.setBackground(0x000000)
    gpu.fill(1, 1, width, height, " ")
    drawFrame(width, height, "自動補貨 · ME")
    local layout = {}
    local s = summarize(data)
    local x0, w0, bottom = 3, width - 4, height - 1
    local roleL, roleLC, roleR, roleRC = roleText(data, host)

    if width < 90 then
        --一欄
        local row = 2
        if roleR then
            line(x0, row, w0, roleL, roleLC, roleR, roleRC)
        else
            putRight(x0, row, w0, roleL, roleLC)
        end
        layout.clock = drawClock(width, width) --一欄時第 2 列已滿，放在外框頂線
        row = row + 1
        local tall = height >= 40
        if tall then
            row = row + 1
            put(x0, row, "ME 電力（AE/t）", white)
            row = row + 1
        end
        drawMeLine(x0, row, w0, data)
        row = row + 2
        if tall then
            put(x0, row, "補貨 " .. s.total .. " 項", white)
            row = row + 1
        end
        drawRate(x0, row, w0, s)
        drawCounts(x0, row + 1, w0, s)
        row = row + 2
        local cpu = cpuText(data.cpus)
        if tall and cpu then
            put(x0, row, gui.truncate(cpu, w0), label)
            row = row + 1
        end
        row = row + 1
        local footer = s.ok > 0 and ("其餘 " .. s.ok .. " 項已達標") or nil
        --一欄沒有左欄：缺料清單放在最下面（頁尾上方），最多佔剩下高度的一半
        local shortH = shortageHeight(s, math.floor((bottom - row) / 2))
        local workBottom = bottom - 1 - (shortH > 0 and shortH + 1 or 0)
        row = drawWork(x0, row, w0, workBottom, s, tall)
        if workBottom - row >= 3 then drawHistory(x0, row, w0, workBottom, s) end
        drawShortages(x0, bottom - shortH, w0, shortH, s)
        if footer then put(x0, bottom, gui.truncate(footer, w0), label) end
        gpu.setForeground(white)
        return layout
    end

    --兩欄或三欄：第 2 列負責／待命，第 3 列分隔線
    put(x0, 2, gui.truncate(roleL, w0), roleLC)
    if roleR then
        put(x0 + gui.textWidth(roleL) + 4, 2, gui.truncate(roleR, math.max(1, w0 - gui.textWidth(roleL) - 4)), roleRC)
    end
    local usedUntil = x0 + gui.textWidth(roleL) - 1
    if roleR then usedUntil = x0 + gui.textWidth(roleL) + 4 + gui.textWidth(roleR) - 1 end
    layout.clock = drawClock(width, usedUntil)
    put(x0, 3, string.rep("─", w0), frame)
    local top = 4
    local footerRow = width >= 125 and bottom or nil
    local columnBottom = footerRow and (bottom - 2) or bottom

    local function divider(x)
        for row = top, columnBottom do put(x, row, "│", frame) end
    end
    local function drawStock(x, w)
        put(x, top, "補貨 " .. s.total .. " 項", white)
        drawRate(x, top + 1, w, s)
        drawCounts(x, top + 2, w, s)
        local row = drawWork(x, top + 4, w, columnBottom, s, true)
        local cpus = data.cpus
        if type(cpus) == "table" and row + 2 <= columnBottom then
            put(x, row, "CPU", white)
            local rows = {{"補貨中", tostring(cpus.stock or 0) .. " 台", cyan}, {"空閒", tostring(cpus.free or 0) .. " 台", green}}
            if (cpus.reserved or 0) > 0 then
                table.insert(rows, {"玩家保留", cpus.reserved .. " 台（使用中 " .. tostring(cpus.reservedBusy or 0) .. "）", label})
            end
            if (cpus.other or 0) > 0 then table.insert(rows, {"其他單", cpus.other .. " 台", label}) end
            for i, r in ipairs(rows) do
                if row + i > columnBottom then break end
                line(x, row + i, w, r[1], white, r[2], r[3])
            end
        end
    end
    local function drawMe(x, w)
        put(x, top, "ME 電力（AE/t）", white)
        drawMeLine(x, top + 1, w, data)
        return drawTrend(x, top + 3, w, columnBottom, data)
    end

    if width < 125 then
        --兩欄：左 ME＋最近補貨，右補貨
        local half = math.floor((w0 - 3) / 2)
        local row = drawMe(x0, half)
        --左欄：ME 下面整塊給缺料清單（使用者定案：鋪滿左欄，ME 那塊面積固定），剩下的列才給最近補貨
        local shortH = shortageHeight(s, columnBottom - row + 1)
        drawShortages(x0, row, half, shortH, s)
        local historyTop = row + (shortH > 0 and shortH + 1 or 0)
        if historyTop + 1 <= columnBottom then drawHistory(x0, historyTop, half, columnBottom, s) end
        divider(x0 + half + 1)
        drawStock(x0 + half + 3, w0 - half - 3)
    else
        --三欄：ME｜補貨｜最近補貨
        local cw = math.floor((w0 - 6) / 3)
        local row = drawMe(x0, cw)
        --左欄：ME 趨勢圖下面到欄底整塊都是缺料清單（使用者定案：鋪滿左欄）
        local shortH = shortageHeight(s, columnBottom - row + 1)
        drawShortages(x0, row, cw, shortH, s)
        divider(x0 + cw + 1)
        drawStock(x0 + cw + 3, cw)
        divider(x0 + 2 * cw + 4)
        --右欄（使用者定案 2027-01-01）：上 1/3 最近補貨，下 2/3 合成 CPU；舊版主機沒有 cpuJobs 時整欄給最近補貨
        local rx, rw = x0 + 2 * cw + 6, w0 - 2 * cw - 6
        if type(data.cpuJobs) == "table" then
            local historyBottom = top + math.floor((columnBottom - top + 1) / 3) - 1
            drawHistory(rx, top, rw, historyBottom, s)
            drawCpuJobs(rx, historyBottom + 2, rw, columnBottom, data)
        else
            drawHistory(rx, top, rw, columnBottom, s)
        end
    end
    if footerRow then
        put(x0, footerRow, gui.truncate("低於目標量 " .. tostring(data.lowPercent or 95) ..
            "% 時下單補到 100%；完整清單在終端機的自動補貨設定頁", w0), label)
    end
    gpu.setForeground(white)
    return layout
end

return stockPanel
