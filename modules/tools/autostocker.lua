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
local report = require("lib.utils.report")
local transposers = require("lib.utils.transposers")

local craftablesList = {}
local stockingLevels = {}
local currentlyCrafting = {}
local requestTrackers = {}
local windowRefresh = nil
local currentConfigWindow = {}
local failures = {}
local searchKey = {keyword = ""}
-- enabled：是否自動下單；timeoutMinutes：單子卡住超過這麼多分鐘就自動取消；
-- reservedCpus：保留給玩家下單的 CPU 名稱，逗號分隔，自動補貨不會用
-- clearInput：逾時取消後，自動清空卡住那台機器的輸入倉（轉運器設定見 lib/utils/transposers.lua）
local config = {enabled = true, timeoutMinutes = 50, reservedCpus = "", clearInput = true}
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
    transposers.save()
end
local function save()
    local file = io.open("/home/NIDAS/settings/stockingLevels", "w")
    file:write(serialization.serialize(stockingLevels))
    file:close()
    windowRefresh(searchKey.keyword)
end

local function load(quiet)
    local file = io.open("/home/NIDAS/settings/stockingLevels", "r")
    if file then
        stockingLevels = serialization.unserialize(file:read("*a")) or {}
        file:close()
        if not quiet then renderer.update() end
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

-- 查 ME 網路一律經過 meInterface()：優先用 ME 控制器（me_controller），沒有才退回 me_interface
-- （見 lib/utils/me.lua）。找不到時回傳 nil 並提示一次，不讓主程式停掉。
local meLib = require("lib.utils.me")
local meMissingLines = {"找不到 ME 控制器（me_controller），無法自動補貨。"}
for _, line in ipairs(meLib.hintLines) do table.insert(meMissingLines, line) end
local meHintLogged = false
local function meInterface()
    local net = meLib.get("getCraftables")
    if net ~= nil then
        meHintLogged = false -- 之後若又拔掉，再提示一次
        return net
    end
    if not meHintLogged then
        meHintLogged = true
        for _, line in ipairs(meMissingLines) do printLog(line, colors.red) end
    end
    return nil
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

-- craftablesList：補貨編輯畫面要列的樣板，"名稱|damage" -> true
-- initialized：編輯畫面的樣板清單是否已讀好（自動補貨本身不需要它）
initialized = false
local patternCachePath = "/home/NIDAS/settings/autostockerPatterns"

local function savePatternCache()
    local file = io.open(patternCachePath, "w")
    if file then
        file:write(serialization.serialize(craftablesList))
        file:close()
    end
end

local function loadPatternCache()
    local file = io.open(patternCachePath, "r")
    if file == nil then return false end
    local saved = serialization.unserialize(file:read("*a"))
    file:close()
    if type(saved) ~= "table" then return false end
    for key in pairs(saved) do craftablesList[key] = true end
    return next(craftablesList) ~= nil
end

-- 快速讀法：getItemsInNetwork({isCraftable = true}) 一次拿回所有可合成物品的 label 和 damage。
-- 這版 OC 回傳的物品有沒有 isCraftable 欄位還沒在遊戲內確認，所以每一項都要有
-- isCraftable == true 才採用；出錯、回傳空表或欄位不對時回傳 nil，改用慢速讀法。
local function readCraftablesFast()
    local net = meLib.get("getItemsInNetwork")
    if net == nil then return nil end
    local ok, items = pcall(net.getItemsInNetwork, {isCraftable = true})
    if not ok or type(items) ~= "table" or items[1] == nil then return nil end
    local found, total = {}, 0
    for _, item in ipairs(items) do
        if type(item) ~= "table" or item.isCraftable ~= true then return nil end
        if item.label ~= nil then
            local key = item.label.."|"..tostring(item.damage or 0)
            if not found[key] then
                found[key] = true
                total = total + 1
            end
        end
    end
    if total == 0 then return nil end
    return found, total
end

-- 讀 ME 裡全部樣板，只給編輯畫面列清單用，在背景分批進行，不卡主程式：
-- 每次 update 做一步。先試上面的快速讀法；不行就改用 getCraftables() 後逐個 getItemStack
-- （每個至少 1 tick），每次 update 只處理 slowBatch 個。
-- 讀完才更新清單並存到 patternCachePath；使用者還在畫面上就直接刷新。
-- 不等所有 CPU 空閒（舊版會一直等到全部 CPU 閒下來才顯示）。
local patternLoad = nil -- 讀取中的狀態；nil 表示沒有在讀
local patternLoadFailed = false
local slowBatch = 5
local refreshView -- 在 displayView 之後定義
local statusX = 34 -- 底部狀態列的起點，在「返回」「重新讀取樣板」兩個按鈕右邊

