local component = require("component")
local computer = require("computer")
local serialization = require("serialization")
local transforms = require("transforms")
local states         = require("server.entities.states")
local colors         = require("graphics.colors")
local autostocker = {}

local gui = require("lib.graphics.gui")
local graphics = require("lib.graphics.graphics")
local renderer = require("lib.graphics.renderer")

local craftablesList = {}
local stockingLevels = {}
local currentlyCrafting = {}
local requestTrackers = {}
local windowRefresh = nil
local currentConfigWindow = {}
local failures = {}
local searchKey = {keyword = ""}
local itemNames = {} -- "名稱|damage" -> 內部名稱（getItemInNetwork 查數量用）
local config = {timeoutMinutes = 50} -- 單子卡住超過這麼多分鐘就自動取消
local configPath = "/home/NIDAS/settings/autostockerConfig"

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
end
local function save()
    local file = io.open("/home/NIDAS/settings/stockingLevels", "w")
    file:write(serialization.serialize(stockingLevels))
    file:close()
    windowRefresh(searchKey.keyword)
end

local function load()
    local file = io.open("/home/NIDAS/settings/stockingLevels", "r")
    if file then
        stockingLevels = serialization.unserialize(file:read("*a")) or {}
        file:close()
        renderer.update()
    end
end

local x = 18
local y = 1
local width = 50
local maxLines = graphics.context().height - 12
local log = {""}

