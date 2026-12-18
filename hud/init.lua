--HUD（AR 眼鏡）：只投影機器資訊到每台機器上方（機器資訊規格，2026-12-18 定案）。
--  - 眼鏡畫面先不放任何卡：電力、流體、工具列、通知都不畫（hud/powerdisplay.lua 等程式碼留著，之後要再接回來）。
--  - AR 眼鏡統一綁 Main：只有 Main 畫投影，用 Main 的 feed（含子主機回報的機器、忙碌率、平均 EU/t、座標）；
--    子主機啟用 HUD 也不畫，清單顯示「子主機不畫」。
--  - 每個眼鏡終端（glasses 元件）在設定頁填終端方塊的世界座標（OpenGlasses 的世界物件座標相對於終端），
--    沒填就不投影，清單顯示「沒填終端座標」。
--存檔 settings/hudConfig：[終端位址] = {owner, labels（投影開關）, termX, termY, termZ, labelHeight, labelSize, ……}
--（舊版的卡片設定 xRes、energyDisplay、powerSource 等照樣留在存檔裡，現在不用）。
local settings = require("core.settings")
local ar = require("lib.graphics.ar")
local component = require("component")
local computer = require("computer")
local machineLabels = require("hud.machineLabels")

local glassData = {}
local function load()
    glassData = settings.load("hudConfig", nil)
    if type(glassData) ~= "table" then glassData = {} end
end

local cleared = {} --[終端位址] = true：這次開機已經清過眼鏡上的舊東西（舊版的卡片）
local function clearOnce(address)
    if cleared[address] then return end
    cleared[address] = true
    local proxy = component.proxy(address)
    if proxy then pcall(ar.clear, proxy) end
    machineLabels.clear(address)
end

local function save()
    settings.save("hudConfig", glassData)
    --設定改了：清掉重畫（位置、大小可能變了）
    for address in pairs(glassData) do
        cleared[address] = nil
        clearOnce(address)
    end
end

local hud = {}

local function serverModule()
    local okRuntime, runtime = pcall(require, "core.runtime")
    local record = okRuntime and runtime.get("server") or nil
    return record and type(record.func) == "table" and record.func or nil
end

local function isMain()
    local server = serverModule()
    if server == nil or server.isMain == nil then return false end
    local ok, main = pcall(server.isMain)
    return ok and main == true
end

--有填終端座標、開著投影的眼鏡終端
local function terminals()
    local list = {}
    for address, data in pairs(glassData) do
        if type(data) == "table" and data.labels ~= false then
            local x, y, z = tonumber(data.termX), tonumber(data.termY), tonumber(data.termZ)
            local proxy = x and y and z and component.proxy(address) or nil
            if proxy then
                table.insert(list, {glasses = proxy, address = address, origin = {x, y, z},
                    height = tonumber(data.labelHeight) or 2, size = tonumber(data.labelSize) or 10})
            end
        end
    end
    return list
end

local selectedGlasses = "None"
local refresh = nil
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
            if glassData[address] == nil then glassData[address] = {} end
            local okOwner, owner = pcall(component.proxy(address).getBindPlayers)
            local displayName = glassData[address].owner or (okOwner and owner) or address
            if glassData[address].owner == "None" then displayName = address end
            table.insert(onActivation, {displayName = displayName, value = changeGlasses, args = {address, renderingData}})
        end
    end
    local _, ySize = graphics.context().gpu.getBufferSize(page)
    table.insert(currentConfigWindow, gui.smallButton(x+19, y+2, gui.displayValue(selectedGlasses), gui.selectionBox, {x+24, y+2, onActivation}))
    table.insert(currentConfigWindow, gui.bigButton(x+2, y+tonumber(ySize)-4, "儲存設定", save))

    if selectedGlasses ~= "None" and glassData[selectedGlasses] ~= nil then
        local okOwner, owner = pcall(component.proxy(selectedGlasses).getBindPlayers)
        local attributeChangeList = {
            {name = "眼鏡持有者", attribute = "owner", type = "string", defaultValue = okOwner and owner or nil},
            {name = "機器投影", attribute = "labels", type = "boolean", defaultValue = true},
            {name = "終端座標 X", attribute = "termX", type = "number"},
            {name = "終端座標 Y", attribute = "termY", type = "number"},
            {name = "終端座標 Z", attribute = "termZ", type = "number"},
            {name = "投影高度(格)", attribute = "labelHeight", type = "number", defaultValue = 2, minValue = 1, maxValue = 16},
            {name = "投影字級", attribute = "labelSize", type = "number", defaultValue = 10, minValue = 1, maxValue = 100},
        }
        if glassData[selectedGlasses].labels == nil then glassData[selectedGlasses].labels = true end
        gui.multiAttributeList(x+3, y+3, page, currentConfigWindow, attributeChangeList, glassData, selectedGlasses)
        local row = y + 3 + #attributeChangeList + 2
        graphics.context().gpu.setActiveBuffer(page)
        graphics.text(3, 2 * row - 1, "終端座標：眼鏡終端方塊的座標（F3 看），機器投影以它為原點", gui.borderColor())
        graphics.text(3, 2 * (row + 1) - 1, "眼鏡只在 Main 畫機器上方的投影；眼鏡畫面先不放卡片", gui.borderColor())
    end

    renderer.update()
    return currentConfigWindow
end
refresh = hud.configure

--清單與說明分頁的狀態（core/runtime.lua 的 getStatus）
function hud.getStatus()
    if not isMain() then
        return "子主機", "AR 眼鏡統一綁 Main，這台不畫投影（在 Main 啟用 HUD）", 0xFFC940
    end
    local any = false
    for address, componentType in component.list() do
        if componentType == "glasses" then
            any = true
            local data = glassData[address]
            if type(data) ~= "table" or not (tonumber(data.termX) and tonumber(data.termY) and tonumber(data.termZ)) then
                return "沒填座標", "到設定頁選眼鏡，填眼鏡終端方塊的座標，機器才投影得上去", 0xFFC940
            end
        end
    end
    if not any then return "沒有眼鏡", "這台沒接眼鏡終端（glasses）", 0xFFC940 end
    return nil
end

--fluidSelector 會呼叫（流體卡現在不畫，只重讀設定）
function hud.updateFluidSettings()
    load()
end

--每 2 秒更新一次投影（只有 Main）
local lastLabels = -math.huge
local wasMain = nil
function hud.update(_)
    local now = computer.uptime()
    if now - lastLabels < 2 then return end
    lastLabels = now
    local main = isMain()
    for address, componentType in component.list() do
        if componentType == "glasses" then clearOnce(address) end
    end
    if not main then
        if wasMain then
            --剛從 Main 改成子主機：拿掉已經畫的投影
            for address in pairs(glassData) do cleared[address] = nil; clearOnce(address) end
        end
        wasMain = false
        return
    end
    wasMain = true
    local server = serverModule()
    if server == nil or server.feed == nil then return end
    local ok, data = pcall(server.feed, {"machines"})
    if not ok or type(data) ~= "table" then return end
    machineLabels.update(terminals(), data.machines)
end

load()
return hud