local function drawLoadStatus()
    if not inView or patternLoad == nil then return end
    local context = graphics.context()
    context.gpu.setActiveBuffer(0)
    context.gpu.fill(statusX, context.height, context.width - statusX + 1, 1, " ")
    local progress = "準備中"
    if patternLoad.total ~= nil then
        progress = "已讀 "..tostring(patternLoad.index).." / "..tostring(patternLoad.total)
    end
    graphics.text(statusX, 2 * context.height - 1, "樣板背景讀取中，可先離開，晚點再回來看  "..progress, gui.accentColor())
end

local function startPatternLoad()
    if patternLoad ~= nil then
        printLog("樣板已在背景讀取中", gui.accentColor())
        return false
    end
    if meInterface() == nil then return false end
    patternLoad = {index = 0}
    patternLoadFailed = false
    printLog("開始在背景讀取樣板", gui.primaryColor())
    drawLoadStatus()
    return true
end

local function finishPatternLoad(found, total)
    craftablesList = found
    savePatternCache()
    initialized = true
    patternLoad = nil
    printLog("已讀取 "..tostring(total).." 個樣板", gui.primaryColor())
    if inView then refreshView() end
end

local function failPatternLoad(message)
    patternLoad = nil
    patternLoadFailed = true
    printLog(message, colors.red)
    if inView then refreshView() end
end

local function stepPatternLoad()
    local state = patternLoad
    if state == nil then return end
    local me = meInterface()
    if me == nil then
        failPatternLoad("讀取樣板中斷：找不到 ME")
        return
    end
    if state.craftables == nil then
        local found, total = readCraftablesFast()
        if found ~= nil then
            finishPatternLoad(found, total)
            return
        end
        printLog("無法一次讀取可合成物品，改用逐個讀取（較慢）", gui.accentColor())
        local ok, craftables = pcall(me.getCraftables)
        if not ok or type(craftables) ~= "table" then
            failPatternLoad("讀取樣板失敗："..tostring(craftables))
            return
        end
        state.craftables = craftables
        state.total = #craftables
        state.found = {}
        drawLoadStatus()
        return
    end
    for _ = 1, slowBatch do
        local i = state.index + 1
        local craftable = state.craftables[i]
        if craftable == nil then break end
        state.index = i
        local okStack, itemStack = pcall(craftable.getItemStack)
        if okStack and type(itemStack) == "table" and itemStack.label ~= nil then
            state.found[itemStack.label.."|"..tostring(itemStack.damage or 0)] = true
        end
    end
    if state.index >= state.total then
        finishPatternLoad(state.found, state.total)
    else
        drawLoadStatus()
    end
end

-- 自動補貨只查有設定目標量的項目：用名稱＋damage 向 ME 要那一個樣板，
-- 不用先掃整個 ME。查到的結果記起來；查不到的 5 分鐘後再試（可能之後才加樣板）。
local resolved = {} -- "名稱|damage" -> {request = 函式, name = 內部名稱} 或 {missingUntil = 時間}
local function resolvePattern(key)
    local entry = resolved[key]
    if entry ~= nil then
        if entry.request ~= nil then return entry end
        if computer.uptime() < entry.missingUntil then return nil end
    end
    local me = meInterface()
    if me == nil then return nil end
    local label, damage = string.match(key, "^(.*)|(%-?%d+)$")
    if label == nil then return nil end
    local ok, list = pcall(me.getCraftables, {label = label, damage = tonumber(damage)})
    if ok and type(list) == "table" and list[1] ~= nil then
        local okStack, itemStack = pcall(list[1].getItemStack)
        entry = {request = list[1].request, name = okStack and type(itemStack) == "table" and itemStack.name or nil}
        resolved[key] = entry
        return entry
    end
    resolved[key] = {missingUntil = computer.uptime() + 300}
    return nil
end

inView = false
local function returnToMenu()
    inView = false
    renderer.switchWindow("main")
    renderer.clearWindow("autostocker")
    renderer.update()
end

