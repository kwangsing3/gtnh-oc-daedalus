local settings = require("core.settings")
local component = require("component")
local computer = require("computer")
local serialization = require("serialization")
local transforms = require("transforms")
local states         = require("server.entities.states")
local colors         = require("lib.graphics.colors")
local autostocker = {}

local gui = require("lib.graphics.gui")
local graphics = require("lib.graphics.graphics")
local renderer = require("lib.graphics.renderer")

local craftablesList = {}
local stockingLevels = {}
local windowRefresh = nil
local currentConfigWindow = {}
local searchKey = {keyword = ""}
-- inView：是否正在顯示補貨編輯畫面；initialized：編輯畫面的樣板清單是否已讀好（自動補貨本身不需要它）。
-- 兩者都是這個模組自己的 local，不和流體選擇共用。
local inView = false
local initialized = false
-- enabled：是否自動下單；timeoutMinutes：單子卡住超過這麼多分鐘就自動取消；
-- reservedCpus：保留給玩家下單的 CPU 名稱，逗號分隔，自動補貨不會用；
-- batchPercent：每次最多下目標量的幾 %（使用者要求，預設 2），不夠的下一輪再補到滿
local config = {enabled = true, timeoutMinutes = 50, reservedCpus = "", batchPercent = 2}
local configName = "autostockerConfig"

local function loadConfig()
    local saved = settings.load(configName, nil)
    if type(saved) == "table" then
        for key, value in pairs(saved) do config[key] = value end
    end
end

local function saveConfig()
    settings.save(configName, config)
end
--目標量：記憶體裡的表就是準的，任何改動（輸入框、其他主機送來的）都立刻存檔（autoSave 每秒比對）。
--以前只有按「加入補貨清單」才存，而每次開畫面又從存檔讀回，沒按就離開的改動因此被蓋掉。
local savedLevels = nil
local lastSaveCheck = 0
local function saveLevels()
    local text = serialization.serialize(stockingLevels)
    if text ~= savedLevels and settings.save("stockingLevels", stockingLevels) ~= false then savedLevels = text end
end
local function autoSave()
    if computer.uptime() - lastSaveCheck < 1 then return end
    lastSaveCheck = computer.uptime()
    saveLevels()
end

local function save()
    saveLevels()
    if windowRefresh then windowRefresh(searchKey.keyword) end
end

--只在開機讀一次，讀進同一個表（輸入框與下單邏輯拿的都是這個表）。
local function load()
    local saved = settings.load("stockingLevels", nil)
    if type(saved) == "table" then
        for key in pairs(stockingLevels) do stockingLevels[key] = nil end
        for key, value in pairs(saved) do stockingLevels[key] = value end
    end
    savedLevels = serialization.serialize(stockingLevels)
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

--中文名稱（lib/utils/itemNames.lua，對不到時是英文）：樣板清單、補貨編輯、其他主機的清單顯示用。
local itemNames = require("lib.utils.itemNames")
local function displayName(pattern)
    local label = getName(pattern)
    return label and itemNames.display(label) or nil
end
local namesWantedCount = -1
local namesCheckedAt = -math.huge
local function wantNames()
    if computer.uptime() - namesCheckedAt < 10 then return end
    namesCheckedAt = computer.uptime()
    local count = 0
    for _ in pairs(craftablesList) do count = count + 1 end
    if count == namesWantedCount then return end
    namesWantedCount = count
    local labels = {}
    for key in pairs(craftablesList) do
        local label = getName(key)
        if label then labels[label] = true end
    end
    for key in pairs(stockingLevels) do
        local label = getName(key)
        if label then labels[label] = true end
    end
    itemNames.want(labels)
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
        graphics.text(13, 5, gui.truncate(displayName(activePattern) or "錯誤", context.width - width - 18 - x), 0xFFFFFF)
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

