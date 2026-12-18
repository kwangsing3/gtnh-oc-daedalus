--電力控制：電量低於「啟動門檻」輸出紅石 15、高於「停止門檻」輸出 0（遲滯），每 5 秒檢查一次。
--
--新介面（interface 2）的範例模組，寫新模組照這份（說明在 docs/development.md「寫模組」）：
--  powerControl.interface = 2、interval = 5  runtime 每 5 秒呼叫一次 update，不用自己用 uptime 節流
--  init(ctx)    讀存檔（ctx:config）、取元件（ctx:component，找不到回傳 nil，不丟錯）
--  update(ctx)  ctx:data() 是區網連線上一次成功的資料；錯誤由 runtime 接住，只標這個模組「錯誤」
--  configure／windowButton／monitorView  主選單直接呼叫的函式，照舊寫在模組表上；
--               只有啟用（init 跑過）的模組才會被呼叫，所以可以用 init 存下的 context
--存檔 settings/powerControlData = {address, enableLevel, disableLevel}，格式和舊版相同。
local component = require("component")
local states         = require("server.entities.states")
local powerControl = {interface = 2, interval = 5}

local context = nil       --init 時的 ctx
local powerControlData = {}
local saveConfig = function() return false end

local redstone = nil
local enableLevel = 0
local disableLevel = 0

local function pickRedstone(address)
    if address == nil or address == "None" or context == nil then return nil end
    return context:component(address)
end

local function save()
    enableLevel = tonumber(powerControlData.enableLevel)
    disableLevel = tonumber(powerControlData.disableLevel)
    if enableLevel ~= nil and disableLevel ~= nil and powerControlData.address ~= nil then
        saveConfig()
    end
end

function powerControl.init(ctx)
    context = ctx
    powerControlData, saveConfig = ctx:config("powerControlData", {})
    redstone = pickRedstone(powerControlData.address)
    enableLevel = tonumber(powerControlData.enableLevel)
    disableLevel = tonumber(powerControlData.disableLevel)
end

local function serverModule()
    return context and context:server() or require("core.runtime").serverModule()
end

--電量比例 0～1；讀值不完整（還沒讀到、容量 0）時 nil
local function getPercentage(data)
    local stored, capacity = tonumber(data.storedEU), tonumber(data.EUCapacity)
    if stored == nil or capacity == nil or capacity <= 0 then return nil end
    return stored / capacity
end

local function disengage()
    redstone.setOutput({0, 0, 0, 0, 0, 0})
end
local function engage()
    redstone.setOutput({15, 15, 15, 15, 15, 15})
end

local refresh = nil
local currentConfigWindow = {}
local function changeRedstone(redstoneAddress, data)
    if redstoneAddress == "None" then
        powerControlData.address = "None"
        redstone = nil
    else
        redstone = pickRedstone(redstoneAddress)
        powerControlData.address = redstoneAddress
    end
    local x, y, gui, graphics, renderer, page = table.unpack(data)
    renderer.removeObject(currentConfigWindow)
    refresh(x, y, gui, graphics, renderer, page)
end

