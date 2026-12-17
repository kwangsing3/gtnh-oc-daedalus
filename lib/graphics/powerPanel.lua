--電力監控面板（定案草稿：artifact「Daedalus 電力監控模擬」）。只用 feed 的 "power" 資料畫（server/feed.lua），
--所以 Main、子主機、顯示端都能畫；直接畫在 GPU 的緩衝區 0，不開 GPU 緩衝區。
--版面依螢幕大小選（以草稿的幾種比例為準）：
--  寬 >= 130（3、4 格寬，使用者定案；以前 140，4×3 的 133 會變表格版）：左「總計」框（總儲電、輸入輸出、無線、維修、來源數、歷史圖），右「各主機」框（每台 3 列）。
--  寬 >= 120：總計在上、歷史圖、各主機表格（主機｜類型｜狀態｜儲電｜淨流量｜預估｜回報）。
--  寬 >= 90：總計、歷史圖、各主機每台 3 列、兩欄。
--  其他（50 格寬）：高度夠時每台 3 列，不夠時每台 1 列（名稱＋長條＋%），歷史圖放最下面。
--  local powerPanel = require("lib.graphics.powerPanel")
--  powerPanel.draw(gpu, width, height, power)   power = {total, sources, history}；錯誤由呼叫端 pcall
local gui = require("lib.graphics.gui")
local computer = require("computer")

local powerPanel = {}

local frame, white, label, green, red, yellow = 0x5A5A5A, 0xFFFFFF, 0x7A7A7A, 0x4EE07A, 0xFF5A5A, 0xFFC940
local magenta, cyan, empty, text = 0xFF40FF, 0x40D8FF, 0x2A2A2A, 0xD0D0D0

local gpu = nil
local function put(x, y, s, color)
    gpu.setForeground(color or text)
    gpu.set(x, y, s)
end
local function right(x2, y, s, color) put(x2 - gui.textWidth(s) + 1, y, s, color) end

local function num(value)
    value = tonumber(value)
    if value == nil then return "-" end
    local abs = math.abs(value)
    for _, unit in ipairs({{1e15, "P"}, {1e12, "T"}, {1e9, "G"}, {1e6, "M"}, {1e3, "k"}}) do
        if abs >= unit[1] then
            local v = value / unit[1]
            return (math.abs(v) >= 100 and string.format("%.0f", v) or string.format("%.1f", v):gsub("%.0$", "")) .. unit[2]
        end
    end
    return tostring(math.floor(value + 0.5))
end
local function signed(value)
    value = tonumber(value) or 0
    return (value >= 0 and "+" or "") .. num(value) .. "/t"
end

--淨流量取近 averageSeconds 秒的平均（使用者定案：數字不要每秒跳）；畫的時候依經過的時間更新，
--超過 resetSeconds 沒畫就重來。每個來源與總計各一份，只存在記憶體。
local averageSeconds, resetSeconds = 30, 120
local averages = {}
local function smooth(key, value)
    local now = computer.uptime()
    local entry = averages[key]
    if entry == nil or now - entry.t > resetSeconds then
        entry = {v = value, t = now}
        averages[key] = entry
    else
        entry.v = entry.v + (1 - math.exp(-(now - entry.t) / averageSeconds)) * (value - entry.v)
        entry.t = now
    end
    return entry.v
end

local function duration(seconds)
    seconds = math.floor(seconds)
    local d, h, m = math.floor(seconds / 86400), math.floor(seconds % 86400 / 3600), math.floor(seconds % 3600 / 60)
    if d > 0 then return d .. "天" .. h .. "時" end
    if h > 0 then return h .. "時" .. m .. "分" end
    return math.max(1, m) .. "分"
end
--預估用：以 10 分鐘為一格（使用者定案：不要每秒跳），10 分鐘內寫「10分內」
local function etaDuration(seconds)
    seconds = math.floor(seconds)
    if seconds < 600 then return "10分內" end
    local d, h, m = math.floor(seconds / 86400), math.floor(seconds % 86400 / 3600), math.floor(seconds % 3600 / 600) * 10
    if d > 0 then return d .. "天" .. h .. "時" end
    if h > 0 then return h .. "時" .. (m > 0 and (m .. "分") or "") end
    return m .. "分"
end
--充滿／耗盡的預估（淨流量是 EU/t，一秒 20 tick）。
local function eta(stored, capacity, net)
    stored, capacity, net = tonumber(stored), tonumber(capacity), tonumber(net)
    if not stored or not capacity or not net or net == 0 or capacity <= 0 then return "—" end
    if net > 0 then
        if stored >= capacity then return "已滿" end
        return "滿 " .. etaDuration((capacity - stored) / net / 20)
    end
    if stored <= 0 then return "已空" end
    return "空 " .. etaDuration(stored / -net / 20)
