-- 礦物處理：統計 ME 子網路裡的礦物各階段（礦石、粉碎、洗淨……）的數量，
-- 並追蹤礦物處理機器的維修狀態與耗電。
--
-- 礦物：每 scanSeconds 秒讀一次子網路全部物品（getItemsInNetwork()）。這台電腦接的 ME 應是礦物專用的子網路，
-- 不要接主 ME（物品多時 OC 端轉換很慢）。讀到的清單在背景分批分類，不卡住主程式。
-- 分類：物品有 oreNames（礦物辭典名稱）就用它，例如 oreIron、crushedPurifiedCopper；
-- 沒有時改用英文名稱判斷（"Crushed Iron Ore" 等）。這版 OC 的物品資料有沒有 oreNames、
-- 礦石名稱的實際寫法，都要在遊戲內 dump 確認。
--
-- 機器：在設定頁勾選「主伺服器」已知機器中屬於礦物處理的那幾台；讀值直接用主伺服器的狀態
-- （problems＝需要維修的項目數、probablyUses＝耗電 EU/t），不另外呼叫機器。
--
-- 回報：report.publish("modules.tools.OreProcessing", {total, kinds, machines, euPerTick, needMaintenance})。
-- 只送各階段數量，數量沒變就不會送出。各礦物（材料）的比重已拿掉：回到主網時一律是 0，沒有用（使用者決定）。

local OreProcessing = {}

local state = require("core.state")
local settings = require("core.settings")
local computer = require("computer")
local serialization = require("serialization")
local colors = require("lib.graphics.colors")
local gui = require("lib.graphics.gui")
local graphics = require("lib.graphics.graphics")
local renderer = require("lib.graphics.renderer")
local states = require("server.entities.states")
local meLib = require("lib.utils.me")
local report = require("lib.utils.report")

local reportName = "modules.tools.OreProcessing"
local configName = "oreConfig"
local config = {scanSeconds = 60, machines = {}}

local function loadConfig()
    local saved = settings.load(configName, nil)
    if type(saved) == "table" then
        for key, value in pairs(saved) do config[key] = value end
    end
    if type(config.machines) ~= "table" then config.machines = {} end
end

local function saveConfig()
    settings.save(configName, config)
end

-- 礦物辭典前綴 -> 種類（存的鍵用英文，畫面用 kindLabels 顯示中文）
local kindOrder = {"ore", "rawOre", "crushed", "crushedPurified", "crushedCentrifuged", "dustImpure", "dustPure"}
local kindLabels = {
    ore = "礦石",
    rawOre = "粗礦",
    crushed = "粉碎礦石",
    crushedPurified = "洗淨礦石",
    crushedCentrifuged = "離心礦石",
    dustImpure = "含雜粉",
    dustPure = "洗淨粉"
}

-- 沒有 oreNames 時用英文名稱判斷（先比對長的，"Purified Pile of" 要在 "Pile of" 之前）
local labelPatterns = {
    {"^Purified Pile of (.+) Dust$", "dustPure"},
    {"^Impure Pile of (.+) Dust$", "dustImpure"},
    {"^Centrifuged (.+) Ore$", "crushedCentrifuged"},
    {"^Purified (.+) Ore$", "crushedPurified"},
    {"^Crushed (.+) Ore$", "crushed"},
    {"^Raw (.+) Ore$", "rawOre"},
    {"^(.+) Ore$", "ore"}
}
-- 礦石方塊名稱前面的石頭種類與大小，不算材料名稱
local stonePrefixes = {
    "Black Granite ", "Red Granite ", "Netherrack ", "Endstone ", "Marble ", "Basalt ", "Granite ",
    "Diorite ", "Andesite ", "Moon ", "Mars ", "Small ", "Poor ", "Rich ", "Normal ", "Dense "
}

