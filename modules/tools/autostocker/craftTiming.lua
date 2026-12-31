--合成計時：AE 合成 CPU 裡每一批（樣板推出去一次）的投料與交回時間點，算出各中間產物每批耗時。
--自動補貨的一部分（使用者定案：不再是獨立模組），啟用自動補貨就會跑：modules/tools/autostocker.lua 的 update
--呼叫 craftTiming.update()，包在 pcall 裡，出錯只標在自動補貨上，不影響下單。
--設定沿用獨立模組時的存檔 settings/craftTimingConfig。
--
--做法：沒有 CPU 合成事件（network_item_changed 只管 ME 庫存），只能輪詢差值。每 pollSeconds 秒一輪：
--  getCpus() 一次（1 tick），列出忙碌的 CPU（最多 maxCpus 台）；之後每次 update 只讀一台：
--  activeItems、pendingItems 各一次（共 2 tick），新的單另外讀一次 finalOutput（成品）。
--  差值與批次佇列在 modules/tools/autostocker/craftTracker.lua；元件呼叫在 lib/components/aeCpu.lua。
--  所以每台 CPU 的精度約 max(pollSeconds, 一輪實際花的時間)；畫面上的「精度」是兩次讀同一台最久隔多久。
--卡單自動清空（autoPurge，預設開）：成品已經交完、材料卻還留在 CPU 裡的單，用同一輪的 activeItems 判斷，見 checkStuck。
--清掉：CPU 變閒、換了一台（名稱／容量／協處理器變了）就結束那張單，摘要放進「最近完成」（最多 6 張），
--  keepMinutes 分後丟掉；佇列與物品數有上限（craftTracker.lua），不存檔。
--回報 modules.tools.craftTiming（Main 與其他主機的「開始監控」看得到）。代號沿用獨立模組時的，舊版 Main、已存的
--面板選擇照樣能用；不併進自動補貨的回報，否則那個面板每 5 秒都會因為這裡的數字變了而整頁重畫：
--  {poll, watching, skipped, cost, error, purge, purged, ["cpu:<索引>"] = {n, f, mon, age, prec, rows, more}, recent}
--  purge = 卡單自動清空有沒有開；purged = {{i CPU 索引, n CPU 名稱, t 時刻, e 幾分前, k 退回幾種}}（新的在前）
--  rows = {{l 名稱, p 是成品, b 在途批數, q 在途數量, w 最久在途秒, c 完成批數, a 平均秒, m 最長秒, x 上一批秒}}
--錯誤：元件呼叫的錯誤由 aeCpu 以 nil 回傳；其他錯誤由自動補貨接住，只在主選單標自動補貨「錯誤」。
local computer = require("computer")
local settings = require("core.settings")
local report = require("lib.utils.report")
local aeCpu = require("lib.components.aeCpu")
local meLib = require("lib.utils.me")
local tracker = require("modules.tools.autostocker.craftTracker")
local itemNames = require("lib.utils.itemNames")

local craftTiming = {}

local reportName = "modules.tools.craftTiming"
local configName = "craftTimingConfig"
local stepSeconds = 0.5    --每次 update 最多讀一台 CPU，至少隔這麼久
local rowsPerCpu = 10
local maxRecent = 6
local stuckSeconds = 120   --卡單：三個條件連續成立這麼久才取消
local stuckSamples = 3     --而且至少看過這麼多次（輪詢間隔設很長、或主迴圈停過一陣子時不靠兩次讀值就取消）
local maxPurged = 3

local defaults = {pollSeconds = 5, maxCpus = 8, keepMinutes = 30, autoPurge = true}
local config = settings.load(configName, nil)
if type(config) ~= "table" then config = {} end
for key, value in pairs(defaults) do
    if config[key] == nil then config[key] = value end
end

