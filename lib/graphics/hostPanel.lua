--主機狀態面板（照定案草稿 artifact「Daedalus 主機狀態：網路拓撲」）。
--  hostPanel.draw(gpu, width, height, ordered[, opts])      整頁畫；回傳 layout（之後只改元件數字用）
--  hostPanel.drawDynamic(gpu, layout, ordered[, opts])     只重畫元件數字、長條與右上的更新時間
--  hostPanel.layoutKey(ordered, width, height)             拓撲簽章：變了才要整頁重畫
--ordered：server/topology-view.lua collect() 的清單 {{node = {...}, depth}, ...}（Main 在第 1 個、深度優先）。
--  opts.clock：右上「更新」後面的時間字串；opts.note：標題列計數後面的灰字。
--重畫（使用者定案）：拓撲有變（主機增減、上下層、狀態顏色、錯誤訊息、模組、螢幕大小）才整頁重畫框線，
--平常只覆寫元件數字與更新時間。回報封包不畫（使用者定案：不需要動畫）。
--狀態與顏色（使用者定案）：在線綠；模組錯誤黃；逾時（45 秒沒收到、還不到離線）黃；沒回報（離線）紅。
--版面：樹由左往右：Main 在左、子主機往右分支，子主機串的子主機再往右一層。
--  寬 ≥ 90 且放得下：每台一個 5 列的框（名稱、元件長條、模組縮寫或狀態）；否則每台 2 列（● 名稱、元件 n/m）；
--  再放不下（層數太多、主機太多）退回直式清單（每台一列、依層縮排、多欄）。
--  「需要處理」在樹下面；寬 ≥ 125，或寬 ≥ 90 且高 < 36（2×1 的 96×24）時改放右側欄，下面接「各主機模組」。
--  下面還有空間時加「各主機模組」；高 ≥ 30 時最後一列是圖例。
local gui = require("lib.graphics.gui")
local unicode = require("unicode")

local hostPanel = {}

local frame, white, label, green, red, yellow, magenta, dim =
    0x5A5A5A, 0xFFFFFF, 0x7A7A7A, 0x4EE07A, 0xFF5A5A, 0xFFC940, 0xFF40FF, 0x2A2A2A

local statusColors = {ok = green, timeout = yellow, error = yellow, offline = red, display = 0x40C8FF}

local gpu
local function put(x, y, text, color)
    gpu.setForeground(color or white)
    gpu.set(x, y, text)
end
local function putRight(x, y, w, text, color)
    text = gui.truncate(text, w)
    put(x + w - gui.textWidth(text), y, text, color)
end

--舊版 Main 送來的節點沒有 status，用 offline／error／顏色推回來
local function statusOf(node)
    local status = node.status
    if statusColors[status] then return status end
    if node.offline then return "offline" end
    if node.error then return "error" end
    if node.color == 0xFFDB00 then return "timeout" end
    return "ok"
end

local function errorCount(node)
    local n = 0
    if type(node.errors) == "table" then for _ in pairs(node.errors) do n = n + 1 end end
    if n == 0 and node.error then n = 1 end
    return n
end

--模組縮寫：取名稱前 2 個字；每台都有的區網連線不列
local function shortModules(node)
    local list = {}
    for _, name in ipairs(type(node.modules) == "table" and node.modules or {}) do
        name = tostring(name)
        if name ~= "區網連線" then table.insert(list, unicode.sub(name, 1, 2)) end
    end
    return table.concat(list, "·")
end

local function moduleList(node)
    local list = {}
    for _, name in ipairs(type(node.modules) == "table" and node.modules or {}) do table.insert(list, tostring(name)) end
    return #list > 0 and table.concat(list, "、") or "沒有模組資料"
end

local function countText(node)
    local count, limit = tonumber(node.count), tonumber(node.limit)
    if count == nil then return "?" end
    return math.floor(count) .. "/" .. (limit and math.floor(limit) or "?")
end

--清單整理成 {node, depth, status, color, parent（索引）, children（索引）}
local function normalize(ordered)
    local items, last = {}, {}
    for _, entry in ipairs(type(ordered) == "table" and ordered or {}) do
        if type(entry) == "table" and type(entry.node) == "table" then
            local depth = math.max(0, math.floor(tonumber(entry.depth) or 0))
            if #items == 0 then depth = 0 elseif depth == 0 then depth = 1 end
            depth = math.min(depth, (last[depth - 1] and depth) or 1)
            local status = statusOf(entry.node)
            local item = {node = entry.node, depth = depth, status = status,
                color = (status == "display" and entry.node.color) or statusColors[status], children = {},
                name = tostring(entry.node.name or "?")}
            table.insert(items, item)
            local index = #items
            if depth > 0 then
                item.parent = last[depth - 1] or 1
                table.insert(items[item.parent].children, index)
            end
            last[depth] = index
            for d = depth + 1, depth + 32 do last[d] = nil end
        end
    end
    return items