local function filterByLabel(data, keyword)
    local filtered = {}
    for key, value in pairs(data) do
        --英文（不分大小寫）或中文名稱含有關鍵字都算
        if itemNames.matches(getName(key) or key, keyword) then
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
    local maxEntries = height-3
    context.gpu.fill(x+1, y+1, width-2, height-2, " ")
    local function formCurrentView(patterns)
        if idPages ~= nil then
            renderer.removeObject(idPages)
        end
        local buttons = {}
        local i = 1
        for uniqueID, _ in pairs(patterns) do
            local label = displayName(uniqueID)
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

-- 樣板對應的物品：OC 1.12.24-GTNH 起 Craftable 的方法改名為 getStack()，舊版是 getItemStack()，
-- 兩個都試；都失敗時回傳 nil。
local function craftableStack(craftable)
    for _, method in ipairs({"getStack", "getItemStack"}) do
        local fn = craftable[method]
        if fn ~= nil then
            local ok, stack = pcall(fn)
            if ok and type(stack) == "table" then return stack end
        end
    end
    return nil
end

-- craftablesList：補貨編輯畫面要列的樣板，"名稱|damage" -> true
local patternCacheName = "autostockerPatterns"

local function savePatternCache()
    settings.save(patternCacheName, craftablesList)
end

local function loadPatternCache()
    local saved = settings.load(patternCacheName, nil)
    if type(saved) ~= "table" then return false end
    for key in pairs(saved) do craftablesList[key] = true end
    return next(craftablesList) ~= nil
end

-- 讀 ME 裡全部樣板，只給編輯畫面列清單用，在背景漸進進行（使用者要求：讀到哪些先顯示、邊讀邊存）：
-- - 不用 getItemsInNetwork（AE2 會在伺服器主執行緒把整個 ME 網路的物品轉一遍，大網路會卡住整台伺服器，
--   連 Main 都停）。OC 的 AE2 驅動沒有分頁呼叫，折衷是 getCraftables() 一次（只轉樣板，不碰物品），
--   再每 batchSeconds 秒逐個 getStack slowBatch 個（每個 1 tick），批與批之間主程式照常跑、照常送回報。
-- - 每批讀到的樣板立刻加進清單（craftablesList），畫面最多每 viewRefreshSeconds 秒刷新一次；
--   每 saveSeconds 秒存一次清單與進度（settings/autostockerPatterns、autostockerPatternLoad）。
-- - 中斷或重開機：開機發現有未完成的進度，就在背景接著讀；樣板總數沒變就從存的位置繼續，變了才從頭
--   （從頭時已讀到的照樣保留）。只有從第 1 個讀到最後的完整一輪，才用新清單取代（拿掉已刪除的樣板）。
-- 不等所有 CPU 空閒（舊版會一直等到全部 CPU 閒下來才顯示）。
local patternLoad = nil -- 讀取中的狀態；nil 表示沒有在讀
local patternLoadFailed = false
local progressName = "autostockerPatternLoad"
local batchSeconds = 0.5
local saveSeconds = 30
local viewRefreshSeconds = 10
local slowBatch = 5
local refreshView -- 在 displayView 之後定義
local statusX = 34 -- 底部狀態列的起點，在「返回」「重新讀取樣板」兩個按鈕右邊

local loadingScreen = false -- 畫面上是「樣板正在背景讀取」那段說明（還沒有清單），進度條畫在說明下面
local loadBarRow = 9         -- 進度條所在的螢幕列（說明文字在第 2-4 列）
local loadBarWidth = 40

-- 進度條：總數已知時畫已讀比例；還不知道總數（快速讀法進行中、準備中）時畫來回移動的一小段。
local function drawLoadBar(gpu, x, y, width, state)
    local filled, offset = 0, 0
    local label
    if state.total ~= nil and state.total > 0 then
        local ratio = math.min(1, state.index / state.total)
        filled = math.floor(width * ratio + 0.5)
        label = string.format("%d%%  已讀 %d / %d 個樣板", math.floor(ratio * 100), state.index, state.total)
    else
        local block = math.max(1, math.floor(width / 5))
        local span = width - block
        local t = math.floor(computer.uptime() * 4) % (span * 2 + 1)
        offset = t <= span and t or span * 2 - t
        filled = block
        label = "準備中：正在向 ME 要樣板清單（只有這一步會一次讀完）"
    end
    gpu.setBackground(0x000000)
    gpu.setForeground(0x333333)
    gpu.set(x, y, string.rep("█", width))
    gpu.setForeground(gui.accentColor())
    gpu.set(x + offset, y, string.rep("█", filled))
    gpu.setForeground(0xFFFFFF)
    gpu.fill(x, y + 1, width + 20, 1, " ")
    gpu.set(x, y + 1, label)