local function fromOreNames(oreNames)
    for _, oreName in pairs(oreNames) do
        if type(oreName) == "string" then
            -- 長的前綴先比（crushedPurified 要在 crushed 之前）
            for i = #kindOrder, 1, -1 do
                local kind = kindOrder[i]
                local material = oreName:match("^" .. kind .. "(%u.*)$")
                if material then return kind, material end
            end
        end
    end
    return nil
end

local function fromLabel(label)
    if type(label) ~= "string" then return nil end
    for _, pattern in ipairs(labelPatterns) do
        local material = label:match(pattern[1])
        if material then
            local stripped = true
            while stripped do
                stripped = false
                for _, prefix in ipairs(stonePrefixes) do
                    if material:sub(1, #prefix) == prefix and #material > #prefix then
                        material = material:sub(#prefix + 1)
                        stripped = true
                    end
                end
            end
            return pattern[2], material
        end
    end
    return nil
end

local function classify(stack)
    if type(stack.oreNames) == "table" then
        local kind, material = fromOreNames(stack.oreNames)
        if kind then return kind, material end
    end
    return fromLabel(stack.label)
end

-- 統計結果（最近一次讀完的）
local stats = {total = 0, kinds = {}, scannedAt = nil, error = nil}
local scan = nil -- 背景分類中的狀態 {items, index, total, kinds}
local lastScan = -math.huge
local classifyBatch = 50

local function startScan()
    local net = meLib.get("getItemsInNetwork")
    if net == nil then
        stats.error = "找不到 ME（me_controller）"
        return
    end
    local ok, items = pcall(net.getItemsInNetwork)
    if not ok or type(items) ~= "table" then
        stats.error = "讀取子網路失敗：" .. tostring(items)
        return
    end
    scan = {items = items, index = 0, total = 0, kinds = {}}
end

local function stepScan()
    local state = scan
    for _ = 1, classifyBatch do
        state.index = state.index + 1
        local stack = state.items[state.index]
        if stack == nil then
            stats = {total = state.total, kinds = state.kinds, scannedAt = computer.uptime()}
            scan = nil
            return
        end
        if type(stack) == "table" then
            local ok, kind = pcall(classify, stack)
            local size = tonumber(stack.size) or 0
            if ok and kind and size > 0 then
                state.total = state.total + size
                state.kinds[kind] = (state.kinds[kind] or 0) + size
            end
        end
    end
end

-- 礦物機器的狀態：直接取主伺服器的讀值
local machineStats = {}
local function readMachines(data)
    machineStats = {}
    local multiblocks = data and data.multiblocks or {}
    for address, selected in pairs(config.machines) do
        if selected then
            local status = multiblocks[address]
            local entry = {name = address:sub(1, 8), state = states.MISSING.name, problems = 0, eu = 0}
            if type(status) == "table" then
                entry.name = status.name or entry.name
                entry.state = status.state and status.state.name or states.MISSING.name
                entry.problems = tonumber(status.problems) or 0
                -- 只有運轉中才算耗電
                if status.active or entry.state == states.ON.name then
                    entry.eu = math.floor(tonumber(status.probablyUses) or 0)
                end
            end
            machineStats[address] = entry
        end
    end
end

local function publish()
    local machines, euPerTick, needMaintenance = {}, 0, 0
    for address, entry in pairs(machineStats) do
        machines[address] = {name = entry.name, state = entry.state, problems = entry.problems, eu = entry.eu}
        euPerTick = euPerTick + entry.eu
        if entry.problems > 0 then needMaintenance = needMaintenance + 1 end
    end
    report.publish(reportName, {
        total = stats.total,
        kinds = stats.kinds,
        machines = machines,
        euPerTick = euPerTick,
        needMaintenance = needMaintenance
    })
end

-- 畫面
local inView = false
local lastDraw = -math.huge
local stateLabels = {ON = "運轉", IDLE = "閒置", OFF = "停機", BROKEN = "需維修", ["NOT FOUND"] = "找不到"}

local function pad(text, width)
    text = gui.truncate(text, width)
    return text .. string.rep(" ", width - gui.textWidth(text))
end

local function percent(part, total)
    if total <= 0 then return "  0.0%" end
    return string.format("%5.1f%%", part / total * 100)
end

local function draw()
    local context = graphics.context()
    local gpu = context.gpu
    gpu.setActiveBuffer(0)
    local middle = math.floor(context.width / 2)
    local rows = context.height - 3
    gpu.fill(1, 1, context.width, rows + 1, " ")

    graphics.text(2, 1, "礦物（共 " .. stats.total .. " 個）", gui.primaryColor())
    local row = 2
    if stats.error then
        graphics.text(2, 2 * row - 1, gui.truncate(stats.error, middle - 3), colors.red)
        row = row + 1
    elseif stats.scannedAt == nil then
        graphics.text(2, 2 * row - 1, scan and "讀取中…" or "尚未讀取", gui.borderColor())
        row = row + 1
    end
    for _, kind in ipairs(kindOrder) do
        local count = stats.kinds[kind]
        if count and count > 0 and row <= rows then
            graphics.text(2, 2 * row - 1, pad(kindLabels[kind], 12) .. string.format("%9d ", count) .. percent(count, stats.total))
            row = row + 1
        end
    end

    local x = middle + 2
    graphics.text(x, 1, "礦物機器", gui.primaryColor())
    row = 2
    local list, euPerTick = {}, 0
    for _, entry in pairs(machineStats) do
        table.insert(list, entry)
        euPerTick = euPerTick + entry.eu
    end
    table.sort(list, function(a, b) return a.name < b.name end)
    if #list == 0 then
        graphics.text(x, 2 * row - 1, "請在設定頁勾選礦物處理機器", gui.borderColor())
    end
    for i, entry in ipairs(list) do
        if row > rows - 1 then
            graphics.text(x, 2 * row - 1, "……還有 " .. (#list - i + 1) .. " 台", gui.borderColor())
            break
        end
        local color = 0xFFFFFF
        if entry.problems > 0 or entry.state == "BROKEN" or entry.state == "NOT FOUND" then color = colors.red end
        local maintenance = entry.problems > 0 and ("維修 " .. entry.problems) or "正常"
        graphics.text(x, 2 * row - 1,
            pad(entry.name, 18) .. pad(stateLabels[entry.state] or entry.state, 7) .. pad(maintenance, 8) .. entry.eu .. " EU/t", color)
        row = row + 1
    end
    graphics.text(x, 2 * (rows + 1) - 1, "總耗電 " .. euPerTick .. " EU/t", gui.accentColor())
    renderer.multicast()
end

local function returnToMenu()
    inView = false
    renderer.switchWindow("main")
    renderer.clearWindow("OreProcessing")
    renderer.update()
end

local function displayWindow()
    inView = true
    local context = graphics.context()
    renderer.switchWindow("OreProcessing")
    gui.smallButton(1, context.height, "< < < 返回", returnToMenu, {}, nil, gui.primaryColor())
    gui.smallButton(14, context.height, "重新讀取", function() lastScan = -math.huge end, {}, nil, gui.primaryColor())
    renderer.update()
    lastDraw = -math.huge
end

function OreProcessing.windowButton()
    return {name = "礦物", func = displayWindow}
end

-- 設定：讀取間隔，以及從「主伺服器」已知機器裡勾選礦物處理機器。
-- 機器多時用「搜尋」篩選（使用者定案：設定頁加搜尋框）：輸入關鍵字後按「篩選」，名稱含關鍵字的才列出
-- （英文不分大小寫、中文照字比對）；已勾選的一律列在前面，不會因為篩選而看不到。
local currentConfigWindow = {}
local machineFilter = {keyword = ""}
local function matchesFilter(name)
    local keyword = tostring(machineFilter.keyword or "")
    if keyword == "" or keyword == "None" then return true end
    return tostring(name):lower():find(keyword:lower(), 1, true) ~= nil
end
function OreProcessing.configure(x, y, _, _, _, page)
    graphics.context().gpu.setActiveBuffer(page)
    local _, ySize = graphics.context().gpu.getBufferSize(page)
    local function refresh()
        renderer.removeObject(currentConfigWindow)
        currentConfigWindow = {}
        graphics.context().gpu.setActiveBuffer(page)
        graphics.context().gpu.fill(1, 1, 200, math.max(1, tonumber(ySize) - 5), " ")
        OreProcessing.configure(x, y, nil, nil, nil, page)
    end
    gui.multiAttributeList(x + 3, y + 1, page, currentConfigWindow,
        {{name = "讀取間隔(秒)", attribute = "scanSeconds", type = "number", defaultValue = 60, minValue = 10, maxValue = 3600},
         {name = "搜尋機器", attribute = "keyword", type = "string", defaultValue = ""}},
        config, nil, 20)
    --搜尋字串存在 machineFilter，不寫進設定檔
    graphics.context().gpu.setActiveBuffer(page)
    table.insert(currentConfigWindow, gui.smallButton(x + 40, y + 2, "篩選", function()
        machineFilter.keyword = config.keyword
        config.keyword = nil
        refresh()
    end))
    if machineFilter.keyword ~= "" and machineFilter.keyword ~= nil then
        table.insert(currentConfigWindow, gui.smallButton(x + 47, y + 2, "清除", function()
            machineFilter.keyword = ""
            config.keyword = nil
            refresh()
        end))
    end
    graphics.context().gpu.setActiveBuffer(page)
    graphics.text(3, 2 * (y + 3) - 1, "礦物處理機器（區網連線設定的機器）", gui.primaryColor())
    local knownMachines = state.knownMachines()
    local list, hidden = {}, 0
    for address, machine in pairs(knownMachines) do
        local name = machine.name or address:sub(1, 8)
        if config.machines[address] == nil then config.machines[address] = false end
        if config.machines[address] or matchesFilter(name) then
            table.insert(list, {address = address, name = name, checked = config.machines[address] == true})
        else
            hidden = hidden + 1
        end
    end
    table.sort(list, function(a, b)
        if a.checked ~= b.checked then return a.checked end
        return a.name < b.name
    end)
    if hidden > 0 then
        graphics.text(3 + gui.textWidth("礦物處理機器（區網連線設定的機器）") + 2, 2 * (y + 3) - 1,
            "篩選中：另有 " .. hidden .. " 台未列出", gui.borderColor())
    end
    local maxRows = math.max(1, tonumber(ySize) - 10 - y)
    local attributes = {}
    for i, machine in ipairs(list) do
        if i > maxRows then
            graphics.text(3, 2 * (y + 4 + i) - 1, "……還有 " .. (#list - i + 1) .. " 台未列出", gui.borderColor())
            break
        end
        table.insert(attributes, {name = gui.truncate(machine.name, 24), attribute = machine.address, type = "boolean", defaultValue = false})
    end
    if #list == 0 then
        graphics.text(3, 2 * (y + 4) - 1, "區網連線還沒有已知機器", gui.borderColor())
    end
    gui.multiAttributeList(x + 3, y + 3, page, currentConfigWindow, attributes, config.machines)
    table.insert(currentConfigWindow, gui.bigButton(x + 2, y + tonumber(ySize) - 4, "儲存設定", saveConfig))
    renderer.update()
    return currentConfigWindow
end

local lastPublish = -math.huge
function OreProcessing.update(data)
    local now = computer.uptime()
    local ok, err = pcall(function()
        if scan ~= nil then
            stepScan()
        elseif now - lastScan >= (tonumber(config.scanSeconds) or 60) then
            lastScan = now
            stats.error = nil
            startScan()
        end
        if now - lastPublish >= 1 then
            lastPublish = now
            readMachines(data)
            publish()
        end
    end)
    if not ok then stats.error = "錯誤：" .. tostring(err) end
    if inView and now - lastDraw >= 2 then
        lastDraw = now
        draw()
    end
end

loadConfig()

return OreProcessing
