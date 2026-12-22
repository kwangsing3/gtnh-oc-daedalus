--合成計時的批次追蹤（不呼叫元件，只吃兩次輪詢之間的差值）。
--  local tracker = require("modules.tools.autostocker.craftTracker")
--  local job = tracker.new(now, finalKey)        一張單（一台 CPU 從忙碌開始到結束）
--  tracker.poll(job, active, pending, labels, now)
--      active／pending：aeCpu.items 的 {[物品鍵] = 數量}。每個物品鍵：
--        投料 pushed   = pending 減少的量（樣板推出去一次，pending 少一份輸出、active 多一份）
--        交回 returned = pushed - active 的增量（兩次輪詢之間有投有回時也算得到）
--        active 增加得比 pending 減少的多（缺料模式、副產物對不上）時，多的也當投料
--      投料進這個物品的佇列 {數量, 投料時刻}；交回先進先出抵銷，一筆抵完就是一批完成，耗時 = 交回時刻 - 投料時刻。
--      同一物品多批並行只看得到總數，所以同一次輪詢裡投的好幾批會併成一筆；時刻的精度是輪詢間隔。
--      第一次輪詢之前已經在機器裡的量（開始監看前就投了）不知道投料時刻：佇列裡標 unknown，交回時不算進統計。
--  tracker.summary(job, now, limit)  畫面／回報用的各物品統計（在途的排前，再依平均耗時）
--記憶體：每張單最多 maxItems 個物品、每個物品佇列最多 maxQueue 筆（超過時最舊的兩筆合併）；
--只存統計（次數、總和、最長、最後一次），不存每批的歷史。
local tracker = {}

local maxItems = 60
local maxQueue = 32

function tracker.new(now, finalKey, finalLabel)
    return {startedAt = now, lastPoll = nil, finalKey = finalKey, finalLabel = finalLabel,
        active = {}, pending = {}, items = {}, itemCount = 0, precision = 0}
end

local function itemOf(job, key, label, now)
    local item = job.items[key]
    if item == nil then
        if job.itemCount >= maxItems then
            --丟掉一個沒有在途、最久沒動的物品
            local victim, victimAt = nil, math.huge
            for k, it in pairs(job.items) do
                if #it.queue == 0 and it.seenAt < victimAt then victim, victimAt = k, it.seenAt end
            end
            if victim == nil then return nil end
            job.items[victim] = nil
            job.itemCount = job.itemCount - 1
        end
        item = {label = label or key, queue = {}, done = 0, sum = 0, max = 0, last = nil, seenAt = now}
        job.items[key] = item
        job.itemCount = job.itemCount + 1
    end
    if label and item.label == key then item.label = label end
    return item
end

local function enqueue(item, amount, at, unknown)
    local queue = item.queue
    local last = queue[#queue]
    if last and last.at == at and last.unknown == unknown then
        last.n = last.n + amount
        return
    end
    table.insert(queue, {n = amount, at = at, unknown = unknown})
    if #queue > maxQueue then
        local first, second = queue[1], queue[2]
        second.n, second.at, second.unknown = first.n + second.n, first.at, first.unknown or second.unknown
        table.remove(queue, 1)
    end
end

local function consume(item, amount, now)
    local queue = item.queue
    while amount > 0 and #queue > 0 do
        local head = queue[1]
        local used = math.min(head.n, amount)
        head.n = head.n - used
        amount = amount - used
        if head.n <= 0 then
            table.remove(queue, 1)
            if not head.unknown then
                local took = now - head.at
                item.done = item.done + 1
                item.sum = item.sum + took
                if took > item.max then item.max = took end
                item.last = took
            end
        end
    end
end

function tracker.poll(job, active, pending, labels, now)
    labels = labels or {}
    if job.lastPoll == nil then
        for key, n in pairs(active) do
            if n > 0 then
                local item = itemOf(job, key, labels[key], now)
                if item then enqueue(item, n, now, true) end
            end
        end
    else
        local dt = now - job.lastPoll
        if dt > job.precision then job.precision = dt end
        local keys = {}
        for key in pairs(active) do keys[key] = true end
        for key in pairs(pending) do keys[key] = true end
        for key in pairs(job.active) do keys[key] = true end
        for key in pairs(keys) do
            local dA = (active[key] or 0) - (job.active[key] or 0)
            local pushed = math.max(0, (job.pending[key] or 0) - (pending[key] or 0))
            local returned = pushed - dA
            if returned < 0 then
                pushed = pushed - returned
                returned = 0
            end
            if pushed > 0 or returned > 0 then
                local item = itemOf(job, key, labels[key], now)
                if item then
                    item.seenAt = now
                    if pushed > 0 then enqueue(item, pushed, now, false) end
                    if returned > 0 then consume(item, returned, now) end
                end
            end
        end
    end
    job.active, job.pending, job.lastPoll = active, pending, now
end

--{{key, label, final, batches, amount, oldest, done, avg, max, last}, ...}：在途的依等最久排前，其餘依平均耗時
function tracker.summary(job, now, limit)
    local rows = {}
    for key, item in pairs(job.items) do
        local amount, oldest = 0, nil
        for _, entry in ipairs(item.queue) do
            amount = amount + entry.n
            if not entry.unknown and (oldest == nil or entry.at < oldest) then oldest = entry.at end
        end
        if #item.queue > 0 or item.done > 0 then
            table.insert(rows, {
                key = key, label = item.label, final = key == job.finalKey,
                batches = #item.queue, amount = amount, oldest = oldest and (now - oldest) or nil,
                done = item.done, avg = item.done > 0 and item.sum / item.done or nil, max = item.max, last = item.last
            })
        end
    end
    table.sort(rows, function(a, b)
        if (a.batches > 0) ~= (b.batches > 0) then return a.batches > 0 end
        if a.batches > 0 and (a.oldest or 0) ~= (b.oldest or 0) then return (a.oldest or 0) > (b.oldest or 0) end
        if (a.avg or 0) ~= (b.avg or 0) then return (a.avg or 0) > (b.avg or 0) end
        return tostring(a.label) < tostring(b.label)
    end)
    local total = #rows
    if limit and #rows > limit then
        for i = #rows, limit + 1, -1 do rows[i] = nil end
    end
    return rows, total
end

return tracker
