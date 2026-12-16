local flags = require("core.flags")
local component = require("component")
local computer = require("computer")
local serialization = require("serialization")
local event = require("event")
local states         = require("server.entities.states")
local report = require("lib.utils.report")
local transposers = require("lib.utils.transposers")
local machineDisplay = {}
local reportName = "modules.displays.machineDisplay"

-- 忙碌率設定（/home/NIDAS/settings/machineDisplayConfig）：
-- utilization：是否記錄；sampleSeconds：每台多久取樣一次；
-- pruneMinutes：多久沒讀到（拆掉、離線、找不到）就刪掉這台的統計；
-- stuckSeconds：輸入倉有東西但機器不運轉持續多久才算「卡住」（避開換配方的空檔）。
local config = {utilization = true, sampleSeconds = 5, pruneMinutes = 60, stuckSeconds = 60}
local configPath = "/home/NIDAS/settings/machineDisplayConfig"

local function loadConfig()
    local file = io.open(configPath, "r")
    if file then
        local saved = serialization.unserialize(file:read("*a"))
        file:close()
        if type(saved) == "table" then
            for key, value in pairs(saved) do config[key] = value end
        end
    end
end

local function saveConfig()
    local file = io.open(configPath, "w")
    if file then
        file:write(serialization.serialize(config))
        file:close()
    end
    transposers.save()
end

-- 忙碌率：每台每個時段只存一個指數移動平均值（0～1），不存歷史取樣，不存檔。
-- 取樣共用主伺服器原本對機器的讀取（status.active 來自 isMachineActive()，見 get-multiblock-status），
-- 不另外呼叫機器；主伺服器每次只讀幾台、輪流讀（constants.machineReadsPerUpdate）。
-- 忙碌＝運轉中。卡住＝輸入倉／輸入匯流排有東西、機器允許運作卻不運轉，持續 stuckSeconds 秒以上；
-- 要讀得到輸入倉內容，必須在輸入倉旁接轉運器並在設定頁填機器名稱（見 lib/utils/transposers.lua），
-- 沒接的機器 stuck 為 nil（無法判斷）。卡住不算忙碌（本來就不運轉）。
local periods = {{key = "m1", seconds = 60}, {key = "m10", seconds = 600}, {key = "h1", seconds = 3600}}
local utilization = {} -- 機器位址 -> {name, ema = {m1, m10, h1}, lastSampleAt, lastReadAt, lastSeenAt, inputSince, stuck}
local lastPass = -math.huge

