--Monitor panels for extra screens (lib/graphics/screens.lua): what a screen can show and how it is drawn.
--A panel only draws from feed data (server/feed.lua), never from a module's own state, so a computer that
--does not run the module (a display host) can show it too, with the main server's data.
--Each panel draws straight on the GPU it is given (buffer 0), without GPU buffers, on rows 1 .. height.
--  panels.list(index)            menu entries {id, name} (index = feed "index")
--  panels.keys(id)               feed keys the panel needs
--  panels.draw(gpu, w, h, id, data)  draws; errors are the caller's (pcall)
--  panels.render(fb, gpu, w, h, id, data, force, key)  經畫面緩衝畫；key = 不含時鐘的簽章，沒變就只改更新時間
--  panels.signatureExtra(id)、panels.clockTick(id)      畫面簽章：前者放進 key，後者只決定要不要動更新時間
local gui = require("lib.graphics.gui")
local panelKit = require("lib.graphics.panelKit")
local computer = require("computer")

local panels = {}

local green, yellow, red, gray, white = 0x33DB40, 0xFFDB00, 0xFF3333, 0x808080, 0xFFFFFF

local moduleNames = {
    ["modules.tools.autostocker"] = "自動補貨",
    ["modules.tools.OreProcessing"] = "礦物處理",
    ["modules.tools.powerControl"] = "電力控制",
    ["modules.displays.machineDisplay"] = "機器顯示",
    ["modules.displays.fluidSelector"] = "流體選擇",
    ["modules.tools.craftTiming"] = "自動補貨：合成計時", --自動補貨的一部分，用自己的代號回報
    ["modules.tools.purification"] = "淨水廠",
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

--主機狀態：定案的網路拓撲面板（lib/graphics/hostPanel.lua），和主機狀態畫面同一個；回傳配置給只改數字用
local function clock()
    local ok, text = pcall(os.date, "%H:%M:%S")
    return ok and text or nil
end
function drawers.hosts(gpu, width, height, data)
    return require("lib.graphics.hostPanel").draw(gpu, width, height, data.hosts or {}, {clock = clock()})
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
        return require("lib.graphics.stockPanel").draw(gpu, width, height, data, host)
    end,
    ["modules.tools.OreProcessing"] = drawOre,
    --合成計時：AE 合成 CPU 各物品每批耗時（lib/graphics/craftPanel.lua），只列在有回報的主機（啟用自動補貨就有）
    ["modules.tools.craftTiming"] = function(gpu, width, height, data, host)
        return require("lib.graphics.craftPanel").draw(gpu, width, height, data, host)
    end,
    --淨水廠（lib/graphics/purificationPanel.lua）：只列在有回報的主機
    ["modules.tools.purification"] = function(gpu, width, height, data, host)
        return require("lib.graphics.purificationPanel").draw(gpu, width, height, data, host)
    end
}
local craftModule = "modules.tools.craftTiming"
local purificationModule = "modules.tools.purification"

--淨水廠面板對應的主機名稱；不是淨水廠面板回傳 nil
function panels.purificationHost(id)
    local host, module = tostring(id):match("^report|(.-)|(.+)$")
    return module == purificationModule and host or nil
end

--固定的五個面板（使用者要求：不看本機啟用了什麼，一律列出）。自動補貨、礦物處理用 feed 的 "module|<模組>"：
--本機有啟用就是本機的回報，否則是 Main 送來的（Main 上依名稱找第一台有回報的主機）。
local fixed = {
    {id = "hosts", name = "主機狀態"},
    {id = "machines", name = "機器"},
    {id = "power", name = "電力"},
    {id = "stock", name = "自動補貨"},
    {id = "ore", name = "礦物處理"}
}
local fixedModules = {stock = "modules.tools.autostocker", ore = "modules.tools.OreProcessing"}
local emptyText = {
    hosts = "還沒有主機狀態資料",
    machines = "還沒有機器資料",
    power = "還沒有主機回報電力資料",
    stock = "還沒有主機回報自動補貨資料",
    ore = "還沒有主機回報礦物處理資料"
}

