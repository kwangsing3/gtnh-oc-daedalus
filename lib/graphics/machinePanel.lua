--機器監控面板（照定案草稿 artifact「Daedalus 機器顯示模擬」與「機器顯示：62 台模擬」）。
--  machinePanel.draw(gpu, width, height, list)   list = feed 的 machines（server/feed.lua）
--  machinePanel.page()                           目前頁碼的時鐘（畫面簽章用，換頁時才重畫）
--狀態：維修（problems > 0 或 BROKEN）、卡住（stuck）、停機（OFF、找不到）、運轉（active）、其餘閒置。
--沒有「失聯」（使用者定案：子主機看到什麼機器就顯示什麼）。問題機器一律排最前面。
--排序：問題機器（維修、卡住）排最前，其餘照名稱（使用者定案：忙碌率只顯示不排序）。
--版面：寬 < 90 一欄：高 < 40 只列需要處理的，全部正常時寫「全部 N 台正常」加各主機摘要；高 ≥ 40 各主機摘要＋需要處理。
--寬版多頁時頁碼在右上。
--寬 ≥ 90：上面計數與平均忙碌，下面一台一行排成多欄；放不下就每 pageSeconds 秒自動換頁。
--每台那一行：● 名稱 主機 忙碌率條 % 平均EU/t（近 1 小時；欄寬不夠時省略長條）。
--machinePanel.describe(m) -> 狀態文字, 顏色；machinePanel.formatEU(值) -> "12.3k" 這種短字（AR 投影共用）
local gui = require("lib.graphics.gui")
local hostname = require("lib.utils.hostname")
local computer = require("computer")

local machinePanel = {}

local frame, white, label, green, red, yellow, cyan, magenta, dim =
    0x5A5A5A, 0xFFFFFF, 0x7A7A7A, 0x4EE07A, 0xFF5A5A, 0xFFC940, 0x40D8FF, 0xFF40FF, 0x2A2A2A
local pageSeconds = 10

local gpu
local function put(x, y, text, color)
    gpu.setForeground(color or white)
    gpu.set(x, y, text)
end
local function putRight(x, y, w, text, color)
    text = gui.truncate(text, w)
    put(x + w - gui.textWidth(text), y, text, color)
end
local function line(x, y, w, left, leftColor, right, rightColor)
    local rw = right and gui.textWidth(right) or 0
    if left then put(x, y, gui.truncate(left, math.max(1, w - rw - 1)), leftColor) end
    if right then putRight(x, y, w, right, rightColor) end
end
local function bar(x, y, w, ratio, color)
    if w < 1 then return end
    local filled = math.max(0, math.min(w, math.floor(w * (ratio or 0) + 0.5)))
    put(x, y, string.rep("█", filled), color)
    put(x + filled, y, string.rep("░", w - filled), dim)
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

--忙碌率：回報是 0～100 的整數，也收 0～1
local function ratio(value)
    value = tonumber(value)
    if value == nil then return nil end
    if value > 1 then value = value / 100 end
    return math.max(0, math.min(1, value))
end

local kinds = {
    repair = {rank = 1, text = "維修", color = red, problem = true},
    stuck = {rank = 2, text = "卡住", color = red, problem = true},
    off = {rank = 3, text = "停機", color = label},
    idle = {rank = 4, text = "閒置", color = yellow},
    on = {rank = 5, text = "運轉", color = green}
}

local function classify(m)
    if (tonumber(m.problems) or 0) > 0 or m.state == "BROKEN" then return "repair" end
    if m.stuck then return "stuck" end
    if m.state == "OFF" or m.state == "NOT FOUND" or m.state == "MISSING" then return "off" end
    if m.active or m.state == "ON" then return "on" end
    return "idle"
end

local function summarize(list)
    local local_ = hostname.get()
    local s = {machines = {}, counts = {repair = 0, stuck = 0, off = 0, idle = 0, on = 0},
        hosts = {}, hostOrder = {}, problems = 0, m10 = {0, 0}, h1 = {0, 0}}
    for _, m in ipairs(type(list) == "table" and list or {}) do
        if type(m) == "table" then
            local kind = classify(m)
            local entry = {name = tostring(m.name or "?"), host = tostring(m.source or local_), kind = kind,
                problems = tonumber(m.problems) or 0, m10 = ratio(m.m10), h1 = ratio(m.h1),
                eu = tonumber(m.euH1) or tonumber(m.eu10)}
            table.insert(s.machines, entry)
            s.counts[kind] = s.counts[kind] + 1
            if kinds[kind].problem then s.problems = s.problems + 1 end
            if entry.m10 then s.m10[1], s.m10[2] = s.m10[1] + entry.m10, s.m10[2] + 1 end
            if entry.h1 then s.h1[1], s.h1[2] = s.h1[1] + entry.h1, s.h1[2] + 1 end
            local host = s.hosts[entry.host]
            if host == nil then
                host = {name = entry.host, count = 0, problems = 0, h1 = {0, 0}}
                s.hosts[entry.host] = host
                table.insert(s.hostOrder, host)
            end
            host.count = host.count + 1
            if kinds[kind].problem then host.problems = host.problems + 1 end
            if entry.h1 then host.h1[1], host.h1[2] = host.h1[1] + entry.h1, host.h1[2] + 1 end
        end
    end
    --問題機器（維修、卡住）排最前，其餘一律照名稱排（使用者定案：忙碌率只顯示不排序，數值變了位置不動，
    --畫面只需要改數字）
    table.sort(s.machines, function(a, b)
        local pa, pb = kinds[a.kind].problem == true, kinds[b.kind].problem == true
        if pa ~= pb then return pa end
        if pa then
            local ra, rb = kinds[a.kind].rank, kinds[b.kind].rank
            if ra ~= rb then return ra < rb end
        end
        if a.name ~= b.name then return a.name < b.name end
        return tostring(a.host) < tostring(b.host)
    end)
    table.sort(s.hostOrder, function(a, b) return a.name < b.name end)
    return s