-- refresh：讀完樣板後刷新畫面用，這時不自動再開始讀取（避免讀取失敗後一直重試）
local function displayView(refresh)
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
    -- 直接檢查，不經 meInterface()，免得同一段提示又寫進右側紀錄而在畫面上出現兩次
    if not initialized then initialized = loadPatternCache() end
    if not initialized and meLib.get("getCraftables") == nil then
        for i, line in ipairs(meMissingLines) do
            graphics.text(3, 1 + 2 * i, line, i == 1 and colors.red or 0xFFFFFF)
        end
    elseif not initialized then
        -- 還沒有樣板清單：在背景讀，不卡住主程式
        if patternLoad == nil and not refresh then startPatternLoad() end
        local lines
        if patternLoad ~= nil then
            lines = {
                "樣板正在背景讀取，第一次需要一些時間。",
                "可以先離開這個畫面，主程式和補貨照常運作，",
                "晚點再回來看；讀完會自動顯示清單。"
            }
        else
            lines = {
                "讀取樣板失敗，原因見右側紀錄。",
                "離開這個畫面再進來會重新讀取。"
            }
        end
        for i, line in ipairs(lines) do
            graphics.text(3, 1 + 2 * i, line, i == 1 and gui.accentColor() or 0xFFFFFF)
        end
    else
        idPages = nil
        levelPage = nil
        displayPatterns()
        searchBox()
        stockingEditor()
        gui.smallButton(16, context.height, "重新讀取樣板", startPatternLoad, {}, nil, gui.primaryColor())
    end
    renderer.update()
    drawLoadStatus()
end

refreshView = function()
    renderer.switchWindow("main")
    renderer.clearWindow("autostocker")
    displayView(true)
end

function autostocker.windowButton()
    return {name = "自動補貨", func = displayView}
end

function autostocker.configure(x, y, _, _, _, page)
    graphics.context().gpu.setActiveBuffer(page)
    local _, ySize = graphics.context().gpu.getBufferSize(page)
    local function refresh()
        renderer.removeObject(currentConfigWindow)
        currentConfigWindow = {}
        graphics.context().gpu.setActiveBuffer(page)
        graphics.context().gpu.fill(1, 1, 200, math.max(1, tonumber(ySize) - 5), " ")
        autostocker.configure(x, y, gui, graphics, renderer, page)
    end
    table.insert(currentConfigWindow, gui.bigButton(x+2, y+tonumber(ySize)-4, "儲存設定", saveConfig))
    local attributeChangeList = {
        {name = "自動下單", attribute = "enabled", type = "boolean", defaultValue = true},
        {name = "卡住取消(分)", attribute = "timeoutMinutes", type = "number", defaultValue = 50},
        {name = "保留CPU", attribute = "reservedCpus", type = "string", defaultValue = ""},
        {name = "取消後清空輸入倉", attribute = "clearInput", type = "boolean", defaultValue = true},
    }
    gui.multiAttributeList(x+3, y+3, page, currentConfigWindow, attributeChangeList, config, nil, nil)
    transposers.configureRows(x, y + 9, page, currentConfigWindow, math.max(1, tonumber(ySize) - 15 - y), refresh)
    renderer.update()
    return currentConfigWindow
end

-- 保留給玩家的 CPU 名稱（設定裡逗號分隔，前後空白忽略）
local function reservedCpuSet()
    local set, count = {}, 0
    for name in string.gmatch(tostring(config.reservedCpus or ""), "[^,，]+") do
        name = string.match(name, "^%s*(.-)%s*$")
        if name ~= "" then
            set[name] = true
            count = count + 1
        end
    end
    return set, count
end

-- 選一台空閒的 CPU，下單時指定它，之後才知道要取消哪一台。
-- 保留 CPU 一律不用。有設定保留 CPU 時只用有名字的 CPU：
-- 不指定名稱會交給 AE 自己挑，可能挑到保留的那台。
local function pickFreeCpu()
    local me = meInterface()
    if me == nil then return false, nil end
    local ok, cpus = pcall(me.getCpus)
    if not ok or type(cpus) ~= "table" then
        printLog("讀取 CPU 失敗："..tostring(cpus), colors.red)
        return false, nil
    end
    local reserved, reservedCount = reservedCpuSet()
    local unnamedFree, named = 0, nil
    for i = 1, #cpus do
        local name = cpus[i].name
        if not cpus[i].busy then
            if name ~= nil and name ~= "" then
                if named == nil and not reserved[name] then named = name end
            else
                unnamedFree = unnamedFree + 1
            end
        end
    end
    if named ~= nil then return true, named end
    if reservedCount == 0 and unnamedFree > 0 then return true, nil end
    return false, nil
end

-- 依名稱＋damage 向 ME 查目前庫存，查不到當 0
local function storedAmount(pattern)
    local entry = resolvePattern(pattern)
    local name = entry and entry.name
    if name == nil then return nil end
    local damage = tonumber(string.match(pattern, "|(%-?%d+)$")) or 0
    local me = meInterface()
    if me == nil then return nil end
    local ok, item = pcall(me.getItemInNetwork, {name = name, damage = damage})
    if not ok then
        printLog("查詢庫存失敗："..getName(pattern), colors.red)
        return nil
    end
    if type(item) == "table" and item.size ~= nil then
        return item.size
    end
    return 0