end

local function bar(x, y, width, ratio, color)
    if width < 1 then return end
    local filled = math.max(0, math.min(width, math.floor(width * (tonumber(ratio) or 0) + 0.5)))
    put(x, y, string.rep("█", filled), color)
    put(x + filled, y, string.rep("░", width - filled), empty)
end

local function box(x, y, w, h, title)
    put(x, y, "┌─", frame)
    put(x + 2, y, " " .. title .. " ", white)
    local used = 2 + gui.textWidth(title) + 2
    put(x + used, y, string.rep("─", math.max(0, w - used - 1)) .. "┐", frame)
    for row = y + 1, y + h - 2 do
        put(x, row, "│", frame)
        put(x + w - 1, row, "│", frame)
    end
    put(x, y + h - 1, "└" .. string.rep("─", w - 2) .. "┘", frame)
end

local function ratioOf(status)
    local s, c = tonumber(status and status.storedEU), tonumber(status and status.EUCapacity)
    if s and c and c > 0 then return s / c end
    return nil
end

--每台的顯示資料：顏色、狀態文字、類型、標籤。
local function describe(source)
    local status = source.status or {}
    local stateName = type(status.state) == "table" and status.state.name or status.state
    local info = {name = tostring(source.name), status = status, ratio = ratioOf(status),
        net = smooth("source|" .. tostring(source.name), (tonumber(status.EUIn) or 0) - (tonumber(status.EUOut) or 0))}
    info.kind = tostring(status.name or ""):find("Lapotronic") and "LSC" or "電池箱"
    if source.isLocal then
        info.tag, info.tagColor = "本機", magenta
    elseif tonumber(source.depth) and tonumber(source.depth) > 1 then
        info.tag, info.tagColor = "經" .. math.floor(tonumber(source.depth) - 1) .. "層中繼", label
    end
    if source.stale then
        info.color, info.state = label, "離線 " .. duration(tonumber(source.secondsAgo) or 0) .. "前"
        info.offline = true
    elseif (tonumber(status.problems) or 0) > 0 or stateName == "BROKEN" then
        info.color, info.state = red, "維修 " .. tostring(math.floor(tonumber(status.problems) or 0))
    elseif stateName == "OFF" then
        info.color, info.state = yellow, "停用"
    elseif stateName == "NOT FOUND" or info.ratio == nil then
        info.color, info.state = label, "沒有讀值"
        info.offline = true
    else
        info.color, info.state = green, "運作"
    end
    if source.isLocal then
        info.ago = "本機"
    elseif not source.stale then
        info.ago = math.floor(tonumber(source.secondsAgo) or 0) .. "秒前"
    else
        info.ago = duration(tonumber(source.secondsAgo) or 0) .. "前"
    end
    return info
end

--標題列：● 名稱 類型 標籤 …… 狀態（右對齊到 x2）
local function hostHeader(x, x2, y, info)
    put(x, y, "●", info.color)
    local name = gui.truncate(info.name, math.max(4, x2 - x - 20))
    put(x + 2, y, name, info.offline and label or white)
    local cx = x + 3 + gui.textWidth(name)
    put(cx, y, info.kind, label)
    cx = cx + gui.textWidth(info.kind) + 1
    if info.tag and cx + gui.textWidth(info.tag) < x2 - gui.textWidth(info.state) - 1 then put(cx, y, info.tag, info.tagColor) end
    right(x2, y, info.state, info.color)
end

--每台 3 列：標題、長條＋%、儲電＋淨流量＋預估。
local function hostCard(x, x2, y, info)
    hostHeader(x, x2, y, info)
    local pct = info.ratio and string.format("%3d%%", math.floor(info.ratio * 100 + 0.5)) or "  -"
    bar(x, y + 1, x2 - x + 1 - 7, info.ratio or 0, info.offline and label or cyan)
    right(x2, y + 1, pct)
    local s = info.status
    local amount = num(s.storedEU) .. "/" .. num(s.EUCapacity)
    put(x, y + 2, amount, label)
    put(x + gui.textWidth(amount) + 2, y + 2, "淨 " .. signed(info.net), info.offline and label or (info.net >= 0 and green or red))
    right(x2, y + 2, info.offline and "—" or eta(s.storedEU, s.EUCapacity, info.net), info.offline and label or text)
end

