
-- Import section
local ar = require("lib.graphics.ar")
package.loaded.powerdisplay = nil
local powerDisplay = require("hud.powerdisplay")
local toolbar = require("hud.toolbar")
local notifications = require("hud.notifications")
local fluidDisplay = require("hud.fluiddisplay")
local component = require("component")
local serialization = require("serialization")
local colors = require("lib.graphics.colors")
--

local glassData = {}
local powerDisplayUsers = {}
local fluidDisplayUsers = {}
local toolbarUsers = {}
local notificationsUsers = {}
local fluidMaximums = {}
local fluidData = {}
local fluidConfiguration = {}
local function load()
    local file = io.open("/home/NIDAS/settings/hudConfig", "r")
    if file ~= nil then
        glassData = serialization.unserialize(file:read("*a"))
        file:close()
    end
    if glassData == nil then glassData = {} end
    for address, data in pairs(glassData) do
        local glasses = component.proxy(address)
        if glasses then
            ar.clear(glasses)
            if data.energyDisplay then table.insert(powerDisplayUsers, {component.proxy(address), {data.xRes or 2560, data.yRes or 1440}, data.scale or 3, data.backgroundColor or colors.darkGray, data.primaryColor or colors.electricBlue, data.accentColor or colors.accentColor, data.compactMode, data.powerSource}) end
            if data.fluidDisplay then table.insert(fluidDisplayUsers, {component.proxy(address), {data.xRes or 2560, data.yRes or 1440}, data.scale or 3, data.backgroundColor or colors.darkGray, data.primaryColor or colors.electricBlue, data.accentColor or colors.accentColor}) end
            if data.toolbar then table.insert(toolbarUsers, {component.proxy(address), {data.xRes or 2560, data.yRes or 1440}, data.scale or 3, data.offset or 0, data.backgroundColor or colors.darkGray, data.primaryColor or colors.electricBlue, data.accentColor or colors.accentColor}) end
            if data.notifications then table.insert(notificationsUsers, {component.proxy(address), {data.xRes or 2560, data.yRes or 1440}, data.scale or 3, data.offset or 0, data.backgroundColor or colors.darkGray, data.primaryColor or colors.electricBlue, data.accentColor or colors.accentColor}) end
        end
    end
    file = io.open("/home/NIDAS/settings/fluidData", "r") --the local file opened above
    if file ~= nil then
        fluidMaximums = serialization.unserialize(file:read("*a"))
        for k, v in pairs(fluidMaximums) do
            fluidData[k] = {max=v.max, amount=0, name=v.name, id=k}
        end
        file:close()
    end
    file = io.open("/home/NIDAS/settings/userFluids", "r")
    if file ~= nil then
        fluidConfiguration = serialization.unserialize(file:read("*a"))
        file:close()
    end
end
local function save()
    local file = io.open("/home/NIDAS/settings/hudConfig", "w")
    file:write(serialization.serialize(glassData))
    file:close()
    local file = io.open("/home/NIDAS/settings/fluidData", "w")
    file:write(serialization.serialize(fluidMaximums))
    file:close()
    powerDisplayUsers = {}
    toolbarUsers = {}
    notificationsUsers = {}
    fluidDisplayUsers = {}

    for address, data in pairs(glassData) do
        if data.energyDisplay then
            table.insert(powerDisplayUsers, {component.proxy(address), {data.xRes or 2560, data.yRes or 1440}, data.scale or 3, data.backgroundColor or colors.darkGray, data.primaryColor or colors.electricBlue, data.accentColor or colors.accentColor, data.compactMode, data.powerSource})
            powerDisplay.changeColor(address, data.backgroundColor, data.primaryColor, data.accentColor)
            powerDisplay.remove(address)
        end
        if data.fluidDisplay then
            table.insert(fluidDisplayUsers, {component.proxy(address), {data.xRes or 2560, data.yRes or 1440}, data.scale or 3, data.backgroundColor or colors.darkGray, data.primaryColor or colors.electricBlue, data.accentColor or colors.accentColor})
            fluidDisplay.changeColor(address, data.backgroundColor, data.primaryColor, data.accentColor)
            fluidDisplay.remove(address)
        end
        if data.toolbar then
            table.insert(toolbarUsers, {component.proxy(address), {data.xRes or 2560, data.yRes or 1440}, data.scale or 3, data.offset or 0, data.backgroundColor or colors.darkGray, data.primaryColor or colors.electricBlue, data.accentColor or colors.accentColor})
            toolbar.changeColor(address, data.backgroundColor, data.primaryColor, data.accentColor)
            toolbar.remove(address)
        end
        if data.notifications then
            table.insert(notificationsUsers, {component.proxy(address), {data.xRes or 2560, data.yRes or 1440}, data.scale or 3, data.offset or 0, data.backgroundColor or colors.darkGray, data.primaryColor or colors.electricBlue, data.accentColor or colors.accentColor})
            --notifications.changeColor(address, data.backgroundColor, data.primaryColor, data.accentColor)
        end
    end
    package.loaded.powerdisplay = nil
    powerDisplay = require("hud.powerdisplay")
    package.loaded.fluiddisplay = nil
    fluidDisplay = require("hud.fluiddisplay")