end

local function drawLoadStatusUnsafe()
    if not inView or patternLoad == nil then return end
    local context = graphics.context()
    local gpu = context.gpu
    gpu.setActiveBuffer(0)
    gpu.fill(statusX, context.height, context.width - statusX + 1, 1, " ")
    local progress = "準備中"
    if patternLoad.total ~= nil and patternLoad.total > 0 then
        progress = string.format("%d%%（%d / %d）", math.floor(math.min(1, patternLoad.index / patternLoad.total) * 100),
            patternLoad.index, patternLoad.total)
    end
    graphics.text(statusX, 2 * context.height - 1, "樣板背景讀取中，可先離開，晚點再回來看  "..progress, gui.accentColor())
    if loadingScreen then
        drawLoadBar(gpu, 3, loadBarRow, math.min(loadBarWidth, x + width - 6), patternLoad)
    end
end

-- 畫面出錯不能打斷讀取或主程式
local function drawLoadStatus()
    pcall(drawLoadStatusUnsafe)
end

local function saveProgress(state)
    settings.save(progressName, {index = state.index, total = state.total, fromStart = state.fromStart})
end

local function startPatternLoad(quiet)
    if patternLoad ~= nil then
        if not quiet then printLog("樣板已在背景讀取中", gui.accentColor()) end
        return false
    end
    if meInterface() == nil then return false end
    patternLoad = {index = 0, found = {}, lastBatch = -math.huge, lastSave = computer.uptime(),
        lastView = computer.uptime(), added = 0}
    patternLoadFailed = false
    printLog("開始在背景讀取樣板（讀到的會先顯示）", gui.primaryColor())
    drawLoadStatus()
    return true
end

local function finishPatternLoad(state)
    if state.fromStart then
        craftablesList = state.found -- 完整一輪：拿掉已刪除的樣板
    end
    savePatternCache()
    settings.save(progressName, {done = true})
    initialized = next(craftablesList) ~= nil
    patternLoad = nil
    loadingScreen = false
    printLog("已讀取 "..tostring(state.total).." 個樣板", gui.primaryColor())
    if inView then refreshView() end
end

local function failPatternLoad(message)
    if patternLoad ~= nil then
        pcall(savePatternCache)
        pcall(saveProgress, patternLoad)
    end
    patternLoad = nil
    loadingScreen = false
    patternLoadFailed = true
    printLog(message, colors.red)
    if inView then refreshView() end
end