local function sample(address, status, now)
    local entry = utilization[address]
    if entry == nil then
        entry = {ema = {}, lastReadAt = nil, lastSeenAt = now}
        utilization[address] = entry
    end
    if status.sampledAt == nil or status.sampledAt == entry.lastReadAt then return end
    entry.lastReadAt = status.sampledAt
    if status.state == nil or status.state.name == states.MISSING.name then return end
    entry.lastSeenAt = now
    entry.name = status.name
    if entry.lastSampleAt ~= nil and now - entry.lastSampleAt < (tonumber(config.sampleSeconds) or 5) then return end

    local busy = status.active == true
    -- 卡住：只在「允許運作但不運轉」時讀輸入倉，運轉中或停機時不呼叫轉運器
    if not busy and status.state.name == states.IDLE.name then
        local hasInput = transposers.machineHasInput(status.name)
        if hasInput == nil then
            entry.inputSince = nil
            entry.stuck = nil
        elseif hasInput then
            entry.inputSince = entry.inputSince or now
            entry.stuck = now - entry.inputSince >= (tonumber(config.stuckSeconds) or 60)
        else
            entry.inputSince = nil
            entry.stuck = false
        end
    else
        entry.inputSince = nil
        entry.stuck = (#transposers.forMachine(status.name) > 0) and false or nil
    end

    local value = busy and 1 or 0
    for _, period in ipairs(periods) do
        local old = entry.ema[period.key]
        if old == nil or entry.lastSampleAt == nil then
            entry.ema[period.key] = value
        else
            local alpha = 1 - math.exp(-(now - entry.lastSampleAt) / period.seconds)
            entry.ema[period.key] = old + alpha * (value - old)
        end
    end
    entry.lastSampleAt = now
end

-- 給主機回報：每台送整數百分比與卡住狀態，數字沒變就不會被送出（見 lib/utils/report.lua）。
local function publish()
    local data = {}
    for address, entry in pairs(utilization) do
        if entry.lastSampleAt ~= nil then
            data[address] = {
                name = entry.name,
                m1 = math.floor((entry.ema.m1 or 0) * 100 + 0.5),
                m10 = math.floor((entry.ema.m10 or 0) * 100 + 0.5),
                h1 = math.floor((entry.ema.h1 or 0) * 100 + 0.5),
                stuck = entry.stuck
            }
        end
    end
    report.publish(reportName, data)
end

local function trackUtilization(data)
    if not config.utilization or data == nil or type(data.multiblocks) ~= "table" then return end
    local now = computer.uptime()
    if now - lastPass < 1 then return end
    lastPass = now
    for address, status in pairs(data.multiblocks) do
        -- 別台主機轉來的狀態（Main 上有 source）由那台自己記，會透過回報送到 Main
        if type(status) == "table" and status.source == nil then
            local ok, err = pcall(sample, address, status, now)
            if not ok and flags.debug then print("忙碌率取樣失敗：" .. tostring(err)) end
        end
    end
    local pruneSeconds = (tonumber(config.pruneMinutes) or 60) * 60
    for address, entry in pairs(utilization) do
        if now - entry.lastSeenAt > pruneSeconds then utilization[address] = nil end
    end
    publish()
end

--給其他模組：這台的忙碌率 {m1, m10, h1}（0～1）與 stuck；沒有統計時回傳 nil。
function machineDisplay.getUtilization(address)
    local entry = utilization[address]
    if entry == nil or entry.lastSampleAt == nil then return nil end
    return {m1 = entry.ema.m1, m10 = entry.ema.m10, h1 = entry.ema.h1, stuck = entry.stuck}
end

local gui = require("lib.graphics.gui")
local graphics = require("lib.graphics.graphics")
local renderer = require("lib.graphics.renderer")

local machineList = {}

local function save()
    local file = io.open("/home/NIDAS/settings/machineDisplayData", "w")
    local temp = {}
    for i = 1, #machineList do
        temp[i] = machineList[i].update
        machineList[i].update = nil
    end
    file:write(serialization.serialize(machineList))
    file:close()
    for i = 1, #machineList do
        machineList[i].update = temp[i]
    end
end
local machineConstructor = nil
local function load()
    local file = io.open("/home/NIDAS/settings/machineDisplayData", "r")
    if file then
        local machinesToAdd = serialization.unserialize(file:read("*a")) or {}
        for i = 1, #machinesToAdd do
            local data = machinesToAdd[i]
            local setAddress = machineConstructor(data.x, data.y, true)
            setAddress(data.address, true)
        end
        file:close()
        renderer.update()
    end
end

local inView = false
--Set while the menu's 開始監控 shows this screen as the monitor: tiles are not clickable, no buttons are shown.
local monitoring = false

local function gridAlignedX()
    return 1 + 21 * math.floor((renderer.getX() - 1) / 21)
end

local function gridAlignedY()
    return 1 + 3 * math.floor((renderer.getY() - 1) / 3)
end

local function genericMachine(savedX, savedY, skipRendering)
    local context = graphics.context()
    local border = gui.borderColor()
    local emptyBar = 0x111111
    local accent = gui.accentColor()
    local progress = gui.primaryColor()
    local gpu = context.gpu
    local xLoc = savedX or gridAlignedX()
    local yLoc = savedY or gridAlignedY()
    local page = renderer.createObject(xLoc, yLoc, 21, 3, true)
    gpu.setActiveBuffer(page)
    --Initialization
    local function reset(x, y, skipProgress)
        graphics.text(x, y*2+1, "│          ╭───", emptyBar)
        graphics.text(x, y*2+3, "╰──────────╯", emptyBar)
        if not skipProgress then
            graphics.text(x+12, y*2+3, "---", progress)
            graphics.text(x+16, y*2+3, "---s", progress)
        end
    end

    --Borders
    graphics.text(1, 1, "┎╴╶────────────────╮", border)
    graphics.text(14, 1, "╶", border)
    graphics.text(16, 3, "┭───╯", border)
    graphics.text(16, 5, "┊", border)
    graphics.text(3, 1, "設定機器", accent)
    reset(1, 1)

    local function fillBar(x, y, percentage)
        local function between(p, min, max) return (p > min and p < max) end
        local function fill(row, chars) graphics.text(x, (y*2)+(2*row)-1, chars, progress) end
        if between(percentage, 0, 13/17) then fill(1, "│") end
        if between(percentage, 1/17, 2/17) then fill(2, "╰") end
        if between(percentage, 2/17, 3/17) then fill(2, "╰─") end
        if between(percentage, 3/17, 4/17) then fill(2, "╰──") end
        if between(percentage, 4/17, 5/17) then fill(2, "╰───") end
        if between(percentage, 5/17, 6/17) then fill(2, "╰────") end
        if between(percentage, 6/17, 7/17) then fill(2, "╰─────") end
        if between(percentage, 7/17, 8/17) then fill(2, "╰──────") end
        if between(percentage, 8/17, 9/17) then fill(2, "╰───────") end
        if between(percentage, 9/17, 10/17) then fill(2, "╰────────") end
        if between(percentage, 10/17, 11/17) then fill(2, "╰─────────") end
        if between(percentage, 11/17, 12/17) then fill(2, "╰──────────") end
        if between(percentage, 12/17, 13/17) then fill(2, "╰──────────╯") end
        if between(percentage, 13/17, 14/17) then fill(1, "│          ╭") end
        if between(percentage, 14/17, 15/17) then fill(1, "│          ╭─") end
        if between(percentage, 15/17, 16/17) then fill(1, "│          ╭──") end
        if between(percentage, 16/17, 17/17) then fill(1, "│          ╭───") end
    end
    local function update(x, y, data, address)
        if data == nil or data.state == nil then return end
        if data.state.name == states.ON.name or data.state.name == states.BROKEN.name then
            local currentProgress = data.progress
            local maxProgress = data.maxProgress
            local percentage = currentProgress / maxProgress
            fillBar(x, y, percentage)

            local currentString = ""..tostring(math.floor(currentProgress/20))
            while #currentString < 3 do currentString = " "..currentString end
            graphics.text(x+12, y*2+3, currentString, progress)
            local maxString = tostring(math.ceil(maxProgress/20)).."s"
            while #maxString < 4 do maxString = maxString.." " end
            graphics.text(x+16, y*2+3, maxString, progress)
            if maxProgress - currentProgress <= 5 then reset(x, y, true) end
            if data.state.name == states.BROKEN.name then
                graphics.text(x+1, y*2+1, "故障", accent)
            end
        elseif data.state.name == states.IDLE.name then
            reset(x, y)
        elseif data.state.name == states.OFF.name then
            reset(x, y)
            graphics.text(x+1, y*2+1, "已停機", 0xFF0000)
        elseif data.state.name == states.MISSING.name then
            reset(x, y)
            graphics.text(x+1, y*2+1, "找不到", 0xFF0000)
        end
        -- 10 分鐘忙碌率；卡住時改顯示「卡住」（故障、停機、找不到時那一格已有文字，不蓋掉）
        local util = config.utilization and machineDisplay.getUtilization(address)
        if util and (data.state.name == states.ON.name or data.state.name == states.IDLE.name) then
            if util.stuck then
                graphics.text(x+2, y*2+1, "卡住    ", 0xFF0000)
            else
                graphics.text(x+2, y*2+1, gui.truncate("忙" .. math.floor((util.m10 or 0) * 100 + 0.5) .. "%   ", 8), gui.borderColor())
            end
        end
    end
    local function delete()
        renderer.removeObject(page)
        graphics.clear()
        renderer.update()
        for i = 1, #machineList do
            local machine = machineList[i]
            if machine.x == xLoc and machine.y == yLoc then
                table.remove(machineList, i)
                save()
            end
        end
    end
    local function setMachine(savedAddress, skipSaving)
        local file = io.open("/home/NIDAS/settings/known-machines", "r")
        local knownMachines = {}
        if file then
            knownMachines = serialization.unserialize(file:read("*a")) or {}
            file:close()
        end
        local values = {}
        local duplicate
        for address, machine in pairs(knownMachines) do
            duplicate = false
            for _, v in pairs(machineList) do
                if address == v.address then
                    duplicate = true
                    break
                end
            end
            if not duplicate then
                table.insert(values,
                {displayName = machine.name,
                value = address,
                args = nil})
            end
        end
        local value = savedAddress or gui.selectionBox(xLoc, yLoc, values)
        if value then
            gpu.setActiveBuffer(page)
            local name = knownMachines[value].name
            graphics.text(1, 1, "┎╴╶────────────────╮", border)
            graphics.text(3, 1, name, accent)
            graphics.text(3+gui.textWidth(name), 1, "╶", border)
            gpu.setActiveBuffer(0)
            renderer.update()
            table.insert(machineList, {address = value, x = xLoc, y = yLoc, update = update})
            if not skipSaving then save() end
        end
    end
    local onActivation = {
        {displayName = "設定機器",
        value = setMachine,
        args = {}},
        {displayName = "移除",
        value = delete,
        args = {}}
    }
    if not monitoring then
        renderer.setClickable(page, gui.selectionBox, {xLoc, yLoc, onActivation}, {xLoc, yLoc}, {xLoc+20, yLoc+3})
    end
    gpu.setActiveBuffer(0)
    if not skipRendering then renderer.update() end
    return setMachine
end
machineConstructor = genericMachine

local function returnToMenu()
    inView = false
    renderer.switchWindow("main")
    renderer.clearWindow("machineDisplay")
    renderer.update()
end

local function displayView()
    inView = true
    local context = graphics.context()
    machineList = {}
    renderer.switchWindow("machineDisplay")
    gui.smallButton(1, (context.height), "< < < 返回", returnToMenu, {}, nil, gui.primaryColor())
    local divider = renderer.createObject(1, context.height - 1, context.width, 1)
    context.gpu.setActiveBuffer(divider)
    local bar = ""
    for i = 1, context.width do bar = bar .. "▂" end
    graphics.text(1, 1, bar, gui.borderColor())
    context.gpu.setActiveBuffer(0)
    local onActivation = {
        {displayName = "新增顯示",
        value = genericMachine,
        args = {}}
    }
    load()
    renderer.setClickable(divider, gui.selectionBox, {gridAlignedX, gridAlignedY, onActivation}, {1, 1}, {context.width, context.height-2}, true)
end

--Monitor mode for the menu's 開始監控 (until the monitor wall exists): the same tiles, read-only and without
--buttons. A click anywhere shows 「返回選單」 for exitButtonSeconds; onExit is called after returning to the menu.
local exitButtonSeconds = 10
local monitorExit = nil
local exitButton = nil
local exitTimer = nil

local function hideExitButton()
    exitTimer = nil
    if not monitoring or exitButton == nil then return end
    renderer.removeObject(exitButton)
    exitButton = nil
    local context = graphics.context()
    context.gpu.setActiveBuffer(0)
    context.gpu.fill(1, context.height, context.width, 1, " ")
    renderer.update()
end

local function leaveMonitor()
    if exitTimer ~= nil then event.cancel(exitTimer) end
    exitTimer = nil
    exitButton = nil
    monitoring = false
    inView = false
    renderer.switchWindow("main")
    renderer.clearWindow("machineDisplay")
    local onExit = monitorExit
    monitorExit = nil
    if onExit then onExit() else renderer.update() end
end

local function showExitButton()
    if not monitoring then return end
    if exitButton == nil then
        exitButton = gui.smallButton(1, graphics.context().height, "< < < 返回選單", leaveMonitor, {}, nil, gui.primaryColor())
        renderer.update()
    end
    if exitTimer ~= nil then event.cancel(exitTimer) end
    exitTimer = event.timer(exitButtonSeconds, hideExitButton, 1)
end

function machineDisplay.monitorView(onExit)
    monitoring = true
    inView = true
    monitorExit = onExit
    machineList = {}
    local context = graphics.context()
    renderer.switchWindow("machineDisplay")
    --1x1 object whose click area is the whole screen, low priority (see renderer.setClickable).
    local clickArea = renderer.createObject(1, 1, 1, 1)
    renderer.setClickable(clickArea, showExitButton, nil, {1, 1}, {context.width + 1, context.height + 1}, true)
    load()
    renderer.update()
end

function machineDisplay.windowButton()
    return {name = "機器", func = displayView}
end
--gui.bigButton(40, graphics.context().height-4, "Machines", displayView, _, _, true)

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
        {name = "記錄忙碌率", attribute = "utilization", type = "boolean", defaultValue = true},
        {name = "取樣間隔(秒)", attribute = "sampleSeconds", type = "number", defaultValue = 5, minValue = 1, maxValue = 600},
        {name = "清除統計(分)", attribute = "pruneMinutes", type = "number", defaultValue = 60, minValue = 1, maxValue = 10080},
        {name = "卡住門檻(秒)", attribute = "stuckSeconds", type = "number", defaultValue = 60, minValue = 5, maxValue = 3600}
    }
    gui.multiAttributeList(x + 3, y + 1, page, currentConfigWindow, attributeChangeList, config)
    graphics.text(3, 2 * (y + 6) - 1, "卡住＝輸入倉有東西但機器不運轉；需在輸入倉旁接轉運器，", gui.borderColor())
    graphics.text(3, 2 * (y + 7) - 1, "機器名稱填「主伺服器」設定裡的名稱，再選輸入倉在哪一面。", gui.borderColor())
    transposers.configureRows(x, y + 9, page, currentConfigWindow, math.max(1, tonumber(ySize) - 16 - y), refresh)
    table.insert(currentConfigWindow, gui.bigButton(x + 2, y + tonumber(ySize) - 4, "儲存設定", saveConfig))
    renderer.update()
    return currentConfigWindow
end

function machineDisplay.update(data)
    trackUtilization(data)
    if inView and data ~= nil then
        graphics.context().gpu.setActiveBuffer(0)
        for i = 1, #machineList do
            local machine = machineList[i]
            machine.update(machine.x, machine.y, data.multiblocks[machine.address], machine.address)
        end
    end
end

loadConfig()

return machineDisplay
