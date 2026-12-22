--合成計時：AE 合成 CPU 裡每一批（樣板推出去一次）的投料與交回時間點，算出各中間產物每批耗時。
--新介面（interface 2）模組；寫法照 modules/tools/powerControl.lua、docs/development.md「寫模組」。
--
--做法：沒有 CPU 合成事件（network_item_changed 只管 ME 庫存），只能輪詢差值。每 pollSeconds 秒一輪：
--  getCpus() 一次（1 tick），列出忙碌的 CPU（最多 maxCpus 台）；之後每次 update 只讀一台：
--  activeItems、pendingItems 各一次（共 2 tick），新的單另外讀一次 finalOutput（成品）。
--  差值與批次佇列在 modules/tools/craftTiming/tracker.lua；元件呼叫在 lib/components/aeCpu.lua。
--  所以每台 CPU 的精度約 max(pollSeconds, 一輪實際花的時間)；畫面上的「精度」是兩次讀同一台最久隔多久。
--卡單自動清空（autoPurge，預設開）：成品已經交完、材料卻還留在 CPU 裡的單，用同一輪的 activeItems 判斷，見 checkStuck。
--清掉：CPU 變閒、換了一台（名稱／容量／協處理器變了）就結束那張單，摘要放進「最近完成」（最多 6 張），
--  keepMinutes 分後丟掉；佇列與物品數有上限（tracker.lua），不存檔。
--回報 modules.tools.craftTiming（Main 與其他主機的「開始監控」看得到）：
--  {poll, watching, skipped, cost, error, purge, purged, ["cpu:<索引>"] = {n, f, mon, age, prec, rows, more}, recent}
--  purge = 卡單自動清空有沒有開；purged = {{i CPU 索引, n CPU 名稱, t 時刻, e 幾分前, k 退回幾種}}（新的在前）
--  rows = {{l 名稱, p 是成品, b 在途批數, q 在途數量, w 最久在途秒, c 完成批數, a 平均秒, m 最長秒, x 上一批秒}}
--錯誤：元件呼叫的錯誤由 aeCpu 以 nil 回傳；其他錯誤由 runtime 接住，只在主選單標這個模組「錯誤」。
local aeCpu = require("lib.components.aeCpu")
local meLib = require("lib.utils.me")
local tracker = require("modules.tools.craftTiming.tracker")
local itemNames = require("lib.utils.itemNames")
local hostname = require("lib.utils.hostname")

local craftTiming = {interface = 2, interval = 0.5}

local reportName = "modules.tools.craftTiming"
local rowsPerCpu = 10
local maxRecent = 6
local stuckSeconds = 120   --卡單：三個條件連續成立這麼久才取消
local stuckSamples = 3     --而且至少看過這麼多次（輪詢間隔設很長、或主迴圈停過一陣子時不靠兩次讀值就取消）
local maxPurged = 3

local config, saveConfig = {pollSeconds = 5, maxCpus = 8, keepMinutes = 30, autoPurge = true}, function() return false end
local defaults = {pollSeconds = 5, maxCpus = 8, keepMinutes = 30, autoPurge = true}

local jobs = {}        --[CPU 索引] = tracker 的 job（加上 fp、cpuName）
local recent = {}      --最近完成的單：{n, f, d, c, endedAt, top}
local purged = {}      --自動清空過的卡單：{i, n, t, at, k}，最多 maxPurged 筆，不存檔
local purgeError = nil --上次取消失敗的原因（主選單顯示），下次取消成功或那張單結束時清掉
local queue = {}       --這一輪還沒讀的 CPU（aeCpu.list 的項目）
local roundStart = nil
local lastRound = {cost = nil, watching = 0, skipped = 0, error = nil}
local lastReport = nil

local function number(value, low, high, default)
    value = tonumber(value)
    if value == nil then return default end
    return math.max(low, math.min(high, value))
end
local function pollSeconds() return number(config.pollSeconds, 2, 60, defaults.pollSeconds) end
local function maxCpus() return math.floor(number(config.maxCpus, 1, 32, defaults.maxCpus)) end
local function keepSeconds() return number(config.keepMinutes, 1, 1440, defaults.keepMinutes) * 60 end