--index：feed 的 "index"（Main 才有其他主機）。固定的五個在前，後面是各主機各自的自動補貨、礦物處理。
function panels.list(index)
    local list = {}
    for _, entry in ipairs(fixed) do table.insert(list, {id = entry.id, name = entry.name}) end
    for _, entry in ipairs(index or {}) do
        for _, module in ipairs(entry.modules or {}) do
            if module == fixedModules.stock or module == fixedModules.ore or module == craftModule
                or module == purificationModule then
                table.insert(list, {id = "report|" .. entry.host .. "|" .. module,
                    name = panels.moduleName(module) .. "（" .. entry.host .. "）"})
            end
        end
    end
    return list
end

--面板多久檢查一次資料（秒）：自動補貨 5 秒（使用者定案），其他 2 秒
function panels.refreshSeconds(id)
    if id == "stock" or tostring(id):find("|modules.tools.autostocker", 1, true) then return 5 end
    if tostring(id):find("|" .. craftModule, 1, true) or panels.purificationHost(id) then return 5 end
    return 2
end

function panels.keys(id)
    if fixedModules[id] then return {"module|" .. fixedModules[id]} end
    return {id}
end

function panels.name(id)
    for _, entry in ipairs(fixed) do
        if entry.id == id then return entry.name end
    end
    local host, module = tostring(id):match("^report|(.-)|(.+)$")
    if host then return panels.moduleName(module) .. "（" .. host .. "）" end
    return tostring(id)
end

--這個面板現在有沒有資料（選單用灰字標示沒資料的）
function panels.hasData(id, data)
    data = type(data) == "table" and data or {}
    if id == "hosts" then return type(data.hosts) == "table" and next(data.hosts) ~= nil end
    if id == "machines" then return type(data.machines) == "table" and next(data.machines) ~= nil end
    if id == "power" then
        local power = data.power
        return type(power) == "table" and ((type(power.sources) == "table" and next(power.sources) ~= nil)
            or (type(power.total) == "table" and next(power.total) ~= nil))
    end
    if fixedModules[id] then
        local entry = data["module|" .. fixedModules[id]]
        return type(entry) == "table" and type(entry.data) == "table"
    end
    return data[id] ~= nil
end

--最後一次有資料的時間（computer.uptime()），沒資料時畫面寫「最後更新 N 分前」
local lastSeen = {}
local empty = {}

--畫面簽章另外要加的東西（screens.lua 與監控畫面用）：機器面板自動換頁，頁碼時鐘變了才重畫
--沒資料時加上「幾分鐘前」，畫面上的最後更新時間才會跟著走
--右上的更新時間不算在這裡（見 clockTick）：以前放進同一個簽章，每次檢查都變成整頁重畫
function panels.signatureExtra(id)
    local extra = ""
    if id == "machines" then extra = tostring(require("lib.graphics.machinePanel").page()) end
    local host = panels.purificationHost(id)
    if host then extra = require("lib.graphics.purificationPanel").signature(host) end
    if empty[id] then
        extra = extra .. "|" .. (lastSeen[id] and tostring(math.floor((computer.uptime() - lastSeen[id]) / 60)) or "never")
    end
    return extra
end

--右上有更新時間的面板：主機狀態、自動補貨（三種版面都有，使用者定案）、合成計時
local function reportWithClock(id)
    return id == "stock" or tostring(id):find("|" .. fixedModules.stock, 1, true) ~= nil
        or tostring(id):find("|" .. craftModule, 1, true) ~= nil or panels.purificationHost(id) ~= nil
end

--這個面板的更新時間現在該寫什麼（沒有更新時間或沒資料時是空字串）：呼叫端用它決定要不要呼叫 render，
--資料沒變時 render 只重畫那一格
function panels.clockTick(id)
    if empty[id] or not (id == "hosts" or reportWithClock(id)) then return "" end
    return tostring(clock())
end