--每台 1 列：● 名稱 長條 %
local function hostLine(x, x2, y, info)
    put(x, y, "●", info.color)
    put(x + 2, y, gui.truncate(info.name, 14), info.offline and label or text)
    local pct = info.ratio and string.format("%3d%%", math.floor(info.ratio * 100 + 0.5)) or "  -"
    bar(x + 18, y, x2 - x - 18 - 6, info.ratio or 0, info.offline and label or cyan)
    right(x2, y, pct)
end

--總計區：回傳用掉的列數。
local function totals(x, x2, y, power, tall)
    local total = power.total or {}
    local ratio = ratioOf(total)
    local row = y
    put(x, row, "總儲電")
    right(x2, row, ratio and string.format("%s / %s EU  %d%%", num(total.storedEU), num(total.EUCapacity), math.floor(ratio * 100 + 0.5)) or "沒有電力資料", ratio and white or label)
    row = row + 1
    for _ = 1, tall and 2 or 1 do
        bar(x, row, x2 - x + 1, ratio or 0, magenta)
        row = row + 1
    end
    local net = smooth("total", (tonumber(total.EUIn) or 0) - (tonumber(total.EUOut) or 0))
    put(x, row, "輸入", label) put(x + 5, row, signed(total.EUIn), green)
    local ox = x + 5 + gui.textWidth(signed(total.EUIn)) + 2
    put(ox, row, "輸出", label) put(ox + 5, row, signed(-(tonumber(total.EUOut) or 0)), red)
    ox = ox + 5 + gui.textWidth(signed(-(tonumber(total.EUOut) or 0))) + 2
    put(ox, row, "淨", label) put(ox + 3, row, signed(net), net >= 0 and green or red)
    local estimate = "總計 " .. eta(total.storedEU, total.EUCapacity, net)
    if x2 - (ox + 3 + gui.textWidth(signed(net))) > gui.textWidth(estimate) + 2 then
        right(x2, row, estimate)
    else
        row = row + 1
        put(x, row, estimate)
    end
    row = row + 1
    if (tonumber(total.wirelessEU) or 0) > 0 then
        put(x, row, "無線 EU", label)
        right(x2, row, num(total.wirelessEU) .. " EU", cyan)
        row = row + 1
    end
    return row - y
end