local function round(value, step)
    if value == nil then return nil end
    step = step or 1
    return math.floor(value / step + 0.5) * step
end

local function display(label)
    local ok, text = pcall(itemNames.display, label)
    return ok and text or label
end

local function finish(index, now)
    local job = jobs[index]
    jobs[index] = nil
    if purgeError and purgeError.index == index then purgeError = nil end
    if job == nil or job.lastPoll == nil then return end
    local rows = tracker.summary(job, now)
    local done, top = 0, {}
    for _, row in ipairs(rows) do
        done = done + row.done
        if row.avg and #top < 3 then table.insert(top, {l = display(row.label), a = round(row.avg), c = row.done}) end
    end
    if done == 0 then return end
    table.insert(recent, 1, {n = job.cpuName, f = job.finalLabel and display(job.finalLabel) or nil,
        d = round(now - job.startedAt), c = done, endedAt = now, top = top})
    while #recent > maxRecent do table.remove(recent) end
end

local function prune(now)
    for i = #recent, 1, -1 do
        if now - recent[i].endedAt > keepSeconds() then table.remove(recent, i) end
    end
end

local function startRound(now)
    local me = meLib.get("getCpus")
    if me == nil then
        for index in pairs(jobs) do finish(index, now) end
        lastRound = {watching = 0, skipped = 0, error = "找不到 ME 控制器（適配器貼 ME 控制器）"}
        return false
    end
    local list, why = aeCpu.list(me)
    if list == nil then
        lastRound = {watching = 0, skipped = 0, error = "讀不到 CPU：" .. tostring(why)}
        return false
    end
    local busy, seen = {}, {}
    for _, entry in ipairs(list) do
        if entry.busy then
            seen[entry.index] = true
            table.insert(busy, entry)
        end
    end
    for index in pairs(jobs) do
        if not seen[index] then finish(index, now) end
    end
    queue = {}
    local skipped = 0
    for i, entry in ipairs(busy) do
        if i <= maxCpus() then table.insert(queue, entry) else skipped = skipped + 1 end
    end
    --超過上限的那幾台不追蹤（上限讓一輪的 tick 不會跟著 CPU 數一直變長）
    for i = maxCpus() + 1, #busy do
        if jobs[busy[i].index] then finish(busy[i].index, now) end
    end
    roundStart = now
    lastRound.watching, lastRound.skipped, lastRound.error = #queue, skipped, nil
    return true
end

local function signature(counts)
    local parts = {}
    for key, n in pairs(counts) do
        if n > 0 then table.insert(parts, key .. "=" .. tostring(n)) end
    end
    table.sort(parts)
    return table.concat(parts, ";"), #parts
end

--卡單：成品交完了（AE2 的 completeJob 因為還有沒推完的樣板而不結束），材料留在 CPU 裡、CPU 一直忙碌。
--三項同時成立、連續 stuckSeconds 秒才取消：
--  1. finalOutput 明確回「沒有目標成品」（aeCpu.noOutput），而且 storedItems 有東西。
--     沒接合成監控器（aeCpu.noMonitor）或其他讀取錯誤都無法判斷，不取消
--  2. activeItems 為空（沒有在機器裡的）
--  3. storedItems 的種類與數量完全沒變
--成本：activeItems 用這一輪已經讀到的；為空時才多讀 finalOutput（1 tick），沒有目標成品時才再讀 storedItems（1 tick）。
--finalOutput 在取消前一刻再讀一次：這段時間有人把新的單併進這台（mergeJob）就不取消。
local function checkStuck(entry, job, active, now)
    if not config.autoPurge or next(active) ~= nil then job.stuck = nil return end
    local finalKey, why = aeCpu.finalOutput(entry)
    if why == aeCpu.noMonitor then job.monitor = false elseif finalKey or why == aeCpu.noOutput then job.monitor = true end
    if finalKey or why ~= aeCpu.noOutput then job.stuck = nil return end
    local stored = aeCpu.items(entry, "stored")
    if stored == nil then job.stuck = nil return end
    local sig, kinds = signature(stored)
    if kinds == 0 then job.stuck = nil return end
    local stuck = job.stuck
    if stuck == nil or stuck.sig ~= sig then
        job.stuck = {sig = sig, since = now, samples = 1}
        return
    end
    stuck.samples = stuck.samples + 1
    if now - stuck.since < stuckSeconds or stuck.samples < stuckSamples then return end
    job.stuck = nil --不管成不成功都重新計時，失敗時不會每輪重試
    finalKey, why = aeCpu.finalOutput(entry)
    if finalKey or why ~= aeCpu.noOutput then return end
    local canceled, reason = aeCpu.cancel(entry)
    if canceled then
        local okClock, clock = pcall(os.date, "%H:%M:%S")
        table.insert(purged, 1, {i = entry.index, n = entry.name, t = okClock and clock or nil, at = now, k = kinds})
        while #purged > maxPurged do table.remove(purged) end
        purgeError = nil
    elseif canceled == nil then
        purgeError = {index = entry.index, text = "卡單清空失敗（CPU #" .. tostring(entry.index) .. "）：" .. tostring(reason)}
    end
