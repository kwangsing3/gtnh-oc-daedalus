local settings = require("core.settings")
local transposers = require("lib.utils.transposers")
local configureTransposers = require("modules.displays.transposerSettings")
local machineDisplay = {}
local reportName = "modules.displays.machineDisplay"

-- 忙碌率設定（/home/NIDAS/settings/machineDisplayConfig；平均 EU/t 跟著忙碌率一起取樣、一起清除）：
-- utilization：是否記錄；sampleSeconds：每台多久取樣一次；
-- pruneMinutes：多久沒讀到（拆掉、離線、找不到）就刪掉這台的統計；
-- stuckSeconds：輸入倉有東西但機器不運轉持續多久才算「卡住」（避開換配方的空檔）。
local config = {utilization = true, sampleSeconds = 5, pruneMinutes = 60, stuckSeconds = 60}
local configName = "machineDisplayConfig"

local function loadConfig()
    local saved = settings.load(configName, nil)
    if type(saved) == "table" then
        for key, value in pairs(saved) do config[key] = value end
    end
end

local function saveConfig()
    settings.save(configName, config)
    transposers.save()
end

-- 忙碌率與卡住的統計在 modules/displays/machineDisplay/utilization.lua
local utilization = require("modules.displays.machineDisplay.utilization")(config, reportName)
machineDisplay.getUtilization = utilization.get

local gui = require("lib.graphics.gui")
local graphics = require("lib.graphics.graphics")
local renderer = require("lib.graphics.renderer")
local panelMonitor = require("lib.graphics.panelMonitor")

--畫面（使用者要求：不讓玩家手動放置機器格，用算的排滿整個畫面）：說明分頁的「開啟畫面」與「開始監控」
--都整頁畫 lib/graphics/machinePanel.lua（經 panels 的 "machines"）：依螢幕大小與機器數量排成多欄，
--問題機器排前，放不下自動換頁；螢幕拼法決定解析度（lib/graphics/screenSize.lua）。
--舊版手動放置的存檔 settings/machineDisplayData 不再使用（留著不刪）。
local lastData = nil

--資料：有區網連線時用它的 feed（含子主機與它們回報的忙碌率），否則用本機最近一次的資料。
local function machinesFeed(keys)
    local okRuntime, runtime = pcall(require, "core.runtime")
    local record = okRuntime and runtime.get("server") or nil
    if record and type(record.func) == "table" and record.func.feed then
        local ok, data = pcall(record.func.feed, keys)
        if ok and type(data) == "table" then return data end
    end
    local list = {}
    local multiblocks = lastData and lastData.multiblocks or {}
    for address, status in pairs(multiblocks) do
        if type(status) == "table" then
            local stateName = type(status.state) == "table" and status.state.name or status.state
            local okUtil, util = pcall(utilization.get, address, status)
            util = okUtil and type(util) == "table" and util or {}
            table.insert(list, {
                address = address,
                name = tostring(status.name or address:sub(1, 8)),
                source = status.source,
                state = stateName and tostring(stateName) or nil,
                problems = tonumber(status.problems),
                active = status.active,
                m10 = tonumber(util.m10),
                h1 = tonumber(util.h1),
                eu10 = tonumber(util.e10), -- 平均 EU/t
                euH1 = tonumber(util.eh1),
                stuck = util.stuck,
                location = status.location
            })
        end
    end
    table.sort(list, function(a, b) return a.name < b.name end)
    local result = {}
    for _, key in ipairs(keys or {}) do result[key] = list end
    return result
end

local function openPanel(onExit)
    local ok, message = pcall(panelMonitor.open, "machines", machinesFeed, function()
        if onExit then onExit() else renderer.update() end
    end, nil)
    if not ok then
        if tostring(message):find("interrupted") then error(message, 0) end
        pcall(renderer.switchWindow, "main")
        error(message, 0)
    end
end

--「開始監控」（沒有區網連線時主選單用這個）：點畫面出現「返回選單」
function machineDisplay.monitorView(onExit)
    openPanel(onExit)
end

function machineDisplay.windowButton()
    return {name = "機器", func = function() openPanel(nil) end}
end

local currentConfigWindow = {}
function machineDisplay.configure(x, y, _, _, _, page)
    graphics.context().gpu.setActiveBuffer(page)
    local _, ySize = graphics.context().gpu.getBufferSize(page)
    local function refresh()
        renderer.removeObject(currentConfigWindow)
        currentConfigWindow = {}
        graphics.context().gpu.setActiveBuffer(page)
        graphics.context().gpu.fill(1, 1, 200, math.max(1, tonumber(ySize) - 5), " ")
        machineDisplay.configure(x, y, gui, graphics, renderer, page)
    end
    local attributeChangeList = {
        {name = "記錄忙碌率/EU", attribute = "utilization", type = "boolean", defaultValue = true},
        {name = "取樣間隔(秒)", attribute = "sampleSeconds", type = "number", defaultValue = 5, minValue = 1, maxValue = 600},
        {name = "清除統計(分)", attribute = "pruneMinutes", type = "number", defaultValue = 60, minValue = 1, maxValue = 10080},
        {name = "卡住門檻(秒)", attribute = "stuckSeconds", type = "number", defaultValue = 60, minValue = 5, maxValue = 3600}
    }
    gui.multiAttributeList(x + 3, y + 1, page, currentConfigWindow, attributeChangeList, config)
    graphics.text(3, 2 * (y + 6) - 1, "卡住＝輸入倉有東西但機器不運轉；需在輸入倉旁接轉運器，", gui.borderColor())
    graphics.text(3, 2 * (y + 7) - 1, "機器名稱填「區網連線」設定裡的名稱，再選輸入倉在哪一面。", gui.borderColor())
    configureTransposers(x, y + 9, page, currentConfigWindow, math.max(1, tonumber(ySize) - 16 - y), refresh)
    table.insert(currentConfigWindow, gui.bigButton(x + 2, y + tonumber(ySize) - 4, "儲存設定", saveConfig))
    renderer.update()
    return currentConfigWindow
end

function machineDisplay.update(data)
    if data ~= nil then lastData = data end
    utilization.track(data)
end

loadConfig()

return machineDisplay