end

function hostPanel.layoutKey(ordered, width, height)
    local parts = {tostring(width) .. "x" .. tostring(height)}
    for _, item in ipairs(normalize(ordered)) do
        local n = item.node
        local errors = {}
        if type(n.errors) == "table" then
            for path, entry in pairs(n.errors) do
                table.insert(errors, tostring(path) .. "=" .. tostring(type(entry) == "table" and entry.message or entry))
            end
            table.sort(errors)
        end
        table.insert(parts, table.concat({item.depth, item.name, item.status, tostring(n.isMain), tostring(n.heartbeatOnly),
            tostring(n.error), table.concat(errors, ";"), moduleList(n), tostring(n.limit == nil), tostring(n.count == nil),
            n.display and tostring(n.label) or ""}, "|"))
    end
    return table.concat(parts, "\n")
end

--需要處理：沒回報（紅）、模組錯誤（黃）、逾時（黃）；不寫秒數（使用者定案）
local function needs(items)
    local list = {}
    for _, item in ipairs(items) do
        local n = item.node
        if item.status == "offline" then
            table.insert(list, {item = item, text = "沒回報，檢查電源或網卡", color = red})
        elseif item.status == "error" then
            table.insert(list, {item = item, text = tostring(n.error or "模組錯誤"), color = yellow})
        elseif item.status == "timeout" then
            table.insert(list, {item = item, text = "回報逾時，檢查網卡範圍或中繼", color = yellow})
        end
    end
    return list
end

----------------------------------------------------------------------------------------------------------------
--樹的配置：每個葉節點佔一格（slotH 列），有子節點的對齊中間那個子節點（只有一個子節點時同一列）

local box = {w = 24, h = 5, slot = 6, anchor = 1}
local line = {h = 2, slot = 3, anchor = 0}