end

local function average(pair) return pair[2] > 0 and pair[1] / pair[2] or nil end
local function pct(value) return value and (math.floor(value * 100 + 0.5) .. "%") or "--" end

--平均 EU/t 的短字：850、12.3k、4.5M、1.2G；沒有統計回傳 nil
local function formatEU(value)
    value = tonumber(value)
    if value == nil then return nil end
    if value < 1000 then return tostring(math.floor(value + 0.5)) end
    for _, unit in ipairs({{1e9, "G"}, {1e6, "M"}, {1e3, "k"}}) do
        if value >= unit[1] then
            local n = value / unit[1]
            return (n >= 100 and string.format("%d", math.floor(n + 0.5)) or string.format("%.1f", n)) .. unit[2]
        end
    end
end
machinePanel.formatEU = formatEU

local function statusText(m)
    if m.kind == "repair" and m.problems > 0 then return "維修 " .. m.problems end
    return kinds[m.kind].text
end

--計數：order 的每一項畫成「數字 名稱」，每格 cell 寬
local countOrder = {{"on", "運轉", green}, {"idle", "閒置", yellow}, {"stuck", "卡住", red}, {"repair", "維修", red}, {"off", "停機", label}}
local function drawCounts(x, y, w, s, perRow, cell)
    for i, part in ipairs(countOrder) do
        local col = (i - 1) % perRow
        local row = y + math.floor((i - 1) / perRow) * 2
        local cx = x + col * cell
        if cx + 6 <= x + w then
            local n = s.counts[part[1]]
            put(cx, row, tostring(n), n > 0 and part[3] or label)
            put(cx + #tostring(n) + 2, row, part[2], label)
        end
    end
end

local function drawProblems(x, y, w, bottom, s, withHost)
    local problems = {}
    for _, m in ipairs(s.machines) do
        if kinds[m.kind].problem then table.insert(problems, m) end
    end
    if #problems == 0 then
        if y <= bottom then put(x, y, "沒有需要處理的機器", green) end
        return y + 1
    end
    put(x, y, "需要處理 " .. #problems, white)
    local row = y + 1
    for i, m in ipairs(problems) do
        if row > bottom then break end
        if i < #problems and row == bottom then
            put(x, row, gui.truncate("還有 " .. (#problems - i + 1) .. " 台需要處理", w), yellow)
            row = row + 1
            break
        end
        put(x, row, "●", kinds[m.kind].color)
        local nameW = math.min(gui.textWidth(m.name), math.max(4, w - 16))
        put(x + 2, row, gui.truncate(m.name, nameW), white)
        if withHost then put(x + 3 + nameW, row, gui.truncate(m.host, math.max(1, w - nameW - 12)), label) end
        putRight(x, row, w, statusText(m), kinds[m.kind].color)
        row = row + 1
    end
    return row
end

--feed 的一筆機器（state、problems、active、stuck）→ 狀態文字與顏色（和面板一樣的分類）
function machinePanel.describe(m)
    local kind = classify(m)
    local problems = tonumber(m.problems) or 0
    local text = kinds[kind].text
    if kind == "repair" and problems > 0 then text = text .. " " .. problems end
    return text, kinds[kind].color
end

function machinePanel.page()
    return math.floor(computer.uptime() / pageSeconds)
end

function machinePanel.draw(target, width, height, list)
    gpu = target
    pcall(gpu.setActiveBuffer, 0)
    gpu.setBackground(0x000000)
    gpu.fill(1, 1, width, height, " ")
    drawFrame(width, height, "機器")
    local s = summarize(list)
    local x0, w0, bottom = 3, width - 4, height - 1
    local m10, h1 = average(s.m10), average(s.h1)
    local busy = "10分 " .. pct(m10) .. "  1時 " .. pct(h1)

    if #s.machines == 0 then
        put(x0, 3, gui.truncate("沒有機器資料（要啟用區網連線並設定機器）", w0), label)
        gpu.setForeground(white)
        return
    end

    if width < 90 then
        local tall = height >= 40
        put(x0, 2, gui.truncate(#s.machines .. " 台 · " .. #s.hostOrder .. " 主機", w0), label)
        local cell = math.floor(w0 / 3)
        drawCounts(x0, 3, w0, s, 3, cell)
        put(x0, 7, "平均忙碌", label)
        putRight(x0, 7, w0, busy, white)
        local row = 8
        if not tall and s.problems == 0 then
            --全部正常（使用者定案）：寫「全部 N 台正常」，下面列各主機摘要（每台主機一列）
            bar(x0, row, w0, h1 or m10, magenta)
            row = row + 2
            put(x0, row, "全部 " .. #s.machines .. " 台正常", green)
            row = row + 2
            for i, host in ipairs(s.hostOrder) do
                if row > bottom then break end
                if row == bottom and i < #s.hostOrder then
                    put(x0, row, gui.truncate("……還有 " .. (#s.hostOrder - i + 1) .. " 台主機", w0), label)
                    break
                end
                local avg = average(host.h1)
                local nameW = math.min(14, math.floor(w0 / 3))
                put(x0, row, gui.truncate(host.name, nameW), magenta)
                put(x0 + nameW + 1, row, string.format("%3d 台", host.count), label)
                local bx = x0 + nameW + 8
                local barW = math.max(1, w0 - (bx - x0) - 6)
                bar(bx, row, barW, avg, magenta)
                putRight(x0, row, w0, pct(avg), white)
                row = row + 1
            end
        elseif not tall then
            bar(x0, row, w0, h1 or m10, magenta)
            row = row + 2
            local footer = s.problems < #s.machines and ("其餘 " .. (#s.machines - s.problems) .. " 台正常 · 大螢幕看全部") or nil
            drawProblems(x0, row, w0, footer and bottom - 2 or bottom, s, true)
            if footer then put(x0, bottom, gui.truncate(footer, w0), label) end
        else
            row = row + 1
            put(x0, row, "各主機", white)
            row = row + 1
            for _, host in ipairs(s.hostOrder) do
                if row + 1 > bottom - 4 then break end
                line(x0, row, w0, host.name, magenta, host.count .. " 台", label)
                local avg = average(host.h1)
                local barW = math.max(4, w0 - 18)
                bar(x0, row + 1, barW, avg, magenta)
                put(x0 + barW + 1, row + 1, string.format("%4s", pct(avg)), white)
                if host.problems > 0 then putRight(x0, row + 1, w0, host.problems .. " 待處理", red) end
                row = row + 3
            end
            drawProblems(x0, row, w0, bottom, s, true)
        end
        gpu.setForeground(white)
        return
    end

    --寬：第 2 列計數＋平均忙碌，第 3 列分隔線，下面一台一行排成多欄
    local busyText = "平均忙碌 " .. busy
    drawCounts(x0, 2, w0 - gui.textWidth(busyText) - 2, s, 5, math.max(10, math.floor((w0 - gui.textWidth(busyText) - 2) / 5)))
    putRight(x0, 2, w0, busyText, white)
    put(x0, 3, string.rep("─", w0), frame)
    local top = 4
    local rows = bottom - top -- 留最後一列給頁碼與說明
    local colW = 38
    local cols = math.max(1, math.floor((w0 + 2) / (colW + 2)))
    colW = math.floor((w0 + 2) / cols) - 2
    local perPage = math.max(1, rows * cols)
    local pages = math.max(1, math.ceil(#s.machines / perPage))
    local page = pages > 1 and (machinePanel.page() % pages) or 0
    for i = page * perPage + 1, math.min(#s.machines, (page + 1) * perPage) do
        local index = i - page * perPage - 1
        local col, r = math.floor(index / rows), index % rows
        local x, y = x0 + col * (colW + 2), top + r
        local m = s.machines[i]
        local k = kinds[m.kind]
        put(x, y, "●", k.color)
        local nameW = math.min(16, colW - 20)
        put(x + 2, y, gui.truncate(m.name, nameW), m.kind == "off" and label or white)
        put(x + 3 + nameW, y, gui.truncate(m.host, 6), label)
        local rx = x + 3 + nameW + 7
        local rest = colW - (rx - x)
        if k.problem or m.kind == "off" then
            putRight(rx, y, rest, statusText(m), k.color)
        elseif rest >= 8 then
            local u = m.h1 or m.m10
            local eu = formatEU(m.eu)
            --平均 EU/t 放最右邊（6 格），欄寬不夠放長條時只放 % 與 EU
            local euW = eu and 7 or 0
            if eu then putRight(rx, y, rest, eu, yellow) end
            local left = rest - euW
            if left >= 8 then
                bar(rx, y, left - 6, u, cyan)
                putRight(rx, y, left, pct(u), label)
            elseif left >= 4 then
                putRight(rx, y, left, pct(u), label)
            end
        end
    end
    local note = "條＝近 1 小時忙碌率 · 黃字＝近 1 小時平均 EU/t"
    if pages > 1 then
        --頁碼放右上（外框頂線），說明留在底部
        local pageText = " 第 " .. (page + 1) .. "/" .. pages .. " 頁 "
        put(width - gui.textWidth(pageText) - 2, 1, pageText, white)
        note = "放不下，每 " .. pageSeconds .. " 秒換頁 · " .. note
    end
    put(x0, bottom, gui.truncate(note, w0), label)
    gpu.setForeground(white)
end

return machinePanel