end

local function pollOne(entry, now)
    local index = entry.index
    local fp = aeCpu.fingerprint(entry)
    local job = jobs[index]
    if job and job.fp ~= fp then
        finish(index, now)
        job = nil
    end
    if job == nil then
        local finalKey, finalLabel = aeCpu.finalOutput(entry)
        job = tracker.new(now, finalKey, finalKey and finalLabel or nil) --讀不到時第二個值是原因，不是名稱
        job.fp, job.cpuName, job.monitor = fp, entry.name, finalKey ~= nil or finalLabel ~= aeCpu.noMonitor
        jobs[index] = job
    end
    local active, labels = aeCpu.items(entry, "active")
    if active == nil then return end
    local pending, pendingLabels = aeCpu.items(entry, "pending")
    if pending == nil then return end
    for key, label in pairs(pendingLabels) do
        if labels[key] == nil then labels[key] = label end
    end
    --兩份都空：單子剛做完或被取消（getCpus 還說忙碌）。pending 沿用上一次，只算交回、不把剩下的
    --pending 當成投料（取消時會變成一大批假的投料）；下一輪 getCpus 看到變閒就結束這張單。
    if next(active) == nil and next(pending) == nil then
        pending = {}
        for key, n in pairs(job.pending) do pending[key] = n end
    end
    tracker.poll(job, active, pending, labels, now)
    local wanted = {}
    for _, label in pairs(labels) do table.insert(wanted, label) end
    pcall(itemNames.want, wanted)
    checkStuck(entry, job, active, now)
end