local function stepPatternLoadUnsafe()
    local state = patternLoad
    if state == nil then return end
    local now = computer.uptime()
    if now - state.lastBatch < batchSeconds then return end
    state.lastBatch = now
    local me = meInterface()
    if me == nil then
        failPatternLoad("讀取樣板中斷：找不到 ME（已讀到的已存檔，接上後會接著讀）")
        return
    end
    if state.craftables == nil then
        local ok, craftables = pcall(me.getCraftables)
        if not ok or type(craftables) ~= "table" then
            failPatternLoad("讀取樣板失敗："..tostring(craftables))
            return
        end
        state.craftables = craftables
        state.total = #craftables
        -- 上次沒讀完、總數也沒變：從存的位置接著讀
        local saved = settings.load(progressName, nil)
        if type(saved) == "table" and not saved.done and saved.total == state.total and tonumber(saved.index) then
            state.index = math.min(tonumber(saved.index), state.total)
            state.fromStart = saved.fromStart and true or false
            for key in pairs(craftablesList) do state.found[key] = true end
            if state.index > 0 then printLog("接著上次讀到的第 "..tostring(state.index).." 個繼續", gui.primaryColor()) end
        else
            state.fromStart = true
        end
        saveProgress(state)
        drawLoadStatus()
        return
    end
    local before = next(craftablesList) ~= nil
    for _ = 1, slowBatch do
        local i = state.index + 1
        local craftable = state.craftables[i]
        if craftable == nil then break end
        state.index = i
        local itemStack = craftableStack(craftable)
        if itemStack ~= nil and itemStack.label ~= nil then
            local key = itemStack.label.."|"..tostring(itemStack.damage or 0)
            state.found[key] = true
            if not craftablesList[key] then
                craftablesList[key] = true -- 讀到就先加進清單
                state.added = state.added + 1
            end
        end
    end
    if state.index >= state.total then
        finishPatternLoad(state)
        return
    end
    if now - state.lastSave >= saveSeconds then
        state.lastSave = now
        savePatternCache()
        saveProgress(state)
    end
    initialized = next(craftablesList) ~= nil
    -- 清單從無到有時立刻換成清單畫面；之後最多每 viewRefreshSeconds 秒刷新一次（有新樣板才刷）
    if inView and initialized and ((not before) or (state.added > 0 and now - state.lastView >= viewRefreshSeconds)) then
        state.lastView, state.added = now, 0
        refreshView()
    else
        drawLoadStatus()
    end
end

-- 讀取出錯只記在紀錄，不打斷主程式
local function stepPatternLoad()
    local ok, message = pcall(stepPatternLoadUnsafe)
    if not ok then failPatternLoad("讀取樣板出錯："..tostring(message)) end
end

-- 開機時有未完成的讀取就在背景接著讀（ME 要接得上）；每次開機只試一次。
local resumeChecked = false
local function resumePatternLoad()
    if resumeChecked or patternLoad ~= nil then return end
    resumeChecked = true
    local saved = settings.load(progressName, nil)
    if type(saved) == "table" and not saved.done and meLib.get("getCraftables") ~= nil then
        if next(craftablesList) == nil then loadPatternCache() end
        startPatternLoad(true)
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
        local itemStack = craftableStack(list[1])
        -- 讀不到內部名稱就查不了庫存，不記成已找到，5 分鐘後再試
        if itemStack ~= nil and itemStack.name ~= nil then
            entry = {request = list[1].request, name = itemStack.name}
            resolved[key] = entry
            return entry
        end
    end
    resolved[key] = {missingUntil = computer.uptime() + 300}
    return nil
end

local function returnToMenu()
    inView = false
    renderedPattern = "" --下次開畫面重建補貨編輯（物件隨視窗清掉了）
    saveLevels()
    renderer.switchWindow("main")
    renderer.clearWindow("autostocker")
    renderer.update()
end

-- refresh：讀完樣板後刷新畫面用，這時不自動再開始讀取（避免讀取失敗後一直重試）
-- 補貨監控：本機的補貨回報畫成一整頁（lib/graphics/stockPanel.lua，和多螢幕的自動補貨面板同一個），
-- 從自動補貨畫面底部的「補貨監控」開啟；每 2 秒檢查，內容有變才重畫。
local stockPanel = require("lib.graphics.stockPanel")
local crafting --下單邏輯，檔案後面載入（modules/tools/autostocker/crafting.lua）
local monitorOpen, monitorSignature, lastMonitorDraw = false, nil, -math.huge
local function drawMonitor(force)
    local context = graphics.context()
    local gpu, w, h = context.gpu, context.width, context.height
    local data = crafting.reportData()
    local okSig, signature = pcall(serialization.serialize, data)
    signature = w .. "x" .. h .. (okSig and signature or tostring(computer.uptime()))
    if not force and signature == monitorSignature then return end
    monitorSignature = signature
    local ok, message = pcall(stockPanel.draw, gpu, w, h - 1, data or {}, require("lib.utils.hostname").get())
    if not ok then
        pcall(gpu.setActiveBuffer, 0)
        gpu.setBackground(0x000000)
        gpu.fill(1, 1, w, h - 1, " ")
        gpu.setForeground(colors.red)
        gpu.set(2, 2, gui.truncate("補貨監控：" .. tostring(message), w - 3))
        monitorSignature = nil
    end