end

local hud = {}

local selectedGlasses = "None"
local refresh = nil
--Power source names last received from the main server, for the "電力來源" choice.
local knownPowerSources = {}
local powerSourceLabels = {All = "全部加總", Cycle = "輪流顯示"}

local currentConfigWindow = {}
local function changeGlasses(glassAddress, data)
    selectedGlasses = glassAddress
    local x, y, gui, graphics, renderer, page = table.unpack(data)
    renderer.removeObject(currentConfigWindow)
    refresh(x, y, gui, graphics, renderer, page)
end

function hud.configure(x, y, gui, graphics, renderer, page)
    local renderingData = {x, y, gui, graphics, renderer, page}
    graphics.context().gpu.setActiveBuffer(page)
    --Rows relative to y (the menu's detail panel is not at the top of the screen).
    graphics.text(3, 2 * (y + 2) - 1, "選擇的眼鏡：")
    local onActivation = {}
    for address, componentType in component.list() do
        if componentType == "glasses" then
            if glassData[address] == nil then
                glassData[address] = {}
            end
            local displayName = glassData[address].owner or component.proxy(address).getBindPlayers() or address
            if glassData[address].owner == "None" then displayName = address end
            table.insert(onActivation, {displayName = displayName, value = changeGlasses, args = {address, renderingData}})
        end
    end
    local _, ySize = graphics.context().gpu.getBufferSize(page)
    table.insert(currentConfigWindow, gui.smallButton(x+19, y+2, gui.displayValue(selectedGlasses), gui.selectionBox, {x+24, y+2, onActivation}))
    table.insert(currentConfigWindow, gui.bigButton(x+2, y+tonumber(ySize)-4, "儲存設定", save))

    if selectedGlasses ~= "None" then
        local attributeChangeList = {
            {name = "眼鏡持有者",      attribute = "owner",            type = "string",    defaultValue = component.proxy(selectedGlasses).getBindPlayers()},
            {name = "解析度 (X)",   attribute = "xRes",             type = "number",    defaultValue = 2560},
            {name = "解析度 (Y)",   attribute = "yRes",             type = "number",    defaultValue = 1440},
            {name = "縮放",            attribute = "scale",            type = "number",    defaultValue = 3},
            {name = "精簡模式",     attribute = "compactMode",      type = "boolean",   defaultValue = false},
            {name = "UTC 時差",       attribute = "offset",           type = "number",    defaultValue = 0},
            {name = "主色",    attribute = "primaryColor",     type = "color",     defaultValue = colors.electricBlue},
            {name = "強調色",     attribute = "accentColor",      type = "color",     defaultValue = colors.magenta},
            {name = "背景色", attribute = "backgroundColor",  type = "color",     defaultValue = colors.darkGray},
            {name = "",                 attribute = nil,                type = "header",    defaultValue = nil},
            {name = "啟用的模組",   attribute = nil,                type = "header",    defaultValue = nil},
            {name = "  電力顯示", attribute = "energyDisplay",    type = "boolean",   defaultValue = true},
            {name = "  工具列覆蓋",attribute = "toolbar",          type = "boolean",   defaultValue = true},
            {name = "  通知",  attribute = "notifications",    type = "boolean",   defaultValue = true},
            {name = "  流體顯示",  attribute = "fluidDisplay",     type = "boolean",   defaultValue = true},
        }
        gui.multiAttributeList(x+3, y+3, page, currentConfigWindow, attributeChangeList, glassData, selectedGlasses)

        --Which power reading the power display shows: the total, one source, or each in turn (main server only).
        local sourceRow = y + 3 + #attributeChangeList + 1
        graphics.text(3, 2 * sourceRow - 1, "  電力來源")
        local function changePowerSource(value)
            glassData[selectedGlasses].powerSource = value
            renderer.removeObject(currentConfigWindow)
            refresh(x, y, gui, graphics, renderer, page)
        end
        local choices = {
            {displayName = powerSourceLabels.All, value = changePowerSource, args = {"All"}},
            {displayName = powerSourceLabels.Cycle, value = changePowerSource, args = {"Cycle"}}
        }
        for _, name in ipairs(knownPowerSources) do
            table.insert(choices, {displayName = name, value = changePowerSource, args = {name}})
        end
        local current = glassData[selectedGlasses].powerSource or "All"
        table.insert(
            currentConfigWindow,
            gui.smallButton(x + 15, sourceRow, powerSourceLabels[current] or current, gui.selectionBox, {x + 21, sourceRow, choices})
        )
    end

    renderer.update()
    return currentConfigWindow
end
refresh = hud.configure

local hysteresis = 0.02
local function getMax(fluidAmount)
    local power = 0
    local max = 1000
    if fluidAmount < 1000000 then
        while (max * 2^power) < fluidAmount * (1 - hysteresis) do
            power = power + 1
        end
    else
        max = 1000000
        while (max * 2^power) < fluidAmount * (1 - hysteresis) do
            power = power + 1
        end
    end
    return max * 2 ^ power
end

local function saveFluidData()
    local file = io.open("/home/NIDAS/settings/fluidData", "w")
    file:write(serialization.serialize(fluidMaximums))
    file:close()
end

local function updateFluidData()
    local doSave = false
    local fluids = require("lib.utils.fluids").inNetwork()
    if fluids ~= nil then
        local iter = 0
        for _, f in pairs(fluids) do
            if type(f) == "table" then 
                local amount = f.amount
                local name = f.label
                local id = f.name
                local data = fluidMaximums[id]
                local maximum = 0
                if not data then
                    maximum = getMax(amount)
                    fluidMaximums[id] = {max=maximum, name=name}
                    doSave = true
                else
                    maximum = data.max
                    if data.max < amount then
                        maximum = getMax(amount)
                        fluidMaximums[id] = {max=maximum, name=name}
                        doSave = true
                    end
                end
                fluidData[id] = {amount=amount, name=name, max=maximum, id=id}
            end
            iter = iter + 1
            if iter == 20 then
                os.sleep()
            end
        end
        if doSave then
            saveFluidData()
        end
    end
end

function hud.updateFluidSettings()
    local file = io.open("/home/NIDAS/settings/userFluids", "r")
    if file ~= nil then
        fluidConfiguration = serialization.unserialize(file:read("*a"))
        file:close()
    end
    for address, data in pairs(glassData) do
        fluidDisplay.remove(address)
        table.insert(fluidDisplayUsers, {component.proxy(address), {data.xRes or 2560, data.yRes or 1440}, data.scale or 3, data.backgroundColor or colors.darkGray, data.primaryColor or colors.electricBlue, data.accentColor or colors.accentColor})
        fluidDisplay.changeColor(address, data.backgroundColor, data.primaryColor, data.accentColor)
    end
end

local loop = 20
function hud.update(serverInfo)
    if serverInfo then
        if serverInfo.powerSources then
            knownPowerSources = {}
            for _, source in ipairs(serverInfo.powerSources) do
                table.insert(knownPowerSources, source.name)
            end
        end
        powerDisplay.widget(
            powerDisplayUsers,
            {own = serverInfo.power, sources = serverInfo.powerSources, total = serverInfo.powerTotal}
        )
        toolbar.widget(toolbarUsers)
        notifications.widget(notificationsUsers)
        if loop == 20 then
            updateFluidData()
            fluidDisplay.widget(fluidDisplayUsers, fluidData, fluidConfiguration)
            loop = 0
        end
    end
    loop = loop + 1
end
load()
return hud