local function buildReport(now)
    local data = {
        poll = round(pollSeconds()), watching = lastRound.watching or 0, skipped = lastRound.skipped or 0,
        cost = lastRound.cost and round(lastRound.cost * 1000) or nil, error = lastRound.error,
        purge = config.autoPurge and true or false
    }
    for index, job in pairs(jobs) do
        local rows, total = tracker.summary(job, now, rowsPerCpu)
        local list = {}
        for _, row in ipairs(rows) do
            table.insert(list, {l = display(row.label), p = row.final or nil, b = row.batches, q = round(row.amount),
                w = row.oldest and round(row.oldest, 5) or nil, c = row.done, a = round(row.avg), m = row.done > 0 and round(row.max) or nil,
                x = round(row.last)})
        end
        data["cpu:" .. index] = {n = job.cpuName, f = job.finalLabel and display(job.finalLabel) or nil, mon = job.monitor,
            age = round(now - job.startedAt, 10), prec = round(job.precision), rows = list,
            more = total > #list and (total - #list) or nil}
    end
    local list = {}
    for _, entry in ipairs(recent) do
        table.insert(list, {n = entry.n, f = entry.f, d = entry.d, c = entry.c, e = round((now - entry.endedAt) / 60), top = entry.top})
    end
    data.recent = list
    list = {}
    for _, entry in ipairs(purged) do
        table.insert(list, {i = entry.i, n = entry.n, t = entry.t, k = entry.k, e = round((now - entry.at) / 60)})
    end
    data.purged = list
    return data
end

function craftTiming.init(ctx)
    config, saveConfig = ctx:config("craftTimingConfig", defaults)
end

function craftTiming.update(ctx, now)
    if #queue > 0 then
        pollOne(table.remove(queue, 1), now)
        if #queue == 0 and roundStart then
            lastRound.cost = now - roundStart
            prune(now)
            lastReport = buildReport(now)
            ctx:publish(lastReport)
        end
        return
    end
    if ctx:throttle("round", pollSeconds()) then
        --沒有忙碌的 CPU（或讀不到 ME）時這一輪沒有要讀的，直接回報
        if not startRound(now) or #queue == 0 then
            lastRound.cost = nil
            prune(now)
            lastReport = buildReport(now)
            ctx:publish(lastReport)
        end
    end
    if ctx:throttle("names", 1) then pcall(itemNames.step) end
end

function craftTiming.stop()
    jobs, recent, queue, lastReport, roundStart = {}, {}, {}, nil, nil
    lastRound = {watching = 0, skipped = 0}
    purged, purgeError = {}, nil
end

--主選單：取消卡單失敗時標在這個模組上，不中斷其他模組
function craftTiming.getProblem()
    return purgeError and purgeError.text or nil
end

function craftTiming.getStatus()
    if lastRound.error then return "讀不到", lastRound.error, 0xFF5A5A end
    if lastReport == nil then return nil end
    return "監看 " .. tostring(lastRound.watching or 0) .. " 台", "正在合成的 CPU 有幾台在追蹤每批耗時（上限見設定）"
end

--畫面：「合成計時」面板（lib/graphics/craftPanel.lua），用本機最近一次的回報
local function panelId()
    return "report|" .. hostname.get() .. "|" .. reportName
end

local function openPanel(onExit)
    local renderer = require("lib.graphics.renderer")
    local panelMonitor = require("lib.graphics.panelMonitor")
    local id = panelId()
    local ok, message = pcall(panelMonitor.open, id, function(keys)
        local result = {}
        for _, key in ipairs(keys or {id}) do result[key] = lastReport end
        return result
    end, function()
        if onExit then onExit() else renderer.update() end
    end, nil)
    if not ok then
        if tostring(message):find("interrupted") then error(message, 0) end
        pcall(renderer.switchWindow, "main")
        error(message, 0)
    end
end

function craftTiming.windowButton()
    return {name = "合成計時", func = function() openPanel(nil) end}
end

local currentConfigWindow = {}
function craftTiming.configure(x, y, gui, graphics, renderer, page)
    graphics.context().gpu.setActiveBuffer(page)
    local _, ySize = graphics.context().gpu.getBufferSize(page)
    local attributeChangeList = {
        {name = "輪詢間隔(秒)", attribute = "pollSeconds", type = "number", defaultValue = defaults.pollSeconds, minValue = 2, maxValue = 60},
        {name = "最多追蹤CPU", attribute = "maxCpus", type = "number", defaultValue = defaults.maxCpus, minValue = 1, maxValue = 32},
        {name = "保留完成(分)", attribute = "keepMinutes", type = "number", defaultValue = defaults.keepMinutes, minValue = 1, maxValue = 1440},
        {name = "卡單自動清空", attribute = "autoPurge", type = "boolean", defaultValue = defaults.autoPurge}
    }
    gui.multiAttributeList(x + 3, y + 1, page, currentConfigWindow, attributeChangeList, config)
    graphics.context().gpu.setActiveBuffer(page)
    graphics.text(3, 2 * (y + 6) - 1, "每台 CPU 每次讀取等 2 個 tick（約 0.1 秒）；台數多時一輪會變長，精度跟著變差。", gui.borderColor())
    graphics.text(3, 2 * (y + 7) - 1, "CPU 接了合成監控器才分得出成品；缺料模式缺的料會一直顯示在途。", gui.borderColor())
    graphics.text(3, 2 * (y + 8) - 1, "卡單：成品已交完、材料留在 CPU 裡 2 分鐘沒變就取消，材料退回網路；沒接監控器的不處理。", gui.borderColor())
    table.insert(currentConfigWindow, gui.bigButton(x + 2, y + tonumber(ySize) - 4, "儲存設定", function() saveConfig() end))
    renderer.update()
    return currentConfigWindow
end

return craftTiming
