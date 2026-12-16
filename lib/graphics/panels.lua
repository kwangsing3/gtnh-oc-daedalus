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

--機器：定案的機器監控面板（lib/graphics/machinePanel.lua），問題機器排前、大螢幕自動換頁
function drawers.machines(gpu, width, height, data)
    require("lib.graphics.machinePanel").draw(gpu, width, height, data.machines)
end

--電力：定案的電力監控面板（lib/graphics/powerPanel.lua），和電力控制的「電力監控」畫面同一個。
function drawers.power(gpu, width, height, data)
    require("lib.graphics.powerPanel").draw(gpu, width, height, data.power)
end

--礦物處理：定案的礦物處理監控面板（lib/graphics/orePanel.lua）
local function drawOre(gpu, width, height, data, host)
    require("lib.graphics.orePanel").draw(gpu, width, height, data, host)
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
    --自動補貨：和自動補貨模組的「補貨監控」同一個面板
    ["modules.tools.autostocker"] = function(gpu, width, height, data, host)
        require("lib.graphics.stockPanel").draw(gpu, width, height, data, host)
    end,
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

--畫面簽章另外要加的東西（screens.lua 與監控畫面用）：機器面板自動換頁，頁碼時鐘變了才重畫
function panels.signatureExtra(id)
    if id == "machines" then return tostring(require("lib.graphics.machinePanel").page()) end
    return ""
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
