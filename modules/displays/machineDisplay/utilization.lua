-- 機器顯示的忙碌率與「卡住」統計（從 modules/displays/machineDisplay.lua 拆出來；那邊只留畫面與設定）。
-- local utilization = require("modules.displays.machineDisplay.utilization")(config, reportName)
--   utilization.track(serverData)  每次 update 呼叫；取樣、清掉太久沒讀到的、回報給 Main
--   utilization.get(address)       {m1, m10, h1}（0～1）、{e1, e10, eh1}（平均 EU/t）與 stuck；沒有統計時回傳 nil
local computer = require("computer")
local flags = require("core.flags")
local states = require("server.entities.states")
local report = require("lib.utils.report")
local transposers = require("lib.utils.transposers")
local state = require("core.state")

return function(config, reportName)
local utilizationLib = {}

-- 忙碌率：每台每個時段只存一個指數移動平均值（0～1），不存歷史取樣，不存檔。
-- 取樣共用主伺服器原本對機器的讀取（status.active 來自 isMachineActive()，見 get-multiblock-status），
-- 不另外呼叫機器；主伺服器每次只讀幾台、輪流讀（constants.machineReadsPerUpdate）。
-- 忙碌＝運轉中。卡住＝輸入倉／輸入匯流排有東西、機器允許運作卻不運轉，持續 stuckSeconds 秒以上；
-- 要讀得到輸入倉內容，必須在輸入倉旁接轉運器並在設定頁填機器名稱（見 lib/utils/transposers.lua），
-- 沒接的機器 stuck 為 nil（無法判斷）。卡住不算忙碌（本來就不運轉）。
-- 平均 EU/t（機器資訊規格，2026-12-18 定案）：和忙碌率共用同一次取樣、同樣三個時間窗（e1、e10、eh1）。
-- 兩次取樣之間耗的 EU 估成「這次讀到的 EU/t × 兩次取樣之間的 tick 數」，平均 EU/t ＝ 耗的 EU ÷ tick 數；
-- 用和忙碌率一樣、依間隔長短加權的指數移動平均（alpha = 1 - exp(-間隔/時間窗)）累計，tick 數在分子分母約掉，
-- 所以直接平均 EU/t，不另外存總 EU。EU/t 是感測資訊的耗電行（probablyUses，只在運轉、大於 0 時出現），
-- 不運轉時算 0。保存比照忙碌率：不存檔、重開歸零、超過清除統計時間沒讀到就刪。
local periods = {{key = "m1", eu = "e1", seconds = 60}, {key = "m10", eu = "e10", seconds = 600}, {key = "h1", eu = "eh1", seconds = 3600}}
local utilization = {} -- 機器位址 -> {name, ema = {m1, m10, h1, e1, e10, eh1}, lastSampleAt, lastReadAt, lastSeenAt, inputSince, stuck}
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
    local eu = busy and math.max(0, tonumber(status.probablyUses) or 0) or 0
    for _, period in ipairs(periods) do
        local alpha = 1
        if entry.lastSampleAt ~= nil then alpha = 1 - math.exp(-(now - entry.lastSampleAt) / period.seconds) end
        local old = entry.ema[period.key]
        entry.ema[period.key] = (old == nil) and value or old + alpha * (value - old)
        local oldEu = entry.ema[period.eu]
        entry.ema[period.eu] = (oldEu == nil) and eu or oldEu + alpha * (eu - oldEu)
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
                -- 平均 EU/t（整數），子主機也自己算好送到 Main
                e1 = math.floor((entry.ema.e1 or 0) + 0.5),
                e10 = math.floor((entry.ema.e10 or 0) + 0.5),
                eh1 = math.floor((entry.ema.eh1 or 0) + 0.5),
                stuck = entry.stuck
            }
        end
    end
    report.publish(reportName, data)
end

function utilizationLib.track(data)
    if not config.utilization or data == nil or type(data.multiblocks) ~= "table" then return end
    local now = computer.uptime()
    if now - lastPass < 1 then return end
    lastPass = now
    for address, status in pairs(data.multiblocks) do
        -- 別台主機轉來的狀態（Main 上有 source）由那台自己記，會透過回報送到 Main
        if type(status) == "table" and status.source == nil and not status.purification then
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
--status：這台的狀態（有 source 表示子主機的機器）；本機沒有統計時改讀那台子主機回報的忙碌率
--（子主機要啟用機器顯示才會算；回報是整數百分比，這裡換回 0～1）。
local function remoteUtilization(address, status)
    local source = type(status) == "table" and status.source or nil
    if source == nil then return nil end
    local serverData = state.get("serverData")
    local hosts = serverData and serverData.moduleReports
    if type(hosts) ~= "table" then return nil end
    for _, host in ipairs(hosts) do
        if host.name == source and type(host.data) == "table" then
            local reported = host.data[reportName]
            local entry = type(reported) == "table" and reported[address] or nil
            if type(entry) ~= "table" then return nil end
            local function ratio(value) return value and (tonumber(value) or 0) / 100 or nil end
            return {m1 = ratio(entry.m1), m10 = ratio(entry.m10), h1 = ratio(entry.h1), stuck = entry.stuck,
                e1 = tonumber(entry.e1), e10 = tonumber(entry.e10), eh1 = tonumber(entry.eh1)}
        end
    end
    return nil
end

function utilizationLib.get(address, status)
    local entry = utilization[address]
    if entry == nil or entry.lastSampleAt == nil then return remoteUtilization(address, status) end
    return {m1 = entry.ema.m1, m10 = entry.ema.m10, h1 = entry.ema.h1, stuck = entry.stuck,
        e1 = entry.ema.e1, e10 = entry.ema.e10, eh1 = entry.ema.eh1}
end

return utilizationLib
end
