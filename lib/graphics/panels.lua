--Monitor panels for extra screens (lib/graphics/screens.lua): what a screen can show and how it is drawn.
--A panel only draws from feed data (server/feed.lua), never from a module's own state, so a computer that
--does not run the module (a display host) can show it too, with the main server's data.
--Each panel draws straight on the GPU it is given (buffer 0), without GPU buffers, on rows 1 .. height.
--  panels.list(index)            menu entries {id, name} (index = feed "index")
--  panels.keys(id)               feed keys the panel needs
--  panels.draw(gpu, w, h, id, data)  draws; errors are the caller's (pcall)
local gui = require("lib.graphics.gui")

local panels = {}

local green, yellow, red, gray, white = 0x33DB40, 0xFFDB00, 0xFF3333, 0x808080, 0xFFFFFF

local moduleNames = {
    ["modules.tools.autostocker"] = "自動補貨",
    ["modules.tools.OreProcessing"] = "礦物處理",
    ["modules.tools.powerControl"] = "電力控制",
    ["modules.displays.machineDisplay"] = "機器顯示",
    ["modules.displays.fluidSelector"] = "流體選擇",
    hud = "HUD"
}
function panels.moduleName(path)
    return moduleNames[path] or tostring(path):match("([^%.]+)$") or tostring(path)
end

local function put(gpu, x, y, text, color)
    gpu.setForeground(color or white)
    gpu.set(x, y, text)
end

local function number(value)
    value = tonumber(value)
    if value == nil then return "-" end
    local abs = math.abs(value)
    if abs >= 1e12 then return string.format("%.2fT", value / 1e12) end
    if abs >= 1e9 then return string.format("%.2fG", value / 1e9) end
    if abs >= 1e6 then return string.format("%.2fM", value / 1e6) end
    if abs >= 1e4 then return string.format("%.1fK", value / 1e3) end
    return tostring(math.floor(value + 0.5))
end

local function title(gpu, width, text, note)
    put(gpu, 2, 1, text, gui.primaryColor())
    if note then put(gpu, 4 + gui.textWidth(text), 1, gui.truncate(note, math.max(1, width - 5 - gui.textWidth(text))), gray) end
end

local function bar(gpu, x, y, width, ratio, color)
    if width < 1 then return end
    local filled = math.max(0, math.min(width, math.floor(width * (tonumber(ratio) or 0) + 0.5)))
    put(gpu, x, y, string.rep("█", filled), color)
    put(gpu, x + filled, y, string.rep("█", width - filled), 0x333333)
end