end
local displayViewRef = nil
local function closeMonitor()
    monitorOpen, monitorSignature = false, nil
    renderer.switchWindow("main")
    renderer.clearWindow("autostockerMonitor")
    if displayViewRef then displayViewRef() else renderer.update() end
end
local function openMonitor()
    inView = false
    renderer.switchWindow("main")
    renderer.clearWindow("autostocker")
    renderedPattern = ""
    monitorOpen, monitorSignature = true, nil
    renderer.switchWindow("autostockerMonitor")
    gui.smallButton(1, graphics.context().height, "< < < 返回", closeMonitor, {}, nil, gui.primaryColor())
    renderer.update()
    pcall(drawMonitor, true)
    lastMonitorDraw = computer.uptime()
end

local function displayView(refresh)
    inView = true
    loadingScreen = false
    local context = graphics.context()
    renderer.switchWindow("autostocker")
    gui.smallButton(1, (context.height), "< < < 返回", returnToMenu, {}, nil, gui.primaryColor())
    gui.smallButton(33, (context.height), "補貨監控", openMonitor, {}, nil, gui.primaryColor())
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
                "讀到第一批就會先顯示清單，之後邊讀邊加、邊存檔。"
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
        loadingScreen = patternLoad ~= nil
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

displayViewRef = function() displayView(true) end
refreshView = function()
    renderer.switchWindow("main")
    renderer.clearWindow("autostocker")
    displayView(true)
end

function autostocker.windowButton()
    return {name = "自動補貨", func = displayView}
end

-- 其他主機的自動補貨（Main 的設定頁）：讀各主機回報的補貨清單，改目標量或開關時送回那台主機
-- （server/downlink.lua 的 "autostocker_set"），由那台存檔並自己下單；Main 不替它補。
local remoteHost = nil
local remotePage = 1
local remoteNotice = nil

local function serverModule()
    local okRuntime, runtime = pcall(require, "core.runtime")
    local record = okRuntime and runtime.get("server")
    return record and type(record.func) == "table" and record.func or nil
end

local function remoteHosts()
    local server = serverModule()
    if server == nil or server.getModuleReports == nil or not (server.isMain and server.isMain()) then return {} end
    local ok, list = pcall(server.getModuleReports)
    local hosts = {}
    if ok and type(list) == "table" then
        for _, entry in ipairs(list) do
            local data = type(entry.data) == "table" and entry.data["modules.tools.autostocker"]
            if not entry.isLocal and type(data) == "table" then
                table.insert(hosts, {name = entry.name, data = data, stale = entry.stale})
            end
        end
    end
    return hosts
end

local function sendRemote(host, change)
    local server = serverModule()
    if server == nil or server.downlink == nil then return false, "區網連線沒有啟用" end
    return server.downlink.send(host, "autostocker_set", change)
end

