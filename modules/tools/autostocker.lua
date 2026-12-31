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
local report = require("lib.utils.report")
local hostname = require("lib.utils.hostname")
local itemKey = require("modules.tools.autostocker.itemKey")

local craftablesList = {}
local patternEpoch = 0 -- 樣板清單每改一次 +1（選樣板的型態分類據此重算）
local stockingLevels = {}
local currentConfigWindow = {}
-- initialized：選樣板用的樣板清單是否已讀好（自動補貨本身不需要它）。畫面是否開著看 editor.isOpen()。
-- 都是這個模組自己的 local，不和流體選擇共用。
local initialized = false
local editor -- 補貨編輯頁（modules/tools/autostocker/editor.lua），檔案後面載入
local function inView() return editor ~= nil and editor.isOpen() end
-- enabled：是否自動下單；stuckMinutes：單子的 CPU 剩餘數量這麼多分鐘沒變（卡住）就自動取消（0 = 不取消）；
-- 舊存檔的 timeoutMinutes（固定 50 分鐘逾時）與 reservedCpus（保留 CPU）已不再使用：保留給玩家的 CPU
-- 改在遊戲裡設成「仅限玩家」，AE 挑 CPU 時就不會用它。
-- batchPercent：每次最多下目標量的幾 %（使用者要求，預設 2），不夠的下一輪再補到滿
-- maxCpus：同時最多佔用幾台 CPU（0 = 不限），其他留給玩家
local config = {enabled = true, stuckMinutes = 20, batchPercent = 2, maxCpus = 4}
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

-- 每項的選項（補貨編輯頁）：[物品鍵] = {p 每次下單%（沒有 = 用設定頁的預設）, off = true 停用}，
-- 另存一份，stockingLevels 的格式不變（舊版照樣讀得到）。version：清單版本，任何改動 +1，
-- 回報給 Main（listVersion），Main 看到版本變了就請這台整包重送。
local itemsName = "autostockerItems"
local itemStore = {version = 0, items = {}}
local function loadItems()
    local saved = settings.load(itemsName, nil)
    if type(saved) == "table" then
        itemStore.version = tonumber(saved.version) or 0
        itemStore.items = type(saved.items) == "table" and saved.items or {}
    end
end
local function saveItems()
    itemStore.version = itemStore.version + 1
    settings.save(itemsName, itemStore)
end
local function setItem(key, target, percent, off)
    target = math.max(0, math.floor(tonumber(target) or 0))
    stockingLevels[key] = target > 0 and target or nil
    percent = tonumber(percent)
    if percent ~= nil then percent = math.floor(percent) end
    if percent ~= nil and percent <= 0 then percent = nil end
    if percent ~= nil and percent > 100 then percent = 100 end
    if target > 0 and (percent ~= nil or off) then
        itemStore.items[key] = {p = percent, off = off and true or nil}
    else
        itemStore.items[key] = nil
    end
    saveLevels()
    saveItems()
end
local function deleteItem(key)
    stockingLevels[key] = nil
    itemStore.items[key] = nil
    saveLevels()
    saveItems()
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

-- 紀錄：新的在前，最多 maxLines 筆；補貨編輯頁右側顯示（每 2 秒檢查有沒有新的）
local maxLines = 40
local log = {}

local function printLog(newline, color)
    table.insert(log, 1, {text = tostring(newline), color = color or 0xFFFFFF})
    while #log > maxLines do table.remove(log) end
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
    for key, value in pairs(saved) do
        --舊格式的鍵（沒有內部名稱）不放進清單，開機時 migratePatternCache 會排一次重讀
        if not itemKey.isLegacy(key) then craftablesList[key] = value end -- 值是礦詞清單，舊存檔是 true
    end
    patternEpoch = patternEpoch + 1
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
local statusX = 57 -- 底部狀態列的起點，在「返回」「重新讀取樣板」「補貨監控」「合成計時」四個按鈕右邊