function powerControl.configure(x, y, gui, graphics, renderer, page)
    local renderingData = {x, y, gui, graphics, renderer, page}
    graphics.context().gpu.setActiveBuffer(page)
    --Rows relative to y (the menu's detail panel is not at the top of the screen).
    graphics.text(3, 2 * (y + 2) - 1, "紅石 I/O：")
    local onActivation = {}
    for address, componentType in component.list() do
        if componentType == "redstone" then
            local displayName = address
            table.insert(onActivation, {displayName = displayName, value = changeRedstone, args = {address, renderingData}})
        end
    end
    table.insert(onActivation, {displayName = gui.displayValue("None"), value = changeRedstone, args = {"None", renderingData}})
    local _, ySize = graphics.context().gpu.getBufferSize(page)
    table.insert(currentConfigWindow, gui.smallButton(x+15, y+2, gui.displayValue(powerControlData.address or "None"), gui.selectionBox, {x+16, y+2, onActivation}))
    table.insert(currentConfigWindow, gui.bigButton(x+2, y+tonumber(ySize)-4, "儲存設定", save))
    local attributeChangeList = {
        {name = "啟動門檻",     attribute = "enableLevel",  type = "string",    defaultValue = "None"},
        {name = "停止門檻",    attribute = "disableLevel", type = "string",    defaultValue = "None"},
    }
    gui.multiAttributeList(x+3, y+3, page, currentConfigWindow, attributeChangeList, powerControlData, nil, nil)

    --電力緩衝（藍波頓／電池箱）：只在這裡選（使用者定案，區網連線設定頁不再列）；存在區網連線的設定
    --（server.setPowerAddress，選了立刻存檔），讀值與回報 Main 仍由區網連線做，但只在電力控制啟用時讀。
    local ok, message = pcall(function()
        local row = y + 7
        graphics.context().gpu.setActiveBuffer(page)
        graphics.text(3, 2 * row - 1, "電力緩衝：")
        local server = serverModule()
        if server == nil or server.setPowerAddress == nil then
            graphics.text(15, 2 * row - 1, "要先啟用區網連線（電量由它讀）", 0xFF3333)
            return
        end
        local current = server.getPowerAddress()
        local currentName = "無"
        local choices = {}
        for _, candidate in ipairs(server.powerCandidates()) do
            local label = candidate.name and (candidate.name .. "（" .. candidate.address:sub(1, 8) .. "）") or candidate.address
            if candidate.address == current then currentName = label end
            table.insert(choices, {displayName = label, value = function(address)
                pcall(server.setPowerAddress, address)
                renderer.removeObject(currentConfigWindow)
                currentConfigWindow = {}
                graphics.context().gpu.setActiveBuffer(page)
                graphics.context().gpu.fill(1, y + 1, 200, 12, " ")
                refresh(x, y, gui, graphics, renderer, page)
            end, args = {candidate.address}})
        end
        table.insert(choices, {displayName = gui.displayValue("None"), value = function()
            pcall(server.setPowerAddress, nil)
            renderer.removeObject(currentConfigWindow)
            currentConfigWindow = {}
            graphics.context().gpu.setActiveBuffer(page)
            graphics.context().gpu.fill(1, y + 1, 200, 12, " ")
            refresh(x, y, gui, graphics, renderer, page)
        end, args = {}})
        if current ~= nil and currentName == "無" then currentName = current end
        table.insert(currentConfigWindow, gui.smallButton(x+15, row, gui.truncate(currentName, 40), gui.selectionBox, {x+16, row, choices}))
        local hint = "適配器貼在藍波頓控制器方塊上，用 OC 纜線接到這台；電力控制啟用時才讀電量並回報 Main"
        if #choices == 1 then hint = "找不到 GT 機器：確認適配器貼在藍波頓控制器方塊上，並用 OC 纜線接到這台" end
        graphics.context().gpu.setActiveBuffer(page)
        graphics.text(3, 2 * (row + 1) - 1, gui.truncate(hint, 76), gui.borderColor())
        local reading = server.powerReading()
        if type(reading) == "table" and tonumber(reading.storedEU) and tonumber(reading.EUCapacity) and tonumber(reading.EUCapacity) > 0 then
            graphics.text(3, 2 * (row + 2) - 1, string.format("目前電量：%.1f%%", tonumber(reading.storedEU) / tonumber(reading.EUCapacity) * 100), gui.primaryColor())
        elseif current ~= nil then
            graphics.text(3, 2 * (row + 2) - 1, "還沒讀到電量（每 2 秒讀一次）", gui.borderColor())
        end
    end)
    if not ok then
        graphics.context().gpu.setActiveBuffer(page)
        graphics.text(3, 2 * (y + 7) - 1, gui.truncate("電力緩衝設定讀取失敗：" .. tostring(message), 70), 0xFF3333)
    end

    renderer.update()
    return currentConfigWindow
end
refresh = powerControl.configure

-- 電力監控畫面（定案草稿的面板，lib/graphics/powerPanel.lua）：資料來自區網連線的 server.feed({"power"})，
-- Main 是所有主機的加總與各主機，其他主機用 Main 送來的（沒收到時是本機讀值）。
-- 「開啟畫面」與「開始監控」都是整頁的「電力」面板（lib/graphics/panelMonitor.lua）：依螢幕拼法選解析度、
-- 只貼有變的數字，點畫面出現「返回選單」；錯誤只畫在畫面上。
local renderer = require("lib.graphics.renderer")
local panelMonitor = require("lib.graphics.panelMonitor")

local function feedPower(keys)
    local server = serverModule()
    if server == nil or server.feed == nil then error("要先啟用區網連線（電量由它讀）", 0) end
    return server.feed(keys or {"power"})
end

local function openMonitor(callback)
    local ok, message = pcall(panelMonitor.open, "power", feedPower, function()
        if callback then callback() else renderer.update() end
    end, nil)
    if not ok then
        if tostring(message):find("interrupted") then error(message, 0) end
        pcall(renderer.switchWindow, "main")
        error(message, 0)
    end
end

function powerControl.windowButton()
    return {name = "電力監控", func = function() openMonitor(nil) end}
end
function powerControl.monitorView(onExit) openMonitor(onExit) end

--runtime 每 interval（5）秒呼叫一次。出錯時 runtime 標這個模組「錯誤」，其他模組照跑；
--以前自己包 pcall 並吞掉錯誤，紅石讀不到時主選單看不出來。
function powerControl.update(ctx)
    local data = ctx:data()
    if data == nil or data.power == nil or redstone == nil then return end
    --遠端送來的狀態經過序列化，不是 states 裡的同一個 table：比對名稱
    if type(data.power.state) == "table" and data.power.state.name == states.MISSING.name then return end
    if enableLevel == nil or disableLevel == nil then return end
    local level = getPercentage(data.power)
    if level == nil then return end
    if level < enableLevel then
        engage()
    elseif level > disableLevel then
        disengage()
    end
end

return powerControl