local function configureRemote(x, y, page, bottom, refresh)
    local hosts = remoteHosts()
    if #hosts == 0 then return end
    local gpu = graphics.context().gpu
    gpu.setActiveBuffer(page)
    graphics.text(3, 2*y-1, "其他主機的自動補貨（改了會送回那台存檔、由它自己下單）", gui.primaryColor())
    local selected = nil
    local bx = x + 2
    for _, host in ipairs(hosts) do
        if remoteHost == nil then remoteHost = host.name end
        if host.name == remoteHost then selected = host end
        local label = tostring(host.name) .. (host.stale and "（過時）" or "")
        table.insert(currentConfigWindow, gui.smallButton(bx, y+1, label, function()
            remoteHost, remotePage, remoteNotice = host.name, 1, nil
            refresh()
        end, nil, nil, host.name == remoteHost and gui.accentColor() or gui.primaryColor()))
        bx = bx + gui.textWidth(label) + 3
    end
    if selected == nil then return end
    local data = selected.data
    local role = data.role == "standby" and ("待命（負責：" .. tostring(data.owner or "?") .. "）") or (data.enabled and "負責下單" or "自動下單關閉")
    gpu.setActiveBuffer(page)
    graphics.text(3, 2*(y+2)-1, gui.truncate(role .. "　追蹤中 " .. tostring(data.tracking or 0) .. "　失敗 " .. tostring(data.failed or 0), 47), gui.borderColor())
    table.insert(currentConfigWindow, gui.smallButton(x+52, y+2, data.enabled and "關閉自動下單" or "開啟自動下單", function()
        local ok, reason = sendRemote(selected.name, {enabled = not data.enabled})
        remoteNotice = ok and "已送出，下次回報（約 10 秒）會更新" or ("送出失敗：" .. tostring(reason))
        refresh()
    end))
    local items = {}
    for key, value in pairs(data) do
        local label = type(key) == "string" and key:match("^item:(.+)$")
        if label and type(value) == "table" then table.insert(items, {label = label, item = value}) end
    end
    table.sort(items, function(a, b) return tostring(a.item.n) < tostring(b.item.n) end)
    local top = y + 4
    local rows = math.max(1, bottom - top)
    local pages = math.max(1, math.ceil(#items / rows))
    if remotePage > pages then remotePage = pages end
    gpu.setActiveBuffer(page)
    if remoteNotice then graphics.text(3, 2*(y+3)-1, gui.truncate(remoteNotice, 60), gui.accentColor()) end
    if #items == 0 then
        graphics.text(3, 2*top-1, "這台沒有設定目標量", gui.borderColor())
        return
    end
    for i = 1, rows do
        local entry = items[(remotePage - 1) * rows + i]
        if entry == nil then break end
        local row = top + i - 1
        local item = entry.item
        local stored = item.s and tostring(math.floor(item.s)) or "?"
        local low = item.s and item.t and item.s < item.t
        gpu.setActiveBuffer(page)
        graphics.text(3, 2*row-1, gui.truncate(itemNames.display(tostring(item.n or entry.label)), 30), item.c and gui.accentColor() or 0xFFFFFF)
        graphics.text(34, 2*row-1, stored .. " / ", low and colors.red or gui.borderColor())
        table.insert(currentConfigWindow, gui.smallButton(x + 34 + gui.textWidth(stored .. " / "), row, tostring(math.floor(item.t or 0)), function()
            local value = gui.numberInput(x + 35 + gui.textWidth(stored .. " / "), row, 12, item.t or 0, true, "", 0)
            if value ~= nil and value ~= (item.t or 0) then
                local ok, reason = sendRemote(selected.name, {label = entry.label, target = value})
                remoteNotice = ok and ("已送出：" .. itemNames.display(tostring(item.n)) .. " 目標 " .. tostring(value) .. "（0 = 不補）") or ("送出失敗：" .. tostring(reason))
            end
            refresh()
        end))
    end
    if pages > 1 then
        gpu.setActiveBuffer(page)
        graphics.text(3, 2*bottom-1, "第 " .. remotePage .. "/" .. pages .. " 頁", gui.borderColor())
        table.insert(currentConfigWindow, gui.smallButton(x+16, bottom, "上一頁", function() remotePage = math.max(1, remotePage - 1) refresh() end))
        table.insert(currentConfigWindow, gui.smallButton(x+26, bottom, "下一頁", function() remotePage = math.min(pages, remotePage + 1) refresh() end))
    end
end

function autostocker.configure(x, y, _, _, _, page)
    graphics.context().gpu.setActiveBuffer(page)
    local _, ySize = graphics.context().gpu.getBufferSize(page)
    table.insert(currentConfigWindow, gui.bigButton(x+2, y+tonumber(ySize)-4, "儲存設定", saveConfig))
    local attributeChangeList = {
        {name = "自動下單", attribute = "enabled", type = "boolean", defaultValue = true},
        {name = "卡住取消(分)", attribute = "timeoutMinutes", type = "number", defaultValue = 50},
        {name = "保留CPU", attribute = "reservedCpus", type = "string", defaultValue = ""},
        {name = "每次下單(%)", attribute = "batchPercent", type = "number", defaultValue = 2, minValue = 1, maxValue = 100},
    }
    gui.multiAttributeList(x+3, y+3, page, currentConfigWindow, attributeChangeList, config, nil, nil)
    local function refresh()
        renderer.removeObject(currentConfigWindow)
        currentConfigWindow = {}
        local gpu = graphics.context().gpu
        gpu.setActiveBuffer(page)
        gpu.fill(1, y + 1, 200, math.max(1, tonumber(ySize) - 5 - y), " ")
        autostocker.configure(x, y, gui, graphics, renderer, page)
    end
    local ok, message = pcall(configureRemote, x, y + 8, page, y + tonumber(ySize) - 6, refresh)
    if not ok then
        graphics.context().gpu.setActiveBuffer(page)
        graphics.text(3, 2*(y+8)-1, gui.truncate("其他主機的自動補貨讀取失敗：" .. tostring(message), 60), colors.red)
    end
    graphics.context().gpu.setActiveBuffer(0)
    renderer.update()
    return currentConfigWindow
end

-- 子主機：收 Main 送來的設定（{label, target} 或 {enabled}），存檔後照常由這台下單。
local remoteHandlerSet = false
local function registerRemoteHandler()
    if remoteHandlerSet then return end
    local server = serverModule()
    if server == nil or server.downlink == nil then return end
    remoteHandlerSet = true
    server.downlink.on("autostocker_set", function(change)
        if type(change) ~= "table" then return end
        if type(change.label) == "string" and tonumber(change.target) then
            local target = math.max(0, math.floor(tonumber(change.target)))
            stockingLevels[change.label] = target > 0 and target or nil
            settings.save("stockingLevels", stockingLevels)
            printLog("Main 改了目標量：" .. tostring(displayName(change.label)) .. " → " .. target, gui.accentColor())
        end
        if change.enabled ~= nil then
            config.enabled = change.enabled and true or false
            saveConfig()
            printLog("Main " .. (config.enabled and "開啟" or "關閉") .. "了自動下單", gui.accentColor())
        end
    end)
end

-- 下單邏輯在 modules/tools/autostocker/crafting.lua
crafting = require("modules.tools.autostocker.crafting")({
    config = config,
    stockingLevels = function() return stockingLevels end,
    meInterface = meInterface,
    resolvePattern = resolvePattern,
    forgetPattern = function(pattern) resolved[pattern] = nil end,
    printLog = printLog,
    getName = getName
})

-- 主選單：待命或確認中時顯示在模組清單與說明分頁（見 core/runtime.lua 的 getStatus）
autostocker.getStatus = crafting.getStatus
autostocker.stop = crafting.stop

local lastKeyword = searchKey.keyword
local namesReading = false
local namesMissingShown = false
function autostocker.update(data)
    if inView and data ~= nil then
        graphics.context().gpu.setActiveBuffer(0)
    end
    if inView and (lastKeyword ~= searchKey.keyword) then
        displayPatterns(searchKey.keyword)
        lastKeyword = searchKey.keyword
    end
    if monitorOpen and computer.uptime() - lastMonitorDraw >= 2 then
        lastMonitorDraw = computer.uptime()
        pcall(drawMonitor, false)
    end
    pcall(registerRemoteHandler)
    pcall(resumePatternLoad)
    stepPatternLoad() -- 背景讀樣板，每次只做一步
    crafting.update()
    stockingEditor()
    autoSave()
    --中文名稱：樣板清單有變就登記要查的名稱，背景每次讀幾百行；讀完一輪、畫面開著時刷新一次
    pcall(wantNames)
    local okNames, reading = pcall(itemNames.step)
    if not namesMissingShown and itemNames.missing() then
        namesMissingShown = true
        printLog("沒有中文名稱檔（data/item-names.txt），物品顯示英文；到命令列執行 setup dev 會在硬碟夠時下載", gui.accentColor())
    end
    if okNames then
        if reading then namesReading = true
        elseif namesReading then
            namesReading = false
            if inView and initialized and windowRefresh then pcall(windowRefresh, searchKey.keyword) end
        end
    end
end

loadConfig()
load() -- 開機就讀目標量，不必先開畫面

return autostocker