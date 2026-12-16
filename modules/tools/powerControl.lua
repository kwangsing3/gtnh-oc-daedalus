local settings = require("core.settings")
local component = require("component")
local serialization = require("serialization")
local states         = require("server.entities.states")
local powerControl = {}

local powerControlData = {}

local redstone = nil
local enableLevel = 0
local disableLevel = 0


local function save(data)
    enableLevel = tonumber(powerControlData.enableLevel)
    disableLevel = tonumber(powerControlData.disableLevel)
    if enableLevel ~= nil and disableLevel ~= nil and powerControlData.address ~= nil then
        settings.save("powerControlData", powerControlData)
    end
end

local function load()
    local saved = settings.load("powerControlData", nil)
    if type(saved) == "table" then
        powerControlData = saved
        if powerControlData.address then
            if powerControlData.address ~= "None" then redstone = component.proxy(component.get(powerControlData.address)) else
                redstone = nil
            end
            enableLevel = tonumber(powerControlData.enableLevel)
            disableLevel = tonumber(powerControlData.disableLevel)
        end
    end
end

local function getPercentage(data)
    return data.storedEU / data.EUCapacity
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
        redstone = component.proxy(component.get(redstoneAddress))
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

    --電力緩衝（藍波頓／電池箱）：和區網連線設定頁是同一個設定（server.setPowerAddress），選了立刻存檔。
    local ok, message = pcall(function()
        local row = y + 7
        graphics.context().gpu.setActiveBuffer(page)
        graphics.text(3, 2 * row - 1, "電力緩衝：")
        local okRuntime, runtime = pcall(require, "core.runtime")
        local record = okRuntime and runtime.get("server")
        local server = record and type(record.func) == "table" and record.func or nil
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
        local hint = "適配器貼在藍波頓控制器方塊上，用 OC 纜線接到這台；和區網連線設定頁是同一個設定"
        if #choices == 1 then hint = "找不到 GT 機器：確認適配器貼在藍波頓控制器方塊上，並用 OC 纜線接到這台" end
        graphics.context().gpu.setActiveBuffer(page)
        graphics.text(3, 2 * (row + 1) - 1, gui.truncate(hint, 76), gui.borderColor())
        local reading = server.powerReading()
        if type(reading) == "table" and tonumber(reading.storedEU) and tonumber(reading.EUCapacity) and tonumber(reading.EUCapacity) > 0 then
            graphics.text(3, 2 * (row + 2) - 1, string.format("目前電量：%.1f%%", tonumber(reading.storedEU) / tonumber(reading.EUCapacity) * 100), gui.primaryColor())
        elseif current ~= nil then
            graphics.text(3, 2 * (row + 2) - 1, "還沒讀到電量（區網連線每輪讀一次）", gui.borderColor())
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

load()
local checkingInterval = 1500
local counter = checkingInterval
function powerControl.update(data)
    if counter == checkingInterval then
        if data.power ~= nil and redstone ~= nil then
            --遠端送來的狀態經過序列化，不是 states 裡的同一個 table：比對名稱
            if not (type(data.power.state) == "table" and data.power.state.name == states.MISSING.name) then
                local level = getPercentage(data.power)
                if powerControlData.enableLevel ~= nil and powerControlData.disableLevel ~= nil then
                    if level < enableLevel then
                        engage()
                    elseif level > disableLevel then
                        disengage()
                    end
                end
            end
        end
        counter = 1
    else
        counter = counter + 1
    end
end

return powerControl