local jobs = {}        --[CPU 索引] = tracker 的 job（加上 fp、cpuName）
local recent = {}      --最近完成的單：{n, f, d, c, endedAt, top}
local purged = {}      --自動清空過的卡單：{i, n, t, at, k}，最多 maxPurged 筆，不存檔
local purgeError = nil --上次取消失敗的原因（主選單顯示），下次取消成功或那張單結束時清掉
local queue = {}       --這一輪還沒讀的 CPU（aeCpu.list 的項目）
local roundStart = nil
local lastRound = {cost = nil, watching = 0, skipped = 0, error = nil}
local lastReport = nil
local lastStepAt, lastRoundAt = -math.huge, -math.huge
local roundsFinished = 0 --跑完幾輪；第一輪就看到在忙的 CPU 是開機前開始的，真正開始時間不知道（cpuJobs 的 early）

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
        job.early = roundsFinished == 0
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
        cost = lastRound.cost and round(lastRound.cost * 1000, 100) or nil, error = lastRound.error,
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

--中文名稱由自動補貨的 update 讀（itemNames.step），這裡只登記要查的名稱
function craftTiming.update()
    local now = computer.uptime()
    if now - lastStepAt < stepSeconds then return end
    lastStepAt = now
    if #queue > 0 then
        pollOne(table.remove(queue, 1), now)
        if #queue == 0 and roundStart then
            lastRound.cost = now - roundStart
            roundsFinished = roundsFinished + 1
            prune(now)
            lastReport = buildReport(now)
            report.publish(reportName, lastReport)
        end
        return
    end
    if now - lastRoundAt >= pollSeconds() then
        lastRoundAt = now
        --沒有忙碌的 CPU（或讀不到 ME）時這一輪沒有要讀的，直接回報
        if not startRound(now) or #queue == 0 then
            lastRound.cost = nil
            roundsFinished = roundsFinished + 1
            prune(now)
            lastReport = buildReport(now)
            report.publish(reportName, lastReport)
        end
    end
end

function craftTiming.stop()
    jobs, recent, queue, lastReport, roundStart = {}, {}, {}, nil, nil
    lastRound = {watching = 0, skipped = 0}
    purged, purgeError = {}, nil
    lastStepAt, lastRoundAt = -math.huge, -math.huge
end

--主選單：取消卡單失敗的原因（標在自動補貨上），沒有時 nil
function craftTiming.getProblem()
    return purgeError and purgeError.text or nil
end

--讀不到 ME 或 CPU 的原因，沒有時 nil
function craftTiming.getReadError()
    return lastRound.error
end

--補貨監控右欄「合成 CPU」用（使用者定案 2027-01-01：時間用 Daedalus 自己的計時，不用 ME 的）：
--追蹤中的每台忙碌 CPU {index, name CPU 名稱, final 成品（中文，讀不到時 nil）, startedAt 看到它開始忙的
--computer.uptime(), early 開機後第一輪就在忙（真正開始得更早）}；第二個回傳值是超過「最多追蹤CPU」沒追蹤的台數
function craftTiming.cpuJobs()
    local list = {}
    for index, job in pairs(jobs) do
        table.insert(list, {index = index, name = job.cpuName, final = job.finalLabel and display(job.finalLabel) or nil,
            startedAt = job.startedAt, early = job.early or nil})
    end
    return list, lastRound.skipped or 0
end

--給畫面：本機最近一次的回報（還沒跑完第一輪時 nil）
function craftTiming.reportData()
    return lastReport
end

--設定（自動補貨設定頁的「合成計時」那一段）
craftTiming.attributes = {
    {name = "輪詢間隔(秒)", attribute = "pollSeconds", type = "number", defaultValue = defaults.pollSeconds, minValue = 2, maxValue = 60},
    {name = "最多追蹤CPU", attribute = "maxCpus", type = "number", defaultValue = defaults.maxCpus, minValue = 1, maxValue = 32},
    {name = "保留完成(分)", attribute = "keepMinutes", type = "number", defaultValue = defaults.keepMinutes, minValue = 1, maxValue = 1440},
    {name = "卡單自動清空", attribute = "autoPurge", type = "boolean", defaultValue = defaults.autoPurge}
}
craftTiming.config = config
function craftTiming.saveConfig()
    return settings.save(configName, config)
end

return craftTiming