local function drawEmpty(gpu, width, height, id)
    title(gpu, width, panels.name(id))
    local y = math.max(3, math.floor(height / 2) - 1)
    local function center(row, text, color)
        text = gui.truncate(text, width - 2)
        put(gpu, math.max(2, math.floor((width - gui.textWidth(text)) / 2) + 1), row, text, color)
    end
    center(y, emptyText[id] or "還沒有資料", white)
    local seen = lastSeen[id]
    local when = "從開機到現在還沒收到過"
    if seen then
        local minutes = math.floor((computer.uptime() - seen) / 60)
        when = minutes < 1 and "最後更新：剛才" or ("最後更新：" .. minutes .. " 分前")
    end
    center(y + 2, when, gray)
    center(y + 3, "本機沒啟用這個模組時，資料從 Main 拿：這台要啟用「區網連線」並連得到 Main", gray)
end

--畫面配置的記錄：[畫面緩衝] = {key, layout}（主機狀態、自動補貨、合成計時用）
local partial = setmetatable({}, {__mode = "k"})

--經畫面緩衝畫一個面板（panelMonitor、screens 用）。主機狀態（使用者定案）：拓撲沒變時只改元件數字與更新時間，
--不重畫框線；拓撲變了、強制重畫或第一次才整頁畫。自動補貨、合成計時：key（呼叫端算的簽章，不含時鐘）沒變時
--只重畫更新時間那一格。其他面板一律整頁畫（緩衝只貼有變的列）。錯誤往外丟。
function panels.render(fb, gpu, width, height, id, data, force, key)
    data = data or {}
    if panels.hasData(id, data) then lastSeen[id] = computer.uptime() end --只改數字時不經 panels.draw，這裡先記
    if id == "hosts" and panels.hasData(id, data) then
        local hostPanel = require("lib.graphics.hostPanel")
        local layoutKey = hostPanel.layoutKey(data.hosts, width, height)
        local state = partial[fb]
        if not force and state and state.key == layoutKey and fb:canPatch(gpu, width, height) then
            return fb:patch(gpu, function(g) hostPanel.drawDynamic(g, state.layout, data.hosts, {clock = clock()}) end)
        end
        partial[fb] = nil
        local layout = nil
        local copied = fb:draw(gpu, width, height, function(g) layout = panels.draw(g, width, height, id, data) end)
        if type(layout) == "table" then partial[fb] = {key = layoutKey, layout = layout} end
        return copied
    end
    if key ~= nil and reportWithClock(id) and panels.hasData(id, data) then
        local state = partial[fb]
        if not force and state and state.key == key and fb:canPatch(gpu, width, height) then
            return fb:patch(gpu, function(g) panelKit.drawClock(g, state.layout.clock) end)
        end
        partial[fb] = nil
        local layout = nil
        local copied = fb:draw(gpu, width, height, function(g) layout = panels.draw(g, width, height, id, data) end)
        if type(layout) == "table" then partial[fb] = {key = key, layout = layout} end
        return copied
    end
    partial[fb] = nil
    return fb:draw(gpu, width, height, function(g) panels.draw(g, width, height, id, data) end)
end

function panels.draw(gpu, width, height, id, data)
    pcall(gpu.setActiveBuffer, 0)
    gpu.setBackground(0x000000)
    gpu.fill(1, 1, width, height, " ")
    data = data or {}
    --沒資料：照樣打開，中間寫說明與最後更新時間
    if panels.hasData(id, data) then
        lastSeen[id], empty[id] = computer.uptime(), nil
    else
        empty[id] = true
        drawEmpty(gpu, width, height, id)
        gpu.setForeground(white)
        return
    end
    if fixedModules[id] then
        local entry = data["module|" .. fixedModules[id]]
        local drawer = reportDrawers[fixedModules[id]]
        local result = drawer(gpu, width, height, entry.data, tostring(entry.host or ""), fixedModules[id])
        gpu.setForeground(white)
        return result
    elseif drawers[id] then
        local result = drawers[id](gpu, width, height, data)
        gpu.setForeground(white)
        return result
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
        local result = drawer(gpu, width, height, reported, host, module)
        gpu.setForeground(white)
        return result
    end
end

return panels