local function assignSlots(items)
    local slots, count = {}, 0
    local function visit(index)
        local item = items[index]
        if #item.children == 0 then
            count = count + 1
            slots[index] = count
            return
        end
        for _, child in ipairs(item.children) do visit(child) end
        slots[index] = slots[item.children[math.ceil(#item.children / 2)]]
    end
    if items[1] then visit(1) end
    return slots, count
end

local function maxDepth(items)
    local d = 0
    for _, item in ipairs(items) do d = math.max(d, item.depth) end
    return d
end

--回傳 plan = {mode, x = {[depth]}, colW = {[depth]}, trunk = {[depth]}, slots, top, rows}；放不下回傳 nil
local function planTree(items, area, mode)
    if #items == 0 then return nil end
    local slots, leafCount = assignSlots(items)
    local spec = mode == "box" and box or line
    local rows = leafCount * spec.slot - (spec.slot - spec.h)
    if rows > area.h then return nil end
    local depth = maxDepth(items)
    local plan = {mode = mode, x = {}, colW = {}, trunk = {}, slots = slots, rows = rows, spec = spec}
    if mode == "box" then
        if (depth + 1) * box.w + depth * 4 > area.w then return nil end
        local gap = depth > 0 and math.max(4, math.min(14, math.floor((area.w - (depth + 1) * box.w) / depth))) or 0
        for d = 0, depth do
            plan.colW[d] = box.w
            plan.x[d] = area.x + d * (box.w + gap)
            plan.trunk[d] = plan.x[d] + box.w + math.floor(gap / 2)
        end
    else
        local widest = {}
        for _, item in ipairs(items) do
            widest[item.depth] = math.max(widest[item.depth] or 0, gui.textWidth(item.name) + 2)
        end
        local available = area.w - 3 * depth
        local cap = math.floor(available / (depth + 1))
        if cap < 12 then return nil end
        --先給每欄需要的寬度，總和放不下再一律截到 cap
        local total = 0
        for d = 0, depth do total = total + math.max(12, widest[d] or 12) end
        local x = area.x
        for d = 0, depth do
            local w = math.max(12, widest[d] or 12)
            if total > available then w = math.min(w, cap) end
            plan.colW[d] = w
            plan.x[d] = x
            plan.trunk[d] = x + w + 1
            x = x + w + 3
        end
    end
    plan.top = area.y
    return plan
end

local function anchorRow(plan, index)
    return plan.top + (plan.slots[index] - 1) * plan.spec.slot + plan.spec.anchor
end

local function drawConnectors(items, plan)
    for index, item in ipairs(items) do
        local kids = item.children
        if #kids > 0 then
            local d = item.depth
            local rp = anchorRow(plan, index)
            local tx = plan.trunk[d]
            local startX
            if plan.mode == "box" then
                startX = plan.x[d] + plan.colW[d]
            else
                startX = math.min(tx, plan.x[d] + 2 + gui.textWidth(gui.truncate(item.name, plan.colW[d] - 2)) + 1)
            end
            if tx > startX then put(startX, rp, string.rep("─", tx - startX), green) end
            local first, last = anchorRow(plan, kids[1]), anchorRow(plan, kids[#kids])
            for row = first, last do put(tx, row, "│", green) end
            for i, child in ipairs(kids) do
                local row = anchorRow(plan, child)
                local char = "├"
                if first == last then char = "─"
                elseif row == first then char = row == rp and "┬" or "┌"
                elseif row == last then char = row == rp and "┴" or "└"
                elseif row == rp then char = "┼" end
                put(tx, row, char, green)
                local childX = plan.x[d + 1]
                local length = childX - tx - 1
                if length > 0 then
                    local offline = items[child].status == "offline"
                    put(tx + 1, row, string.rep("─", length), offline and red or green)
                    if offline then put(tx + 1 + math.floor((length - 1) / 2), row, "✕", red) end
                end
            end
        end
    end
end

local function statusLine(item)
    if item.status == "offline" then return "沒回報", red end
    if item.status == "error" then return "錯誤 " .. errorCount(item.node), yellow end
    if item.status == "timeout" then return "逾時", yellow end
    if item.status == "display" then return tostring(item.node.label or "顯示端"), item.node.color or statusColors.display end
    if item.node.heartbeatOnly then return "只收過心跳", label end
    local short = shortModules(item.node)
    if short == "" then return item.node.isMain and "沒有啟用模組" or "沒有模組資料", label end
    return short, label
end

--元件數字（與長條）的格子：整頁畫與只改數字共用同一個畫法
local function drawCell(cell, item)
    local n = item.node
    local color = item.color
    local count, limit = tonumber(n.count), tonumber(n.limit)
    if count and limit and count > limit then color = red end
    gpu.setBackground(0x000000)
    gpu.fill(cell.x, cell.y, cell.w, 1, " ")
    local text = countText(n)
    if cell.kind == "bar" then
        local numberW = 7
        local barW = math.max(1, cell.w - numberW - 1)
        local filled = 0
        if count and limit and limit > 0 then filled = math.max(0, math.min(barW, math.floor(barW * count / limit + 0.5))) end
        put(cell.x, cell.y, string.rep("█", filled), color)
        put(cell.x + filled, cell.y, string.rep("░", barW - filled), dim)
        putRight(cell.x + barW + 1, cell.y, numberW, text, label)
    else
        put(cell.x, cell.y, gui.truncate(text, cell.w), color)
    end
end

local function drawTree(items, plan, cells)
    drawConnectors(items, plan)
    for index, item in ipairs(items) do
        local d = item.depth
        local x, w = plan.x[d], plan.colW[d]
        local nameColor = item.node.isMain and magenta or white
        if plan.mode == "box" then
            local top = plan.top + (plan.slots[index] - 1) * box.slot
            local c = item.color
            put(x, top, "┌" .. string.rep("─", w - 2) .. "┐", c)
            for row = top + 1, top + 3 do
                put(x, row, "│", c)
                put(x + w - 1, row, "│", c)
            end
            put(x, top + 4, "└" .. string.rep("─", w - 2) .. "┘", c)
            put(x + 2, top + 1, gui.truncate(item.name, w - 4), nameColor)
            put(x + 2, top + 2, "元件", label)
            local cell = {kind = "bar", index = index, x = x + 7, y = top + 2, w = w - 9}
            table.insert(cells, cell)
            drawCell(cell, item)
            local text, color = statusLine(item)
            put(x + 2, top + 3, gui.truncate(text, w - 4), color)
        else
            local row = anchorRow(plan, index)
            put(x, row, "●", item.color)
            put(x + 2, row, gui.truncate(item.name, w - 2), nameColor)
            put(x + 2, row + 1, "元件", item.color)
            local cell = {kind = "text", index = index, x = x + 7, y = row + 1, w = math.max(3, w - 7)}
            table.insert(cells, cell)
            drawCell(cell, item)
        end
    end
end

--退回的直式清單：每台一列（● 名稱 …… 元件 n/m），依層縮排、多欄；回傳用掉的列數
local function drawList(items, area, cells)
    local columnW = math.min(area.w, 34)
    local columns = math.max(1, math.floor((area.w + 2) / (columnW + 2)))
    local perColumn = math.max(1, area.h)
    for index, item in ipairs(items) do
        local column = math.floor((index - 1) / perColumn)
        if column >= columns then
            put(area.x + (columns - 1) * (columnW + 2), area.y + area.h - 1,
                gui.truncate("……還有 " .. (#items - index + 1) .. " 台", columnW), label)
            break
        end
        local x = area.x + column * (columnW + 2)
        local y = area.y + (index - 1) % perColumn
        local indent = math.min(item.depth, 3) * 2
        local prefix = item.depth == 0 and "●" or (item.status == "offline" and "✕" or "└")
        put(x + indent, y, prefix, item.color)
        put(x + indent + 2, y, gui.truncate(item.name, math.max(1, columnW - indent - 14)), item.node.isMain and magenta or white)
        put(x + columnW - 12, y, "元件", item.color)
        local cell = {kind = "text", index = index, x = x + columnW - 7, y = y, w = 7}
        table.insert(cells, cell)
        drawCell(cell, item)
    end
    return math.min(#items, perColumn)
end

--需要處理：回傳用掉的列數
local function drawNeeds(items, list, x, y, w, maxRows)
    if maxRows < 2 then return 0 end
    put(x, y, "需要處理", white)
    if #list == 0 then
        put(x, y + 1, "全部正常", label)
        return 2
    end
    local nameW = 4
    for _, entry in ipairs(list) do nameW = math.max(nameW, gui.textWidth(entry.item.name)) end
    nameW = math.min(nameW, math.max(4, math.floor(w / 3)))
    local shown = math.min(#list, maxRows - 1)
    for i = 1, shown do
        local entry = list[i]
        local row = y + i
        if i == shown and shown < #list then
            put(x, row, gui.truncate("……還有 " .. (#list - i + 1) .. " 項", w), label)
        else
            put(x, row, "●", entry.color)
            put(x + 2, row, gui.truncate(entry.item.name, nameW), white)
            put(x + 4 + nameW, row, gui.truncate(entry.text, math.max(1, w - nameW - 4)), entry.color)
        end
    end
    return shown + 1
end

--各主機模組：一列（名稱＋模組）或兩列（名稱，下一列縮排模組）；回傳用掉的列數，放不下全部就不畫
local function drawModules(items, x, y, w, maxRows)
    local twoRows = w < 50
    local need = 1 + #items * (twoRows and 2 or 1)
    if need > maxRows then return 0 end
    put(x, y, "各主機模組", white)
    local nameW = 4
    for _, item in ipairs(items) do nameW = math.max(nameW, gui.textWidth(item.name)) end
    nameW = math.min(nameW, math.floor(w / 3))
    local row = y + 1
    for _, item in ipairs(items) do
        put(x, row, "●", item.color)
        put(x + 2, row, gui.truncate(item.name, twoRows and w - 2 or nameW), white)
        if twoRows then
            row = row + 1
            put(x + 4, row, gui.truncate(moduleList(item.node), w - 4), label)
        else
            put(x + 4 + nameW, row, gui.truncate(moduleList(item.node), math.max(1, w - nameW - 4)), label)
        end
        row = row + 1
    end
    return need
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

local function clockText(opts)
    return opts and opts.clock and ("更新 " .. tostring(opts.clock)) or nil
end

function hostPanel.draw(target, width, height, ordered, opts)
    gpu = target
    opts = opts or {}
    pcall(gpu.setActiveBuffer, 0)
    gpu.setBackground(0x000000)
    gpu.fill(1, 1, width, height, " ")
    local layout = {cells = {}}
    if width < 20 or height < 8 then
        put(1, 1, gui.truncate("主機狀態：螢幕太小", width), red)
        return layout
    end
    local items = normalize(ordered)
    drawFrame(width, height, width >= 90 and "主機狀態 · 網路拓撲" or "主機狀態")
    local innerX, innerW = 3, width - 4

    --第 2 列：計數，右邊更新時間
    local counts = {online = 0, offline = 0, error = 0, timeout = 0, display = 0}
    for _, item in ipairs(items) do
        if item.status == "display" then counts.display = counts.display + 1
        elseif item.status == "offline" then counts.offline = counts.offline + 1 else counts.online = counts.online + 1 end
        if item.status == "error" then counts.error = counts.error + 1 end
        if item.status == "timeout" then counts.timeout = counts.timeout + 1 end
    end
    local clock = clockText(opts)
    local clockW = clock and gui.textWidth(clock) or 0
    local parts = {{#items .. " 台", white}, {"在線 " .. counts.online, green}, {"沒回報 " .. counts.offline, red},
        {"模組錯誤 " .. counts.error, yellow}}
    if counts.timeout > 0 then table.insert(parts, {"逾時 " .. counts.timeout, yellow}) end
    if counts.display > 0 then table.insert(parts, {"顯示端 " .. counts.display, statusColors.display}) end
    local x = innerX
    local limit = innerX + innerW - (clock and clockW + 2 or 0)
    for _, part in ipairs(parts) do
        local w = gui.textWidth(part[1])
        if x + w > limit then break end
        put(x, 2, part[1], part[2])
        x = x + w + 2
    end
    if opts.note and x + 4 < limit then put(x, 2, gui.truncate(opts.note, limit - x), label) end
    if clock and innerW >= clockW + 20 then
        layout.clock = {x = innerX + innerW - clockW, y = 2, w = clockW}
        put(layout.clock.x, 2, clock, label)
    end

    --圖例（最後一列）
    local bottom = height - 1
    local legendRow = nil
    if height >= 30 then
        legendRow = bottom
        bottom = bottom - 2
    end

    local top = 4
    local contentH = bottom - top + 1
    local list = needs(items)
    local side = width >= 125 or (width >= 90 and height < 36)
    if side then
        --先試較寬的右側欄；框放不下時把右側欄縮到最窄再試一次框，都不行才用每台 2 列
        local sideW = math.min(52, math.max(34, math.floor(innerW * 0.38)))
        local treeW = innerW - sideW - 3
        local area = {x = innerX, y = top, w = treeW, h = contentH}
        local plan = planTree(items, area, "box")
        if plan == nil and sideW > 34 then
            local narrow = {x = innerX, y = top, w = innerW - 34 - 3, h = contentH}
            plan = planTree(items, narrow, "box")
            if plan then sideW, treeW, area = 34, narrow.w, narrow end
        end
        plan = plan or planTree(items, area, "line")
        if plan then drawTree(items, plan, layout.cells) else drawList(items, area, layout.cells) end
        local sx = innerX + treeW + 2
        for row = top, bottom do put(sx - 2, row, "│", frame) end
        local used = drawNeeds(items, list, sx, top, sideW, contentH)
        if used > 0 and contentH - used - 1 >= 2 then
            drawModules(items, sx, top + used + 1, sideW, contentH - used - 1)
        end
    else
        local needRows = math.min(1 + math.max(1, #list), math.max(2, math.floor(contentH / 3)))
        local area = {x = innerX, y = top, w = innerW, h = math.max(1, contentH - needRows - 1)}
        local plan = nil
        if width >= 90 then plan = planTree(items, area, "box") end
        plan = plan or planTree(items, area, "line")
        local treeRows
        if plan then
            drawTree(items, plan, layout.cells)
            treeRows = plan.rows
        else
            treeRows = drawList(items, area, layout.cells)
        end
        local y = top + treeRows + 1
        local used = drawNeeds(items, list, innerX, y, innerW, bottom - y + 1)
        y = y + used + 1
        if used > 0 and bottom - y + 1 >= 2 then drawModules(items, innerX, y, innerW, bottom - y + 1) end
    end

    if legendRow then
        local legend = {{"● 在線", green}, {"● 有錯誤或逾時", yellow}, {"● 沒回報", red}, {"元件＝已接元件 / 這台的上限", label}}
        local lx = innerX
        for _, part in ipairs(legend) do
            local w = gui.textWidth(part[1])
            if lx + w > innerX + innerW then break end
            put(lx, legendRow, part[1], part[2])
            lx = lx + w + 3
        end
    end
    gpu.setForeground(white)
    return layout
end

function hostPanel.drawDynamic(target, layout, ordered, opts)
    gpu = target
    if type(layout) ~= "table" then return end
    pcall(gpu.setActiveBuffer, 0)
    local items = normalize(ordered)
    for _, cell in ipairs(layout.cells or {}) do
        local item = items[cell.index]
        if item then drawCell(cell, item) end
    end
    local clock = clockText(opts)
    if layout.clock and clock then
        gpu.setBackground(0x000000)
        gpu.fill(layout.clock.x, layout.clock.y, layout.clock.w, 1, " ")
        putRight(layout.clock.x, layout.clock.y, layout.clock.w, clock, label)
    end
    gpu.setForeground(white)
end

return hostPanel