local function drawLoadStatusUnsafe()
    if not inView() or patternLoad == nil then return end
    local context = graphics.context()
    local gpu = context.gpu
    gpu.setActiveBuffer(0)
    gpu.fill(statusX, context.height, context.width - statusX + 1, 1, " ")
    local progress = "準備中"
    if patternLoad.total ~= nil and patternLoad.total > 0 then
        progress = string.format("%d%%（%d / %d）", math.floor(math.min(1, patternLoad.index / patternLoad.total) * 100),
            patternLoad.index, patternLoad.total)
    end
    graphics.text(statusX, 2 * context.height - 1, gui.truncate("樣板讀取中 "..progress.."，可先離開", context.width - statusX), gui.accentColor())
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
    patternEpoch = patternEpoch + 1
    savePatternCache()
    settings.save(progressName, {done = true})
    initialized = next(craftablesList) ~= nil
    patternLoad = nil
    printLog("已讀取 "..tostring(state.total).." 個樣板", gui.primaryColor())
    if editor then editor.patternsChanged() end
end

local function failPatternLoad(message)
    if patternLoad ~= nil then
        pcall(savePatternCache)
        pcall(saveProgress, patternLoad)
    end
    patternLoad = nil
    patternLoadFailed = true
    printLog(message, colors.red)
    if editor then editor.patternsChanged() end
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
            for key, value in pairs(craftablesList) do state.found[key] = value end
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
            local key = itemKey.make(itemStack.label, itemStack.damage, itemStack.name)
            -- 值存礦詞清單（選樣板依型態分類用），讀不到礦詞時是 true
            local ores = true
            if type(itemStack.oreNames) == "table" and itemStack.oreNames[1] ~= nil then
                ores = {}
                for _, ore in ipairs(itemStack.oreNames) do
                    if type(ore) == "string" then table.insert(ores, ore) end
                end
                if ores[1] == nil then ores = true end
            end
            state.found[key] = ores
            if craftablesList[key] == nil or craftablesList[key] == true then
                if craftablesList[key] == nil then state.added = state.added + 1 end
                craftablesList[key] = ores -- 讀到就先加進清單
                patternEpoch = patternEpoch + 1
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
    if inView() and initialized and ((not before) or (state.added > 0 and now - state.lastView >= viewRefreshSeconds)) then
        state.lastView, state.added = now, 0
        editor.patternsChanged()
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
-- 用物品 ID 找樣板（照 AE2FC 等級維持器）：新格式的鍵帶內部名稱，用內部名稱＋damage 查，
-- 同名（英文名稱相同）的不同物品不會再抓錯；查到的每一個都比對內部名稱，名稱過濾查不到時退回用英文名稱查再比對。
-- 舊格式的鍵（還沒轉換）照舊用英文名稱查、取第一個。
local resolved = {} -- 物品鍵 -> {request = 函式, name = 內部名稱} 或 {missingUntil = 時間}
local function findCraftable(me, key)
    local label, damage, name = itemKey.parse(key)
    if label == nil or damage == nil then return nil end
    local filters = {}
    if name ~= nil then table.insert(filters, {name = name, damage = damage}) end
    table.insert(filters, {label = label, damage = damage})
    for _, filter in ipairs(filters) do
        local ok, list = pcall(me.getCraftables, filter)
        if ok and type(list) == "table" then
            for i = 1, math.min(#list, 8) do -- 每個 getStack 1 tick，同名的不會太多
                local itemStack = craftableStack(list[i])
                -- 讀不到內部名稱就查不了庫存，不算找到
                if itemStack ~= nil and itemStack.name ~= nil and (name == nil or itemKey.matches(itemStack, key)) then
                    return list[i], itemStack, #list
                end
            end
        end
    end
    return nil
end
local function resolvePattern(key)
    local entry = resolved[key]
    if entry ~= nil then
        if entry.request ~= nil then return entry end
        if computer.uptime() < entry.missingUntil then return nil end
    end
    local me = meInterface()
    if me == nil then return nil end
    local craftable, itemStack = findCraftable(me, key)
    if craftable ~= nil then
        entry = {request = craftable.request, name = itemStack.name}
        resolved[key] = entry
        return entry
    end
    resolved[key] = {missingUntil = computer.uptime() + 300}
    return nil
end

local function returnToMenu()
    if editor then editor.close() end
    saveLevels()
    renderer.switchWindow("main")
    renderer.clearWindow("autostocker")
    renderer.update()
end

-- 合成計時（modules/tools/autostocker/craftTiming.lua；使用者定案：併入自動補貨，啟用自動補貨就會跑）。
-- 載入或執行出錯都只標在自動補貨上（getProblem），不影響下單。
local craftTiming, craftLoadError = nil, nil
do
    local ok, result = pcall(require, "modules.tools.autostocker.craftTiming")
    if ok then
        craftTiming = result
    else
        if tostring(result):find("interrupted") then error(result, 0) end
        craftLoadError = "合成計時載入失敗：" .. tostring(result)
    end
end
local craftProblem = nil -- 最近一次執行錯誤，getProblem 拿走後清掉
local function updateCraftTiming()
    if craftTiming == nil then return end
    local ok, message = pcall(craftTiming.update)
    if not ok then
        if tostring(message):find("interrupted") then error(message, 0) end
        craftProblem = "合成計時：" .. tostring(message)
    end
end

-- 自動補貨的三頁，底部互相切換：補貨編輯（editor.lua）、補貨監控、合成計時。後兩頁把本機的回報畫成一整頁
-- （lib/graphics/panels.lua，和「開始監控」、多螢幕同一個面板）；每 5 秒檢查，資料有變才整頁畫，沒變只改右上的更新時間。
local panels = require("lib.graphics.panels")
local monitorBuffer = require("lib.graphics.frameBuffer").new() -- 先畫進緩衝區，只貼有變的列
local crafting --下單邏輯，檔案後面載入（modules/tools/autostocker/crafting.lua）
local monitorPages = {
    stock = {name = "補貨監控", module = "modules.tools.autostocker", data = function() return crafting.reportData() end},
    craft = {name = "合成計時", module = "modules.tools.craftTiming", data = function()
        if craftTiming == nil then return {error = craftLoadError} end
        return craftTiming.reportData()
    end}
}
local monitorOpen, monitorSignature = nil, nil -- monitorOpen：開著的那一頁（monitorPages 的項目），沒開時 nil
local interaction = require("lib.utils.interaction")
local monitorTick = {} -- interaction.due 的節流狀態：平常 5 秒（使用者定案），玩家操作中 3 tick
local function drawMonitor(force)
    local shown = monitorOpen
    if shown == nil then return end
    local context = graphics.context()
    local gpu, w, h = context.gpu, context.width, context.height
    local data = shown.data() or {}
    local id = "report|" .. hostname.get() .. "|" .. shown.module
    local okSig, text = pcall(serialization.serialize, data)
    local key = w .. "x" .. h .. id .. (okSig and text or tostring(computer.uptime()))
    local signature = key .. "|" .. panels.clockTick(id)
    if not force and signature == monitorSignature then return end
    if monitorSignature == nil then force = true end
    monitorSignature = signature
    if force then monitorBuffer:invalidate() end
    local ok, message = pcall(panels.render, monitorBuffer, gpu, w, h - 1, id, {[id] = data}, force, key)
    if not ok then
        pcall(gpu.setActiveBuffer, 0)
        gpu.setBackground(0x000000)
        gpu.fill(1, 1, w, h - 1, " ")
        gpu.setForeground(colors.red)
        gpu.set(2, 2, gui.truncate(shown.name .. "：" .. tostring(message), w - 3))
        monitorSignature = nil
        monitorBuffer:invalidate()
    end
end
local function tickMonitor()
    if monitorOpen == nil or not interaction.due(monitorTick, 5) then return end
    pcall(drawMonitor, false)
end
local function leaveMonitor()
    monitorOpen, monitorSignature = nil, nil
    interaction.clearForeground("autostockerMonitor")
    monitorBuffer:free()
    renderer.switchWindow("main")
    pcall(renderer.clearWindow, "autostockerMonitor") -- 第一次開時還沒有這個視窗
    pcall(renderer.clearWindow, "autostocker")
end
local function closeMonitor()
    leaveMonitor()
    editor.open()
end
local function monitorToMenu()
    leaveMonitor()
    saveLevels()
    renderer.update()
end
local openMonitor
openMonitor = function(name)
    editor.close()
    leaveMonitor()
    monitorOpen = monitorPages[name]
    renderer.switchWindow("autostockerMonitor")
    local row = graphics.context().height
    gui.smallButton(1, row, "< < < 返回選單", monitorToMenu, {}, nil, gui.primaryColor())
    gui.smallButton(20, row, "補貨編輯", closeMonitor, {}, nil, gui.primaryColor())
    --目前這一頁用強調色
    gui.smallButton(33, row, "補貨監控", openMonitor, {"stock"}, nil, name == "stock" and gui.accentColor() or gui.primaryColor())
    gui.smallButton(46, row, "合成計時", openMonitor, {"craft"}, nil, name == "craft" and gui.accentColor() or gui.primaryColor())
    renderer.update()
    pcall(drawMonitor, true)
    monitorTick = {}
    interaction.due(monitorTick, 5) -- 剛整頁畫過，從現在起算
    interaction.setForeground("autostockerMonitor", function()
        graphics.context().gpu.setActiveBuffer(0)
        tickMonitor()
    end)
end

local function displayView()
    pcall(renderer.clearWindow, "autostocker") -- 第一次開時還沒有這個視窗
    editor.open()
end

function autostocker.windowButton()
    return {name = "自動補貨", func = displayView}
end

-- 其他主機的自動補貨（補貨編輯頁上方切換主機）：讀各主機回報的補貨清單，改動送回那台主機
-- （經 Main 轉送的 "autostocker_set"，見 modules/tools/autostocker/remote.lua），由那台存檔並自己下單。
-- 以前只有 Main 能看、能改；現在任何一台（含子主機改 Main 或別台子主機）都經 Main 轉送（使用者定案）。
local remote = require("modules.tools.autostocker.remote")
local function serverModule()
    local okRuntime, runtime = pcall(require, "core.runtime")
    return okRuntime and runtime.serverModule() or nil
end

local function remoteHosts()
    local ok, list = pcall(remote.hosts)
    local hosts = {}
    for _, entry in ipairs(ok and type(list) == "table" and list or {}) do
        if not entry.isLocal and entry.name ~= hostname.get() then table.insert(hosts, entry) end
    end
    return hosts
end

local function sendRemote(host, change)
    if type(change) == "table" and change.search ~= nil then return remote.search(host, change) end
    return remote.send(host, change)
end

function autostocker.configure(x, y, _, _, _, page)
    graphics.context().gpu.setActiveBuffer(page)
    local _, ySize = graphics.context().gpu.getBufferSize(page)
    table.insert(currentConfigWindow, gui.bigButton(x+2, y+tonumber(ySize)-4, "儲存設定", function()
        saveConfig()
        if craftTiming then craftTiming.saveConfig() end
    end))
    local attributeChangeList = {
        {name = "自動下單", attribute = "enabled", type = "boolean", defaultValue = true},
        {name = "卡住取消(分)", attribute = "stuckMinutes", type = "number", defaultValue = 20, minValue = 0, maxValue = 600},
        {name = "每次下單(%)", attribute = "batchPercent", type = "number", defaultValue = 2, minValue = 1, maxValue = 100},
        {name = "最多佔用CPU", attribute = "maxCpus", type = "number", defaultValue = 4, minValue = 0, maxValue = 64},
    }
    gui.multiAttributeList(x+3, y+1, page, currentConfigWindow, attributeChangeList, config, nil, nil)
    graphics.context().gpu.setActiveBuffer(page)
    graphics.text(3, 2*(y+6)-1, "卡住：CPU 剩餘數量這麼多分鐘沒變就取消（0 = 不取消）", gui.borderColor())
    graphics.text(3, 2*(y+7)-1, "CPU 由 AE 挑：保留給玩家的在 AE 設成「仅限玩家」（保留CPU 設定已不用）", gui.borderColor())
    graphics.text(3, 2*(y+8)-1, "補貨清單（含其他主機的）在說明分頁的「開啟畫面」修改", gui.borderColor())
    --合成計時的設定（存在 settings/craftTimingConfig）。說明放在前面：設定頁能捲多少只看按鈕的位置
    graphics.text(3, 2*(y+10)-1, "合成計時", gui.accentColor())
    if craftTiming then
        graphics.text(3, 2*(y+11)-1, "每台 CPU 每次讀取等 2 個 tick（約 0.1 秒）；台數多時一輪會變長，精度跟著變差。", gui.borderColor())
        graphics.text(3, 2*(y+12)-1, "CPU 接了合成監控器才分得出成品；缺料模式缺的料會一直顯示在途。", gui.borderColor())
        graphics.text(3, 2*(y+13)-1, "卡單：成品已交完、材料留在 CPU 裡 2 分鐘沒變就取消，材料退回網路；沒接監控器的不處理。", gui.borderColor())
        gui.multiAttributeList(x+3, y+13, page, currentConfigWindow, craftTiming.attributes, craftTiming.config, nil, nil)
    else
        graphics.text(3, 2*(y+11)-1, gui.truncate(tostring(craftLoadError), 80), colors.red)
    end
    graphics.context().gpu.setActiveBuffer(0)
    renderer.update()
    return currentConfigWindow
end

-- 子主機：收 Main 送來的設定，存檔後照常由這台下單（這台的清單是正本）。
--   {label, target[, p, off]}：設定目標量（0 = 刪除）與每項選項；舊版 Main 只送 {label, target}，選項不動
--   {label, delete = true}：刪除；{enabled}：開關自動下單
--   {resend = true}：下次回報整包重送（Main 發現版本或項目數對不上）
--   {clearShortage = 物品鍵}：清掉那一項的缺料紀錄（補貨編輯頁的「清除缺料」）
--   {search = 關鍵字}：在這台的樣板清單搜尋，結果放進回報的 search，給 Main 的選樣板用
local searchResult = nil
local searchLimitBytes = 4200 -- 結果是一個頂層鍵，序列化後要在單段回報上限（6000）以內
local oreTypes = require("modules.tools.autostocker.oreTypes")
local typeIndex, typeIndexPatterns, typeIndexEpoch, typeIndexBuiltAt = nil, -1, -1, -math.huge
local namesEpochRef = function() return 0 end -- 後面換成中文名稱讀完的計數
local function patternTypeIndex()
    -- 背景讀取時清單一直在變：最多每 10 秒重算一次（要排序幾千筆）
    local changed = patternEpoch ~= typeIndexPatterns or namesEpochRef() ~= typeIndexEpoch
    if typeIndex == nil or (changed and (patternLoad == nil or computer.uptime() - typeIndexBuiltAt >= 10)) then
        typeIndex = oreTypes.build(craftablesList, getName, itemNames.display)
        typeIndexPatterns, typeIndexEpoch, typeIndexBuiltAt = patternEpoch, namesEpochRef(), computer.uptime()
    end
    return typeIndex
end
-- 請求 {search = 關鍵字, type, all, page, rows}；回應放進回報的 search：
-- {q, ty, all, pg, rows, n 總數, r = {{k 物品鍵, d 顯示名稱, o 礦詞}}, types = {{id, n}}, ores 有沒有礦詞, cut, loading}
local function searchPatterns(request)
    local keyword = tostring(request.search or "")
    local typeId = type(request.type) == "string" and request.type or oreTypes.ALL
    local showAll = request.all and true or false
    local page = math.max(1, math.floor(tonumber(request.page) or 1))
    local rows = math.max(1, math.min(60, math.floor(tonumber(request.rows) or 30)))
    local result = {q = keyword, ty = typeId, all = showAll, pg = page, rows = rows, r = {}, n = 0}
    if not initialized then
        result.loading = patternLoad and patternLoad.total and string.format("%d / %d", patternLoad.index, patternLoad.total)
            or (patternLoad and "準備中" or "沒有樣板清單，到那台按「重新讀取樣板」")
    end
    local index = patternTypeIndex()
    result.ores = index.hasOres
    local size = 0
    if index.hasOres then
        result.types = {}
        for _, t in ipairs(oreTypes.counts(index, showAll)) do
            table.insert(result.types, {id = t.id, n = t.n})
            size = size + #t.id + 12
        end
    end
    local matches = oreTypes.filter(index, typeId, showAll, keyword, itemNames.matches)
    result.n = #matches
    for i = (page - 1) * rows + 1, math.min(#matches, page * rows) do
        local m = matches[i]
        local ores = m.oreText and gui.truncate(m.oreText, 40) or nil
        size = size + #m.key + #m.name + (ores and #ores or 0) + 20
        if size > searchLimitBytes then result.cut = true break end
        table.insert(result.r, {k = m.key, d = m.name, o = ores})
    end
    return result
end

local remoteHandlerSet = false
local function registerRemoteHandler()
    if remoteHandlerSet then return end
    local server = serverModule()
    if server == nil or server.downlink == nil then return end
    remoteHandlerSet = true
    server.downlink.on("autostocker_set", function(change, from)
        if type(change) ~= "table" then return end
        --誰改的寫進紀錄（舊版 Main 送的沒有 from，寫 Main）
        local who = tostring(change.from or from or "Main")
        if type(change.label) == "string" and (change.delete or tonumber(change.target)) then
            local target = change.delete and 0 or math.max(0, math.floor(tonumber(change.target)))
            if target <= 0 then
                deleteItem(change.label)
                printLog(who .. " 刪除了補貨單：" .. tostring(displayName(change.label)), gui.accentColor())
            else
                local options = itemStore.items[change.label] or {}
                local percent, off = options.p, options.off
                if change.p ~= nil then percent = tonumber(change.p) end
                if change.off ~= nil then off = change.off and true or false end
                setItem(change.label, target, percent, off)
                printLog(who .. " 改了補貨單：" .. tostring(displayName(change.label)) .. " → " .. target, gui.accentColor())
            end
            if editor then editor.redraw() end
            report.soon() --改的那台不用等 10 秒一次的回報才看到結果
        end
        if change.enabled ~= nil then
            config.enabled = change.enabled and true or false
            saveConfig()
            printLog(who .. " " .. (config.enabled and "開啟" or "關閉") .. "了自動下單", gui.accentColor())
            report.soon()
        end
        if change.resend then
            report.resend()
            report.soon()
        end
        if type(change.clearShortage) == "string" then
            pcall(crafting.clearShortage, change.clearShortage, who)
            if editor then editor.redraw() end
            report.soon()
        end
        if change.search ~= nil then
            local ok, result = pcall(searchPatterns, change)
            searchResult = ok and result or {q = tostring(change.search), r = {}, n = 0, loading = "搜尋出錯：" .. tostring(result)}
            --問的那台帶了 reply：立刻單獨回那一頁（經 Main），不等 10 秒一次的回報
            if type(change.reply) == "string" and server.downlink.request then
                pcall(server.downlink.request, change.reply, "autostocker_search_result", {host = hostname.get(), result = searchResult})
            end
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
    getName = getName,
    displayName = function(english) return itemNames.display(english) end,
    itemOptions = function() return itemStore.items end,
    listVersion = function() return itemStore.version end,
    searchResult = function() return searchResult end,
    cpuJobs = function()
        if craftTiming == nil then return nil end
        return craftTiming.cpuJobs()
    end
})

local namesEpoch = 0
namesEpochRef = function() return namesEpoch end
editor = require("modules.tools.autostocker.editor")({
    config = config,
    stockingLevels = function() return stockingLevels end,
    itemOptions = function() return itemStore.items end,
    listVersion = function() return itemStore.version end,
    setItem = setItem,
    deleteItem = deleteItem,
    setEnabled = function(value)
        config.enabled = value and true or false
        saveConfig()
    end,
    reportData = function() return crafting.reportData() end,
    clearShortage = function(key) return crafting.clearShortage(key) end,
    remoteHosts = remoteHosts,
    sendRemote = sendRemote,
    searchResult = function(host) return remote.searchResult(host) end,
    craftablesList = function() return craftablesList end,
    patternTypeIndex = patternTypeIndex,
    patternStatus = function()
        local loading = nil
        if patternLoad ~= nil then
            loading = (patternLoad.total and patternLoad.total > 0)
                and string.format("%d%%（%d / %d）", math.floor(math.min(1, patternLoad.index / patternLoad.total) * 100), patternLoad.index, patternLoad.total)
                or "準備中"
        end
        if not initialized then initialized = loadPatternCache() end
        return {initialized = initialized, loading = loading,
            meMissing = meLib.get("getCraftables") == nil and meMissingLines or nil}
    end,
    startPatternLoad = function() startPatternLoad() end,
    namesEpoch = function() return namesEpoch end,
    getLog = function() return log end,
    getName = getName,
    back = returnToMenu,
    openMonitor = function() openMonitor("stock") end,
    openCraftTiming = function() openMonitor("craft") end,
    drawStatus = function() drawLoadStatus() end
})

-- 舊物品鍵轉換（v1.94，只做一次）：舊的 "英文名稱|damage" 分不出同名的不同物品，開機後在背景每秒轉 2 項：
-- 用英文名稱＋damage 查樣板，取第一個（和舊版下單時抓到的同一個）的內部名稱換成新鍵，目標量、每項選項、
-- 追蹤中的單一起搬（crafting.renameKey），轉完存檔。同名的有好幾個時寫紀錄提醒到編輯頁確認；
-- 查不到樣板的（樣板被拿掉）留著舊鍵，5 分鐘後再試，舊鍵照舊能下單。
local convertNextAt, convertRetry = 0, {}
local function convertLegacyKeys()
    local now = computer.uptime()
    if now < convertNextAt then return end
    convertNextAt = now + 1
    local legacy = {}
    for key in pairs(stockingLevels) do
        if itemKey.isLegacy(key) and now >= (convertRetry[key] or 0) then table.insert(legacy, key) end
    end
    if legacy[1] == nil then convertNextAt = now + 60 return end
    local me = meInterface()
    if me == nil then return end
    local changed = false
    for i = 1, math.min(#legacy, 2) do
        local old = legacy[i]
        local craftable, itemStack, count = findCraftable(me, old)
        if craftable == nil then
            convertRetry[old] = now + 300
        else
            local label, damage = itemKey.parse(old)
            local new = itemKey.make(label, damage, itemStack.name)
            if stockingLevels[new] == nil then stockingLevels[new] = stockingLevels[old] end
            stockingLevels[old] = nil
            if itemStore.items[old] ~= nil and itemStore.items[new] == nil then itemStore.items[new] = itemStore.items[old] end
            itemStore.items[old] = nil
            resolved[old] = nil
            pcall(crafting.renameKey, old, new)
            changed = true
            if (count or 1) > 1 then
                printLog("「" .. tostring(displayName(new)) .. "」有 " .. count .. " 個同名樣板，已選 " .. itemStack.name ..
                    "；不對請在補貨編輯刪掉重選", colors.yellow)
            end
        end
    end
    if changed then
        saveLevels()
        saveItems()
        if editor then pcall(editor.redraw) end
    end
end

-- 樣板清單的存檔有舊格式的鍵：排一次背景重讀（新清單的鍵帶內部名稱），舊鍵 loadPatternCache 已略過
local function migratePatternCache()
    local saved = settings.load(patternCacheName, nil)
    if type(saved) ~= "table" then return end
    for key in pairs(saved) do
        if itemKey.isLegacy(key) then
            settings.save(progressName, {index = 0, total = -1, fromStart = true})
            return
        end
    end
end

-- 主選單：待命或確認中時顯示在模組清單與說明分頁（見 core/runtime.lua 的 getStatus）
-- 合成計時讀不到 ME／CPU 時也顯示在這裡
function autostocker.getStatus()
    local text, detail, color = crafting.getStatus()
    if text ~= nil then return text, detail, color end
    local problem = craftTiming and craftTiming.getReadError()
    if problem then return "讀不到", "合成計時：" .. tostring(problem), colors.red end
    return nil
end
function autostocker.stop()
    if craftTiming then pcall(craftTiming.stop) end
    crafting.stop()
end

-- 合成計時的錯誤標在自動補貨上（core/runtime.lua 每次 update 之後讀），自動補貨照常運作
-- 下單邏輯裡單一項目或單一合成單的錯誤也在這裡標，其他項目照常補
function autostocker.getProblem()
    local stockProblem = crafting.takeProblem()
    if stockProblem then return stockProblem end
    if craftTiming == nil then return craftLoadError end
    if craftProblem ~= nil then
        local problem = craftProblem
        craftProblem = nil
        return problem
    end
    return craftTiming.getProblem()
end

local namesReading = false
local namesMissingShown = false
function autostocker.update(data)
    if inView() and data ~= nil then
        graphics.context().gpu.setActiveBuffer(0)
    end
    tickMonitor() --補貨監控、合成計時每 5 秒刷新（使用者定案）；玩家操作中每 3 tick
    pcall(registerRemoteHandler)
    updateCraftTiming() --每 0.5 秒最多讀一台 CPU；出錯不影響下面的補貨
    local okConvert, convertError = pcall(convertLegacyKeys)
    if not okConvert then
        if tostring(convertError):find("interrupted") then error(convertError, 0) end
        printLog("轉換補貨清單出錯：" .. tostring(convertError), colors.red)
        convertNextAt = computer.uptime() + 60
    end
    pcall(resumePatternLoad)
    stepPatternLoad() -- 背景讀樣板，每次只做一步
    crafting.update()
    autoSave()
    local okTick, tickError = pcall(editor.tick)
    if not okTick and tostring(tickError):find("interrupted") then error(tickError, 0) end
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
            namesEpoch = namesEpoch + 1
            pcall(editor.namesChanged)
        end
    end
end

loadConfig()
load() -- 開機就讀目標量，不必先開畫面
loadItems()
pcall(migratePatternCache)

return autostocker