--Rows of text laid out in columns: items = {{text, color}, ...}.
local function columns(gpu, width, height, top, items, columnWidth)
    local perColumn = math.max(1, height - top + 1)
    local count = math.max(1, math.floor((width - 1) / columnWidth))
    for i, item in ipairs(items) do
        local column = math.floor((i - 1) / perColumn)
        if column >= count then
            put(gpu, 2 + (count - 1) * columnWidth, height, "……還有 " .. (#items - i + 1) .. " 項", gray)
            return
        end
        put(gpu, 2 + column * columnWidth, top + (i - 1) % perColumn, gui.truncate(item[1], columnWidth - 2), item[2])
    end
end

local drawers = {}

local topology = nil
function drawers.hosts(gpu, width, height, data)
    topology = topology or require("server.topology-view")({serverData = {}}, {})
    topology.render(gpu, width, height + 1, data.hosts or {})
end

local stateLabels = {ON = "運轉", IDLE = "閒置", OFF = "停機", BROKEN = "故障", ["NOT FOUND"] = "找不到"}
function drawers.machines(gpu, width, height, data)
    local list = data.machines or {}
    local running, problems = 0, 0
    for _, m in ipairs(list) do
        if m.active then running = running + 1 end
        if (m.problems or 0) > 0 or m.state == "BROKEN" then problems = problems + 1 end
    end
    title(gpu, width, "機器狀態", "共 " .. #list .. " 台　運轉 " .. running .. "　需要維修 " .. problems)
    local items = {}
    for _, m in ipairs(list) do
        local color, label = gray, stateLabels[m.state] or tostring(m.state or "?")
        if (m.problems or 0) > 0 or m.state == "BROKEN" then
            color, label = red, "維修 " .. tostring(m.problems or "")
        elseif m.stuck then
            color, label = yellow, "卡住"
        elseif m.active then
            color = green
        end
        local util = m.m10 and string.format(" %3d%%", math.floor(m.m10 * 100 + 0.5)) or ""
        local where = m.source and (" @" .. m.source) or ""
        table.insert(items, {label .. util .. "  " .. m.name .. where, color})
    end
    if #items == 0 then items = {{"沒有機器資料", gray}} end
    columns(gpu, width, height, 3, items, 40)
end

function drawers.power(gpu, width, height, data)
    local power = data.power or {}
    local total = power.total or {}
    local stored, capacity = tonumber(total.storedEU), tonumber(total.EUCapacity)
    title(gpu, width, "電力")
    if stored and capacity and capacity > 0 then
        local ratio = stored / capacity
        put(gpu, 2, 3, string.format("儲存 %s / %s EU（%.1f%%）", number(stored), number(capacity), ratio * 100))
        bar(gpu, 2, 4, math.min(60, width - 3), ratio, ratio < 0.2 and red or (ratio < 0.5 and yellow or green))
    else
        put(gpu, 2, 3, "沒有電力緩衝的資料", gray)
    end
    put(gpu, 2, 6, "輸入 " .. number(total.EUIn) .. " EU/t", green)
    put(gpu, 24, 6, "輸出 " .. number(total.EUOut) .. " EU/t", red)
    if tonumber(total.wirelessEU) and tonumber(total.wirelessEU) > 0 then
        put(gpu, 46, 6, "無線 " .. number(total.wirelessEU) .. " EU", gui.accentColor())
    end
    local items = {}
    for _, source in ipairs(power.sources or {}) do
        local status = source.status or {}
        local s, c = tonumber(status.storedEU), tonumber(status.EUCapacity)
        local percent = (s and c and c > 0) and string.format("%5.1f%%", s / c * 100) or "  -  "
        table.insert(items, {percent .. "  " .. tostring(source.name) .. (source.stale and "（過時）" or ""), source.stale and yellow or white})
    end
    if #items > 0 then
        put(gpu, 2, 8, "各來源", gui.primaryColor())
        columns(gpu, width, height, 9, items, 36)
    end
end

local resultLabels = {done = {"補完", green}, failed = {"缺料", red}, canceled = {"取消", yellow},
    timeout = {"逾時取消", red}, timeoutKept = {"逾時", yellow}, lost = {"追蹤失敗", red}}
local function drawAutostocker(gpu, width, height, data, host)
    data = data or {}
    local role = data.role == "standby" and ("待命（負責：" .. tostring(data.owner or "?") .. "）") or (data.enabled and "負責下單" or "關閉")
    title(gpu, width, "自動補貨（" .. host .. "）", role)
    put(gpu, 2, 3, "追蹤中 " .. tostring(data.tracking or 0) .. "　下單失敗 " .. tostring(data.failed or 0))
    local p = data.power or {}
    local row = 4
    if next(p) then
        put(gpu, 2, row, "ME 電力：產 " .. number(p.injection) .. "　耗 " .. number(p.usage) .. "　待機 " .. number(p.idle) .. " AE/t", gray)
        row = row + 1
        if tonumber(p.stored) and tonumber(p.maxStored) and tonumber(p.maxStored) > 0 then
            bar(gpu, 2, row, math.min(40, width - 3), tonumber(p.stored) / tonumber(p.maxStored), gui.accentColor())
            row = row + 1
        end
    end
    row = row + 1
    put(gpu, 2, row, "最近補貨", gui.primaryColor())
    local entries = {}
    for seq, entry in pairs(data.history or {}) do
        if type(seq) == "number" and type(entry) == "table" then table.insert(entries, {seq = seq, entry = entry}) end
    end
    table.sort(entries, function(a, b) return a.seq > b.seq end)
    local items = {}
    for _, e in ipairs(entries) do
        local label = resultLabels[e.entry.result] or {tostring(e.entry.result), white}
        table.insert(items, {string.format("%-4s", label[1]) .. " " .. tostring(e.entry.amount or "") .. "x " .. tostring(e.entry.item), label[2]})
    end
    if #items == 0 then items = {{"還沒有紀錄", gray}} end
    columns(gpu, width, height, row + 1, items, 44)
end

local kindOrder = {"ore", "rawOre", "crushed", "crushedPurified", "crushedCentrifuged", "dustImpure", "dustPure"}
local kindLabels = {ore = "礦石", rawOre = "粗礦", crushed = "粉碎礦石", crushedPurified = "洗淨礦石",
    crushedCentrifuged = "離心礦石", dustImpure = "含雜粉", dustPure = "洗淨粉"}
local function drawOre(gpu, width, height, data, host)
    data = data or {}
    title(gpu, width, "礦物處理（" .. host .. "）", "共 " .. number(data.total) .. " 個")
    local row = 3
    for _, kind in ipairs(kindOrder) do
        local count = data.kinds and tonumber(data.kinds[kind])
        if count and count > 0 then
            put(gpu, 2, row, gui.truncate(kindLabels[kind] .. "　" .. number(count), 30))
            row = row + 1
        end
    end
    row = row + 1
    put(gpu, 2, row, "礦物機器　耗電 " .. number(data.euPerTick) .. " EU/t　需要維修 " .. tostring(data.needMaintenance or 0), gui.primaryColor())
    local items = {}
    for _, m in pairs(data.machines or {}) do
        if type(m) == "table" then
            local bad = (tonumber(m.problems) or 0) > 0
            table.insert(items, {(bad and "維修 " or "　　 ") .. tostring(m.name), bad and red or white})
        end
    end
    table.sort(items, function(a, b) return a[1] < b[1] end)
    columns(gpu, width, height, row + 1, items, 32)
end

--Any other module report: its top-level numbers and strings.
local function drawGeneric(gpu, width, height, data, host, module)
    title(gpu, width, panels.moduleName(module) .. "（" .. host .. "）")
    local items = {}
    for key, value in pairs(data or {}) do
        if type(value) ~= "table" then table.insert(items, {tostring(key) .. "：" .. tostring(value), white}) end
    end
    table.sort(items, function(a, b) return a[1] < b[1] end)
    if #items == 0 then items = {{"沒有可顯示的資料", gray}} end
    columns(gpu, width, height, 3, items, 40)
end

local reportDrawers = {
    ["modules.tools.autostocker"] = drawAutostocker,
    ["modules.tools.OreProcessing"] = drawOre
}

function panels.list(index)
    local list = {
        {id = "hosts", name = "主機狀態"},
        {id = "machines", name = "機器狀態"},
        {id = "power", name = "電力"}
    }
    for _, entry in ipairs(index or {}) do
        for _, module in ipairs(entry.modules or {}) do
            if module ~= "modules.displays.machineDisplay" then
                table.insert(list, {id = "report|" .. entry.host .. "|" .. module,
                    name = panels.moduleName(module) .. "（" .. entry.host .. "）"})
            end
        end
    end
    return list
end

function panels.keys(id)
    if id == "hosts" or id == "machines" or id == "power" then return {id} end
    return {id}
end

function panels.name(id)
    if id == "hosts" then return "主機狀態" elseif id == "machines" then return "機器狀態" elseif id == "power" then return "電力" end
    local host, module = tostring(id):match("^report|(.-)|(.+)$")
    if host then return panels.moduleName(module) .. "（" .. host .. "）" end
    return tostring(id)
end

function panels.draw(gpu, width, height, id, data)
    pcall(gpu.setActiveBuffer, 0)
    gpu.setBackground(0x000000)
    gpu.fill(1, 1, width, height, " ")
    data = data or {}
    if drawers[id] then
        drawers[id](gpu, width, height, data)
    else
        local host, module = tostring(id):match("^report|(.-)|(.+)$")
        if host == nil then error("不認得的畫面：" .. tostring(id)) end
        local reported = data[id]
        if reported == nil then
            title(gpu, width, panels.name(id))
            put(gpu, 2, 3, "還沒收到資料（那台主機沒有啟用這個模組，或還沒回報）", gray)
            return
        end
        local drawer = reportDrawers[module] or drawGeneric
        drawer(gpu, width, height, reported, host, module)
    end
    gpu.setForeground(white)
end

return panels