--總儲電的歷史圖（最近 2 小時，每 30 秒一點），高 rows 列（含底下說明 1 列）。
local blocks = {" ", "▁", "▂", "▃", "▄", "▅", "▆", "▇", "█"}
local function history(x, x2, y, rows, list)
    local width = x2 - x + 1
    local graphRows = rows - 1
    if graphRows < 1 or width < 4 then return end
    list = list or {}
    local values = {}
    for i = math.max(1, #list - width + 1), #list do table.insert(values, tonumber(list[i]) or 0) end
    local lo, hi = math.huge, -math.huge
    for _, v in ipairs(values) do lo, hi = math.min(lo, v), math.max(hi, v) end
    if #values == 0 then
        put(x, y + graphRows, "總儲電 近 2 小時：還沒有資料", label)
        return
    end
    local span = hi - lo
    local base, top = lo, hi
    if span < 0.02 then base, top = math.max(0, lo - 0.01), math.min(1, hi + 0.01) end
    local offset = width - #values
    gpu.setForeground(magenta)
    for r = 1, graphRows do
        local line = {}
        for c = 1, width do
            local v = values[c - offset]
            if v == nil then
                line[c] = " "
            else
                local level = math.floor((v - base) / math.max(1e-9, top - base) * graphRows * 8 + 0.5)
                local cell = level - (graphRows - r) * 8
                line[c] = blocks[math.max(0, math.min(8, cell)) + 1]
            end
        end
        gpu.set(x, y + r - 1, table.concat(line))
    end
    put(x, y + graphRows, "總儲電 近 2 小時", label)
    right(x2, y + graphRows, string.format("高 %d%%  低 %d%%", math.floor(hi * 100 + 0.5), math.floor(lo * 100 + 0.5)), label)
end

local function counts(infos)
    local ok, off, problems = 0, 0, 0
    for _, info in ipairs(infos) do
        if info.offline then off = off + 1 else ok = ok + 1 end
        problems = problems + (tonumber(info.status.problems) or 0)
    end
    return ok, off, problems
end

function powerPanel.draw(target, width, height, power)
    gpu = target
    power = type(power) == "table" and power or {}
    pcall(gpu.setActiveBuffer, 0)
    gpu.setBackground(0x000000)
    gpu.fill(1, 1, width, height, " ")
    local infos = {}
    for _, source in ipairs(power.sources or {}) do table.insert(infos, describe(source)) end
    box(1, 1, width, height, "電力")
    local x, x2 = 3, width - 2
    local top, bottom = 3, height - 2

    if width >= 130 then
        local leftW = 52
        box(3, top, leftW, height - 4, "總計")
        local lx, lx2 = 5, 3 + leftW - 3
        local used = totals(lx, lx2, top + 2, power, true)
        local row = top + 2 + used + 1
        local ok, off, problems = counts(infos)
        put(lx, row, "維修問題", label) right(lx2, row, tostring(problems), problems > 0 and red or green)
        put(lx, row + 1, "來源", label) right(lx2, row + 1, ok .. " 運作 · " .. off .. " 離線")
        history(lx, lx2, row + 3, height - 3 - (row + 3), power.history)
        local rx = 3 + leftW + 2
        box(rx, top, width - 2 - rx + 1, height - 4, "各主機")
        local hx, hx2, hy = rx + 2, width - 5, top + 2
        for i, info in ipairs(infos) do
            if hy + 2 > height - 4 then put(hx, height - 4, "……還有 " .. (#infos - i + 1) .. " 台", label) break end
            hostCard(hx, hx2, hy, info)
            hy = hy + 5
        end
        if #infos == 0 then put(hx, hy, "還沒有電力來源", label) end
        return
    end

    local row = top + totals(x, x2, top, power, height >= 40)
    local remaining = bottom - row + 1
    if width >= 90 then
        local graph = math.max(0, math.min(16, remaining - (width >= 120 and (2 + #infos * 3) or (math.ceil(#infos / 2) * 5)) - 1))
        if graph >= 4 then
            history(x, x2, row + 1, graph, power.history)
            row = row + 1 + graph + 1
        else
            row = row + 1
        end
        if width >= 120 then
            local cols = {x, x + 18, x + 26, x + 40, x + 82, x + 94, x + 108}
            local heads = {"主機", "類型", "狀態", "儲電", "淨流量", "預估", "回報"}
            for i, h in ipairs(heads) do put(cols[i], row, h, label) end
            put(x, row + 1, string.rep("─", x2 - x + 1), frame)
            row = row + 2
            local gap = (bottom - row + 1) >= #infos * 3 and 3 or 1
            for i, info in ipairs(infos) do
                if row > bottom then put(x, bottom, "……還有 " .. (#infos - i + 1) .. " 台", label) break end
                put(cols[1], row, "●", info.color)
                put(cols[1] + 2, row, gui.truncate(info.name, 15), info.offline and label or white)
                put(cols[2], row, info.kind, label)
                put(cols[3], row, gui.truncate(info.state, 13), info.color)
                bar(cols[4], row, 36, info.ratio or 0, info.offline and label or cyan)
                put(cols[4] + 37, row, info.ratio and string.format("%3d%%", math.floor(info.ratio * 100 + 0.5)) or "  -")
                put(cols[5], row, signed(info.net), info.offline and label or (info.net >= 0 and green or red))
                put(cols[6], row, info.offline and "—" or eta(info.status.storedEU, info.status.EUCapacity, info.net))
                put(cols[7], row, info.tag == "本機" and "本機" or info.ago, info.tag == "本機" and magenta or label)
                row = row + gap
            end
        else
            local colW = math.floor((x2 - x + 1 - 4) / 2)
            for i, info in ipairs(infos) do
                local column = (i - 1) % 2
                if row + 2 > bottom then put(x, bottom, "……還有 " .. (#infos - i + 1) .. " 台", label) break end
                local cx = x + column * (colW + 4)
                hostCard(cx, cx + colW - 1, row, info)
                if column == 1 then row = row + 5 end
            end
        end
        if #infos == 0 then put(x, row, "還沒有電力來源", label) end
        return
    end

    --窄螢幕：每台 3 列放得下就用，否則每台 1 列；歷史圖放最下面。
    local detail = remaining >= #infos * 4 + 6
    local per = detail and 4 or 2
    local graph = math.max(0, math.min(12, remaining - #infos * per - 1))
    if graph < 3 and not detail then
        per = 1
        graph = math.max(0, math.min(12, remaining - #infos - 1))
    end
    row = row + 1
    local stop = graph >= 3 and (bottom - graph) or bottom
    for i, info in ipairs(infos) do
        if row + (detail and 2 or 0) > stop then put(x, stop, "……還有 " .. (#infos - i + 1) .. " 台", label) break end
        if detail then hostCard(x, x2, row, info) else hostLine(x, x2, row, info) end
        row = row + per
    end
    if #infos == 0 then put(x, row, "還沒有電力來源", label) end
    if graph >= 3 then history(x, x2, bottom - graph + 1, graph, power.history) end
end

return powerPanel