end

-- 卡住 CPU 正在處理／等待的材料（pendingItems、activeItems），回傳 "名稱|damage" 與 label 的集合；
-- 這兩個 API 的實際回傳格式尚待遊戲內 dump 確認，讀不到時回傳 nil。
local function cpuMaterials(cpu)
    local set, any = {}, false
    for _, method in ipairs({"activeItems", "pendingItems"}) do
        if cpu[method] ~= nil then
            local ok, items = pcall(cpu[method])
            if ok and type(items) == "table" then
                any = true
                for _, item in pairs(items) do
                    if type(item) == "table" then
                        if item.name then set[item.name .. "|" .. tostring(item.damage or 0)] = true end
                        if item.label then set[item.label] = true end
                    end
                end
            end
        end
    end
    return any and set or nil
end

-- 找輸入倉裡有這些材料的轉運器（就是可能卡住的機器），排入清空。
local function clearStuckMachines(materials, pattern)
    if not config.clearInput then return end
    if materials == nil then
        printLog("讀不到卡住 CPU 的材料，無法判斷是哪台機器：請手動清空", colors.red)
        return
    end
    local queued = 0
    for _, item in ipairs(transposers.list()) do
        local entry = item.entry
        if entry.input ~= nil and entry.output ~= nil and entry.autoClear ~= false then
            local contents = transposers.readSide(item.address, entry.input)
            local match = false
            for _, stack in ipairs(contents and contents.items or {}) do
                if materials[tostring(stack.name) .. "|" .. tostring(stack.damage or 0)] or materials[stack.label] then
                    match = true
                    break
                end
            end
            if match and transposers.requestClear(item.address, pattern) then queued = queued + 1 end
        end
    end
    if queued == 0 then
        printLog("沒有找到輸入倉裡有卡住材料的機器", gui.accentColor())
    else
        printLog("排入清空 " .. queued .. " 台機器的輸入倉", gui.primaryColor())
    end
end

-- 取消卡住的單：先找下單時指定的 CPU，沒有指定時找正在做這個物品的 CPU
local function cancelStuckJob(tracker)
    local me = meInterface()
    if me == nil then return false end
    local ok, cpus = pcall(me.getCpus)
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
                -- 取消前先記下材料，取消後 CPU 就清空了
                local materials = config.clearInput and cpuMaterials(entry.cpu) or nil
                local okCancel, canceled = pcall(entry.cpu.cancel)
                if okCancel and canceled then
                    local okClear, err = pcall(clearStuckMachines, materials, tracker.pattern)
                    if not okClear then printLog("清空輸入倉出錯：" .. tostring(err), colors.red) end
                end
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
        local entry = resolvePattern(pattern)
        if entry ~= nil then
            local ok, tracker
            if cpuName ~= nil then
                ok, tracker = pcall(entry.request, amount, true, cpuName)
            else
                ok, tracker = pcall(entry.request, amount)
            end
            if not ok then resolved[pattern] = nil end -- 樣板可能被拿掉，下次重新查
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
        if stockingLevel > 0 and resolvePattern(label) ~= nil then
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
    -- 由後往前，移除項目時才不會跳過下一筆
    for i = #requestTrackers, 1, -1 do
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


-- 回報給 Main：追蹤中的單數、失敗中的項目數、清空佇列長度（數字沒變就不會送出）
local lastPublish = -math.huge
local function publishReport()
    local now = computer.uptime()
    if now - lastPublish < 1 then return end
    lastPublish = now
    local failed = 0
    for _, value in pairs(failures) do
        if value then failed = failed + 1 end
    end
    report.publish("modules.tools.autostocker", {
        enabled = config.enabled and true or false,
        tracking = #requestTrackers,
        failed = failed,
        clearing = transposers.clearing()
    })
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
    stepPatternLoad() -- 背景讀樣板，每次只做一步
    local okStep, stepError = pcall(transposers.step, 4) -- 清空輸入倉，每次最多搬 4 格
    if not okStep then printLog("清空輸入倉出錯：" .. tostring(stepError), colors.red) end
    publishReport()
    if meInterface() ~= nil then
        -- 檢查完成與逾時不受 CPU 等待影響，CPU 全忙時更需要檢查卡住的單
        checkFinishedTasks()
        if cpuTimeout == 0 and config.enabled then
            doCraftingTasks()
        end
    end
    if cpuTimeout ~= 0 then
        cpuTimeout = cpuTimeout - 1
    end
    stockingEditor()
end

loadConfig()
transposers.setLogger(function(message) printLog(message, gui.accentColor()) end)
load(true) -- 開機就讀目標量，不必先開畫面

return autostocker