local function printLog(newline, color)
    color = color or 0xFFFFFF
    -- 不在畫面中也記下來，回到畫面時看得到
    table.insert(log, 1, {text = newline, color = color})
    if #log > maxLines then
        table.remove(log, maxLines)
    end
    if inView then
        graphics.rectangle(x+width+1, 3, graphics.context().width-x-width-1, maxLines*2, colors.black)
        for i = 1, #log-1 do
            graphics.text(x+width+1, 1+(2*i), log[#log-i].text, log[#log-i].color)
        end
    end
end

local activePattern = ""
local renderedPattern = ""

local function getName(pattern)
    return string.gmatch(pattern, "[^%|]+")()
end

local editorPage = nil
local saveButton = nil
local numberInput = {}
local function stockingEditor()
    local context = graphics.context()
    local height = context.height-7
    if activePattern ~= renderedPattern then
        if #numberInput ~= 0 then
            renderer.removeObject(numberInput)
        end
        editorPage = gui.listFrame(x+width+1, height-3, context.width - width - 2 - x, 6, "補貨編輯")
        renderedPattern = activePattern
        context.gpu.setActiveBuffer(editorPage)
        graphics.rectangle(2, 5, context.width - width - 4 - x, 6, colors.black) --Clear the background
        graphics.text(4, 5, "樣板：", gui.accentColor())
        graphics.text(13, 5, getName(activePattern) or "錯誤", 0xFFFFFF)
        graphics.text(4, 7, "補貨至：", gui.accentColor())
        context.gpu.setActiveBuffer(0)
        local buttonWidth = 13
        graphics.rectangle(x+width+17, 2*height - 1, buttonWidth, 2, colors.black)
        numberInput = gui.multiAttributeList(x+width+16, height - 1, editorPage, numberInput, {{name = "", attribute = activePattern, type = "number", defaultValue = 0}}, stockingLevels, nil, buttonWidth)
        saveButton = gui.bigButton(x+width+1, height+3, "加入補貨清單", save, {}, context.width - width - 2 - x, false)
        local editorPages = numberInput
        table.insert(editorPages, 1, editorPage)
        table.insert(editorPages, 1, saveButton)
        renderer.update(editorPages)
    end
end

local function changeActivePattern(patternName)
    activePattern = patternName
end

function filterByLabel(data, keyword)
    local filtered = {}
    for key, value in pairs(data) do
        if string.find(string.lower(key), string.lower(keyword)) ~= nil then
            filtered[key] = value
        end
    end
    return filtered
end

local function sortByStockLevel(data, stocklevels)

end

local idPages = nil
local levelPage = nil
local function displayPatterns(filterString)
    filterString = filterString or ""
    local context = graphics.context()
    local height = context.height-5
    maxEntries = height-3
    context.gpu.fill(x+1, y+1, width-2, height-2, " ")
    local function formCurrentView(patterns)
        if idPages ~= nil then
            renderer.removeObject(idPages)
        end
        local buttons = {}
        local i = 1
        for uniqueID, _ in pairs(patterns) do
            label = getName(uniqueID)
            local onActivation = {
                {
                    displayName = "編輯補貨數量",
                    value = changeActivePattern,
                    args = {uniqueID}
                }
            }
            table.insert(
                buttons,
                {name = label, func = gui.selectionBox, args = {x + width / 2, y + i, onActivation}}
            )
            i = i + 1
            if i > maxEntries then break end
        end
        idPages = gui.multiButtonList(x, y, buttons, width, height, "樣板", colors.white, true)
        if levelPage == nil then
            levelPage = gui.listFrame(1, 1, x - 1, height, "數量")
        end
        context.gpu.setActiveBuffer(levelPage)
        graphics.rectangle(2, 5, x-3, 2*(height)-6, colors.black)
        local row = 5
        i = 1
        for label, _ in pairs(patterns) do
            local wantedLevel = stockingLevels[label] or 0
            if wantedLevel > 0 then
                graphics.text((x)/2 - (#tostring(wantedLevel))/2 + 1, row, tostring(wantedLevel), gui.accentColor())
            end
            row = row + 2
            i = i + 1
            if i > maxEntries then break end
        end
        context.gpu.setActiveBuffer(0)
    end
    local filteredPatterns = filterByLabel(craftablesList, filterString)
    formCurrentView(filteredPatterns)
    table.insert(idPages, 1, levelPage)
    renderer.update(idPages)
end

windowRefresh = displayPatterns
local function searchBox()
    local context = graphics.context()
    local searchFrame = renderer.createObject(x, context.height-4, width, 3)
    local top = "╭"
    local middle = "│"
    local bottom = "╰"
    for i = 1, width-2 do
        top = top .. "─"
        middle = middle .. " "
        bottom = bottom .. "─"
    end
    top = top .. "╮"
    middle = middle .. "│"
    bottom = bottom .. "╯"
    context.gpu.setActiveBuffer(searchFrame)
    graphics.text(1, 1, top, gui.primaryColor())
    graphics.text(1, 3, middle, gui.primaryColor())
    graphics.text(1, 5, bottom, gui.primaryColor())
    graphics.text(2, 3, "搜尋：", 0xFFFFFF)
    gui.multiAttributeList(x, context.height-4, searchFrame, currentConfigWindow, {{name = "搜尋：", attribute = "keyword", type = "string", defaultValue = ""}}, searchKey, nil, 35)
end

initialized = false
local function discoverPatterns(amount)
    amount = amount or 100000
    local context = graphics.context()
    local frame = gui.listFrame(context.width/2 - 11, context.height/2-3, 26, 4, "正在讀取樣板")
    renderer.update()
    local craftables = component.me_interface.getCraftables()
    local total = #craftables
    context.gpu.setActiveBuffer(0)
    graphics.text(context.width/2 + 1, context.height-4, "/ "..tostring(total), gui.primaryColor())
    graphics.text(context.width/2 - #tostring(total), context.height-4, "_", gui.primaryColor())
    for i, craftable in pairs(craftables) do
        if i ~= "n" then
            graphics.text(context.width/2 - #tostring(total), context.height-4, tostring(i), gui.accentColor())
        end
        if craftable ~= total then --Check for last entry
            local itemStack = craftable.getItemStack()
            craftablesList[itemStack.label.."|"..tostring(itemStack.damage)] = craftable.request
            itemNames[itemStack.label.."|"..tostring(itemStack.damage)] = itemStack.name
        end
        if i == amount then
            graphics.text(context.width/2 - 5, context.height-4, "DEBUG", gui.accentColor())
            break
        end
    end
    if not initialized then
        local cpus = component.me_interface.getCpus()
        local occupiedCpus = 0
        for i = 1, #cpus do
            if cpus[i].busy then occupiedCpus = occupiedCpus + 1 end
        end
        if occupiedCpus > 0 then
            graphics.text(context.width/2 - 6, context.height-4, "等待 CPU 空閒", gui.accentColor())
        end
        while occupiedCpus > 0 do
            local cpus = component.me_interface.getCpus()
            occupiedCpus = 0
            for i = 1, #cpus do
                if cpus[i].busy then occupiedCpus = occupiedCpus + 1 end
            end
            os.sleep(5)
        end
    end
    renderer.removeObject(frame)
    context.gpu.fill(1, 1, context.width, context.height-2, " ")
    displayPatterns()
    renderer.update()
    initialized = true
end

inView = false
local function returnToMenu()
    inView = false
    renderer.switchWindow("main")
    renderer.clearWindow("autostocker")
    renderer.update()
end

local function displayView()
    inView = true
    load()
    local context = graphics.context()
    renderer.switchWindow("autostocker")
    gui.smallButton(1, (context.height), "< < < 返回", returnToMenu, {}, nil, gui.primaryColor())
    local divider = renderer.createObject(1, context.height - 1, context.width, 1)
    context.gpu.setActiveBuffer(divider)
    local bar = ""
    for i = 1, context.width do bar = bar .. "▂" end
    graphics.text(1, 1, bar, gui.borderColor())
    context.gpu.setActiveBuffer(0)
    if not initialized then
        discoverPatterns() --Debug number
        searchBox()
        stockingEditor()
    else
        idPages = nil
        levelPage = nil
        displayPatterns()
        searchBox()
        stockingEditor()
    end
    renderer.update()
end

function autostocker.windowButton()
    return {name = "自動補貨", func = displayView}
end

function autostocker.configure(x, y, _, _, _, page)
    local renderingData = {x, y, gui, graphics, renderer, page}
    graphics.context().gpu.setActiveBuffer(page)
    local _, ySize = graphics.context().gpu.getBufferSize(page)
    table.insert(currentConfigWindow, gui.bigButton(x+2, y+tonumber(ySize)-4, "儲存設定", saveConfig))
    local attributeChangeList = {
        {name = "卡住取消(分)", attribute = "timeoutMinutes", type = "number", defaultValue = 50},
    }
    gui.multiAttributeList(x+3, y+3, page, currentConfigWindow, attributeChangeList, config, nil, nil)
    renderer.update()
    return currentConfigWindow
end

-- 選一台空閒的 CPU：優先選有名字的，下單時指定它，之後才知道要取消哪一台
local function pickFreeCpu()
    local ok, cpus = pcall(component.me_interface.getCpus)
    if not ok or type(cpus) ~= "table" then
        printLog("讀取 CPU 失敗："..tostring(cpus), colors.red)
        return false, nil
    end
    local free, named = 0, nil
    for i = 1, #cpus do
        if not cpus[i].busy then
            free = free + 1
            if named == nil and cpus[i].name ~= nil and cpus[i].name ~= "" then
                named = cpus[i].name
            end
        end
    end
    return free > 0, named
end

-- 依名稱＋damage 向 ME 查目前庫存，查不到當 0
local function storedAmount(pattern)
    local name = itemNames[pattern]
    if name == nil then return nil end
    local damage = tonumber(string.match(pattern, "|(%-?%d+)$")) or 0
    local ok, item = pcall(component.me_interface.getItemInNetwork, {name = name, damage = damage})
    if not ok then
        printLog("查詢庫存失敗："..getName(pattern), colors.red)
        return nil
    end
    if type(item) == "table" and item.size ~= nil then
        return item.size
    end
    return 0
end

-- 取消卡住的單：先找下單時指定的 CPU，沒有指定時找正在做這個物品的 CPU
local function cancelStuckJob(tracker)
    local ok, cpus = pcall(component.me_interface.getCpus)
    if not ok or type(cpus) ~= "table" then return false end
    for i = 1, #cpus do
        local entry = cpus[i]
        if entry.busy and entry.cpu ~= nil then
            local match = false
            if tracker.cpuName ~= nil then
                match = (entry.name == tracker.cpuName)
            else
                local okOutput, output = pcall(entry.cpu.finalOutput)
                if okOutput and type(output) == "table" then
                    match = (output.label.."|"..tostring(output.damage) == tracker.pattern)
                end
            end
            if match then
                local okCancel, canceled = pcall(entry.cpu.cancel)
                return okCancel and canceled
            end
        end
    end
    return false
end

local cpuTimeout = 0
local function requestCraft(pattern, amount)
    local hasFreeCpu, cpuName = pickFreeCpu()
    if hasFreeCpu then
        if craftablesList[pattern] ~= nil then
            local ok, tracker
            if cpuName ~= nil then
                ok, tracker = pcall(craftablesList[pattern], amount, true, cpuName)
            else
                ok, tracker = pcall(craftablesList[pattern], amount)
            end
            local okStatus, canceled = false, true
            if ok and tracker ~= nil then
                okStatus, canceled = pcall(tracker.isCanceled)
            end
            if not okStatus or canceled then
                if not failures[pattern] then
                    --printLog("Ordering "..tostring(math.floor(amount)).."x failed:", 0xFFFFFF)
                    printLog("F "..tostring(math.floor(amount)).."x "..getName(pattern), colors.red)
                end
                failures[pattern] = true
            else
                table.insert(requestTrackers, 1, {pattern = pattern, tracker = tracker, cpuName = cpuName, startTime = computer.uptime()})
                currentlyCrafting[pattern] = amount
                --printLog("Ordered "..tostring(math.floor(amount)).."x of:", 0xFFFFFF)
                printLog("+ "..tostring(math.floor(amount)).."x "..getName(pattern), colors.green)
                if failures[pattern] then
                    failures[pattern] = false
                end
            end
        end
    else
        if cpuTimeout == 0 then
            printLog("沒有空閒的 CPU 可下單！")
            cpuTimeout = 5000
        end
    end
end

local hysteresis = 0.05
local itemsPerCycle = 10
local itemIterator = nil
-- 只查有設定目標量的項目，每輪查 itemsPerCycle 項，不掃整個 ME
local pendingChecks = {}
local function doCraftingTasks()
    if #pendingChecks == 0 then
        for label, level in pairs(stockingLevels) do
            if type(level) == "number" and level > 0 then
                table.insert(pendingChecks, label)
            end
        end
        if #pendingChecks == 0 then return end
    end
    for i = 1, itemsPerCycle do
        local label = table.remove(pendingChecks)
        if label == nil then break end
        local stockingLevel = stockingLevels[label] or 0
        if stockingLevel > 0 and craftablesList[label] ~= nil then
            local stocked = storedAmount(label)
            if stocked ~= nil then
                local ordered = currentlyCrafting[label] or 0
                if stocked + ordered < (math.ceil(stockingLevel*(1-hysteresis))) then
                    requestCraft(label, stockingLevel - stocked - ordered)
                end
            end
        end
    end
end

local function checkFinishedTasks()
    for i = 1, #requestTrackers do
        local tracker = requestTrackers[i]
        if tracker ~= nil then
            local okCanceled, canceled = pcall(tracker.tracker.isCanceled)
            local okDone, done = pcall(tracker.tracker.isDone)
            local elapsed = computer.uptime() - (tracker.startTime or computer.uptime())
            local timeoutSeconds = (tonumber(config.timeoutMinutes) or 50) * 60
            if not okCanceled or not okDone then
                printLog("追蹤失敗，移除："..getName(tracker.pattern), colors.red)
                currentlyCrafting[tracker.pattern] = 0
                table.remove(requestTrackers, i)
            elseif canceled then
                printLog("- "..tostring(math.ceil(currentlyCrafting[tracker.pattern])).."x "..getName(tracker.pattern), gui.accentColor())
                currentlyCrafting[tracker.pattern] = 0
                table.remove(requestTrackers, i)
            elseif done then
                printLog("R "..tostring(math.ceil(currentlyCrafting[tracker.pattern])).."x "..getName(tracker.pattern), gui.primaryColor())
                currentlyCrafting[tracker.pattern] = 0
                table.remove(requestTrackers, i)
            elseif timeoutSeconds > 0 and elapsed > timeoutSeconds and not tracker.timedOut then
                if cancelStuckJob(tracker) then
                    printLog("逾時取消 "..getName(tracker.pattern), colors.red)
                    currentlyCrafting[tracker.pattern] = 0
                    table.remove(requestTrackers, i)
                else
                    -- 找不到對應的 CPU 就只記一次，不重複取消
                    printLog("逾時但無法取消 "..getName(tracker.pattern), colors.red)
                    tracker.timedOut = true
                end
            end
        end
    end
end


local lastKeyword = searchKey.keyword
function autostocker.update(data)
    if inView and data ~= nil then
        graphics.context().gpu.setActiveBuffer(0)
    end
    if inView and (lastKeyword ~= searchKey.keyword) then
        displayPatterns(searchKey.keyword)
        lastKeyword = searchKey.keyword
    end
    if initialized then
        -- 檢查完成與逾時不受 CPU 等待影響，CPU 全忙時更需要檢查卡住的單
        checkFinishedTasks()
        if cpuTimeout == 0 then
            doCraftingTasks()
        end
    end
    if cpuTimeout ~= 0 then
        cpuTimeout = cpuTimeout - 1
    end
    stockingEditor()
end

loadConfig()

return autostocker