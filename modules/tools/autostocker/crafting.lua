-- 自動補貨的下單邏輯（從 modules/tools/autostocker.lua 拆出來；那邊只留畫面、設定與存檔）：
-- 挑 CPU、查庫存、下單、追蹤完成／逾時取消、回報給 Main、多台主機協調（autostockerLease.lua）。
-- local crafting = require("modules.tools.autostocker.crafting")(shared)
--   shared.config            設定表（enabled、timeoutMinutes、reservedCpus、batchPercent）
--   shared.stockingLevels()  目前的目標量表（讀檔時會換成新的表，所以用函式取）
--   shared.meInterface()     ME 元件或 nil
--   shared.resolvePattern(k) 樣板或 nil；shared.forgetPattern(k) 清掉快取
--   shared.printLog(text, color)、shared.getName(pattern)
--   shared.itemOptions()     每項選項 [物品鍵] = {p 每次下單%, off 停用}
--   shared.listVersion()     清單版本（任何改動 +1）；shared.searchResult() Main 要的樣板搜尋結果或 nil
local computer = require("computer")
local colors = require("lib.graphics.colors")
local gui = require("lib.graphics.gui")
local report = require("lib.utils.report")
local cpuLib = require("lib.utils.cpus")
local lease = require("modules.tools.autostockerLease")

return function(shared)
local crafting = {}
local config = shared.config
local meInterface = shared.meInterface
local resolvePattern = shared.resolvePattern
local printLog = shared.printLog
local getName = shared.getName
--回報用的名稱：中文（使用者定案：補貨主機送出前就換成中文，Main、子主機、平板不需要中文名稱檔）。
--名稱檔還沒讀到時是英文，讀到後下一次回報就換成中文。存檔、紀錄與物品鍵仍是英文。
local function reportName(english)
    if english == nil then return nil end
    if shared.displayName then
        local ok, name = pcall(shared.displayName, english)
        if ok and type(name) == "string" and name ~= "" then return name end
    end
    return english
end
local currentlyCrafting = {}
local lastStored = {} -- [label] = 上次查到的庫存（回報給 Main，讓 Main 的自動補貨看得到這台的補貨清單）
local requestTrackers = {}
local failures = {}
local cpuSummary = nil -- CPU 概況，currentNetwork() 每 10 秒更新（回報在它之前定義，所以先宣告）

-- 最近補貨紀錄（給 Main 的監控牆面板）：[序號] = {time, item, result, amount}，只留最近 historySize 筆。
-- time：os.time()（遊戲世界時間，各主機一致）；item：物品名稱；amount：下單數量；
-- result（存英文、畫面再翻）：done 補完、failed 下單失敗（多半缺料）、canceled 被取消、
-- timeout 逾時已取消、timeoutKept 逾時但沒取消（沒指定 CPU 或找不到 CPU）、lost 追蹤失敗。
-- 用序號當鍵，回報只送新增與刪掉的那幾筆。
local historySize = 30
local history = {}
local historySeq = 0
local function record(pattern, result, amount, why)
    historySeq = historySeq + 1
    history[historySeq] = {
        time = math.floor(os.time()),
        item = getName(pattern) or pattern,
        result = result,
        amount = math.floor(tonumber(amount) or 0),
        why = why and tostring(why):sub(1, 60) or nil -- 失敗原因（AE 給的原文）
    }
    history[historySeq - historySize] = nil
end

-- ME 控制器的電力（AE/t）：每 10 秒讀一次，方法不在或出錯時那一項為 nil。
local powerMethods = {
    injection = "getAvgPowerInjection",
    usage = "getAvgPowerUsage",
    idle = "getIdlePowerUsage",
    stored = "getStoredPower",
    maxStored = "getMaxStoredPower"
}
local power, powerReadAt = {}, -math.huge
local powerLog, powerLogSeq, powerLogAt = {}, 0, -math.huge
local function readPower()
    local now = computer.uptime()
    if now - powerReadAt < 10 then return end
    powerReadAt = now
    local me = meInterface()
    local result = {}
    if me ~= nil then
        for key, method in pairs(powerMethods) do
            if me[method] ~= nil then
                local ok, value = pcall(me[method])
                if ok and tonumber(value) then result[key] = math.floor(tonumber(value) + 0.5) end
            end
        end
    end
    power = result
    -- 近 1 小時的產／耗（監控面板的趨勢圖）：每 60 秒一點、留 60 點，序號當鍵（回報只送變動的幾筆）
    if now - powerLogAt >= 60 and (result.injection or result.usage) then
        powerLogAt = now
        powerLogSeq = powerLogSeq + 1
        powerLog[powerLogSeq] = {p = result.injection, u = result.usage}
        powerLog[powerLogSeq - 60] = nil
    end
end

-- 挑 CPU 交給 AE（使用者定案：AE 設成「仅限玩家」的 CPU 不用）。OC 指定 CPU 名稱下單時，AE 不檢查 CPU 的
-- 允許模式（GTNH AE2 的 CraftingGridCache.submitJob 只在沒指定 CPU 時檢查），也只取第一台同名的；
-- 不指定時 AE 自己挑：空閒、放得下、不是「仅限玩家」的，協處理器多、容量大的優先（prioritizePower）。
-- 所以下單一律不指定 CPU。getCpus() 讀不到允許模式，只用來看還有沒有空閒的 CPU。
-- 回傳 true／false（有沒有空閒的 CPU）與下單前忙碌的 CPU（[索引] = true，認 CPU 用），讀不到 CPU 時回傳 nil。
local function anyFreeCpu()
    local me = meInterface()
    if me == nil then return nil end
    local list, reason = cpuLib.list(me)
    if list == nil then
        printLog("讀取 CPU 失敗："..tostring(reason), colors.red)
        return nil
    end
    local free, busy = false, {}
    for i = 1, #list do
        if type(list[i]) == "table" then
            if list[i].busy then busy[i] = true else free = true end
        end
    end
    return free, busy, list
end

-- 認出 AE 挑了哪台 CPU（使用者定案：逾時要自動取消；只看 CPU 忙／閒，在記憶體計時）：
-- 下單前記下忙碌的 CPU；計畫算完後，「下單前空閒、現在忙碌、沒被其他單認走」的剛好一台就是這張單的。
-- 同時有多台變忙（同一輪下了好幾張、或玩家剛好也下單）時，才用物品比對分（CPU 物件的 finalOutput、
-- pendingItems、activeItems，回傳格式未 dump，用 label＋damage）；還分不出就不猜，逾時只提示手動取消。
-- 認到之後每輪看那台：被看到空閒或名稱／容量／協處理器變了，就是單已結束（不再取消它）。
local function patternParts(pattern)
    local label, damage = string.match(pattern, "^(.*)|(%-?%d+)$")
    return label or pattern, tonumber(damage)
end
local function stackMatches(stack, label, damage)
    if type(stack) ~= "table" or stack.label ~= label then return false end
    return damage == nil or stack.damage == nil or tonumber(stack.damage) == damage
end
local function cpuMakes(entry, pattern)
    if type(entry) ~= "table" or entry.cpu == nil then return false end
    local label, damage = patternParts(pattern)
    for _, method in ipairs({"finalOutput", "pendingItems", "activeItems"}) do
        local okGet, fn = pcall(function() return entry.cpu[method] end)
        if okGet and fn ~= nil then
            local ok, result = pcall(fn)
            if ok and type(result) == "table" then
                if stackMatches(result, label, damage) then return true end
                for _, stack in ipairs(result) do
                    if stackMatches(stack, label, damage) then return true end
                end
            end
        end
    end
    return false
end
-- 重複下單檢查（使用者要求）：有忙碌的 CPU 最後產物（finalOutput）就是這個物品（玩家或別的系統下的），
-- 這一輪不下。只看 finalOutput，不看 pending／active（那是中間產物，會誤擋）。那台 CPU 沒接合成監控器時
-- 讀不到（回 nil, "No crafting monitor"），就照常下單。finalOutput 的回傳格式照原始碼（一般物品表），未 dump。
local function finalOutputOf(entry)
    if type(entry) ~= "table" or entry.cpu == nil then return nil end
    local okGet, fn = pcall(function() return entry.cpu.finalOutput end)
    if not okGet or fn == nil then return nil end
    local ok, stack = pcall(fn)
    if ok and type(stack) == "table" then return stack end
    return nil
end
local function busyMaking(list, pattern)
    local label, damage = patternParts(pattern)
    for i = 1, #(list or {}) do
        local entry = list[i]
        if type(entry) == "table" and entry.busy and stackMatches(finalOutputOf(entry), label, damage) then
            return entry.name ~= nil and entry.name ~= "" and entry.name or ("#" .. i)
        end
    end
    return nil
end
local duplicateLoggedAt = {} -- [物品鍵] = 上次提示的時間

local function cpuFingerprint(entry)
    return tostring(entry.name) .. "|" .. tostring(entry.storage) .. "|" .. tostring(entry.coprocessors)
end
local identifySeconds = 300 -- 下單後這麼久內持續試著認 CPU
local function identifyCpus(list)
    local claimed = {}
    for _, t in ipairs(requestTrackers) do
        if t.cpuIndex then claimed[t.cpuIndex] = true end
    end
    for _, t in ipairs(requestTrackers) do
        if t.cpuIndex == nil and t.busyBefore and computer.uptime() - (t.startTime or 0) < identifySeconds then
            local okComputing, computing = pcall(t.tracker.isComputing)
            if okComputing and not computing then
                local candidates = {}
                for i = 1, #list do
                    local entry = list[i]
                    if type(entry) == "table" and entry.busy and not t.busyBefore[i] and not claimed[i] then
                        table.insert(candidates, i)
                    end
                end
                local found = nil
                if #candidates == 1 then
                    found = candidates[1]
                elseif #candidates > 1 then
                    for _, i in ipairs(candidates) do
                        if cpuMakes(list[i], t.pattern) then
                            if found then found = nil break end
                            found = i
                        end
                    end
                    if found == nil then t.cpuAmbiguous = true end
                end
                if found then
                    t.cpuIndex = found
                    t.cpuFingerprint = cpuFingerprint(list[found])
                    local name = list[found].name
                    if name ~= nil and name ~= "" then t.cpuName = name end
                    claimed[found] = true
                end
            end
        end
    end
    --已認到的：那台被看到空閒，或換了一台（名稱、容量、協處理器不同），單就結束了，不再取消它
    for _, t in ipairs(requestTrackers) do
        if t.cpuIndex and not t.cpuEnded then
            local entry = list[t.cpuIndex]
            if type(entry) ~= "table" or not entry.busy or cpuFingerprint(entry) ~= t.cpuFingerprint then
                t.cpuEnded = true
            end
        end
    end
end
local planSeconds = 60 -- 下單後這麼久內被取消或失敗，當成 AE 排不進去（沒有可用的 CPU 或缺料）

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

-- 取消卡住的單：只取消這台下單時指定名稱的 CPU。
-- 沒有指定 CPU 的單不取消：用物品名稱找 CPU 可能取消到別台主機或玩家手動下的同一物品的單。
local function cancelStuckJob(tracker)
    if tracker.cpuIndex == nil or tracker.cpuEnded then return false end
    local me = meInterface()
    if me == nil then return false end
    local ok, cpus = pcall(me.getCpus)
    if not ok or type(cpus) ~= "table" then return false end
    local entry = cpus[tracker.cpuIndex]
    --同一台（名稱、容量、協處理器沒變）、從認到起一直在忙才取消
    if type(entry) ~= "table" or not entry.busy or entry.cpu == nil then return false end
    if cpuFingerprint(entry) ~= tracker.cpuFingerprint then return false end
    local okCancel, canceled = pcall(entry.cpu.cancel)
    return okCancel and canceled
end

-- 沒有空閒 CPU 時：這一輪剩下的項目不再試（等下一輪），提示最多每 300 秒一次
local cpuBusyRound = false
local cpuBusyLoggedAt = -math.huge
-- 合成追蹤物件（遊戲內 dump 核對過，OC GTNH 的 CraftingStatus）：isDone、isCanceled、isComputing、
-- hasFailed（回傳 是否失敗, 原因字串；沒失敗時原因是 "no link"）。舊版沒有 hasFailed 就當沒失敗。
local function failedReason(tracker)
    local okGet, method = pcall(function() return tracker.hasFailed end)
    if not okGet or method == nil then return nil end
    local ok, failed, why = pcall(method)
    if not ok or not failed then return nil end
    why = tostring(why or "原因不明")
    --只信 OC 自己標的下單失敗（原因是 "request failed (…)"）。OC 1.12.71-GTNH 的 CraftingStatus.save()
    --（世界存檔、區塊卸載時）把還沒做完的單設成 failed = true、原因留預設的 "no link"：單子其實還在 CPU
    --上跑。以前把它當失敗、丟掉追蹤再重下，同一個物品因此佔了好幾台 CPU（使用者回報：鈦錠 5 台）。
    if not why:find("request failed", 1, true) then return nil end
    --OC 的原因（NetworkControl.scala）翻成中文，原文附在後面
    if why:find("missing resources?", 1, true) then
        return "沒有可用的 CPU（都在忙、仅限玩家或放不下）(" .. why .. ")"
    elseif why:find("missing resources", 1, true) then
        return "缺料，AE 算不出合成計畫 (" .. why .. ")"
    end
    return why
end

local function markFailed(pattern, amount, why)
    if not failures[pattern] then
        printLog("F "..tostring(math.floor(amount)).."x "..getName(pattern)..(why and ("："..tostring(why)) or ""), colors.red)
        record(pattern, "failed", amount, why)
    end
    failures[pattern] = true
end

local capLoggedAt = -math.huge
local noCpuUntil = -math.huge -- AE 回「沒有可用的 CPU」後這段時間不下單
local function requestCraft(pattern, amount)
    --同時最多佔用 maxCpus 台（0 = 不限）：追蹤中的單一張佔一台，滿了這一輪剩下的等下一輪
    local cap = math.floor(tonumber(config.maxCpus) or 4)
    if cap > 0 and #requestTrackers >= cap then
        cpuBusyRound = true
        if computer.uptime() - capLoggedAt >= 300 then
            capLoggedAt = computer.uptime()
            printLog("已佔用 " .. cap .. " 台 CPU（設定的上限），其他等做完再下")
        end
        return
    end
    if computer.uptime() < noCpuUntil then
        cpuBusyRound = true
        return
    end
    local free, busyBefore, cpuList = anyFreeCpu()
    if free == nil then return end
    local okDup, makingOn = pcall(busyMaking, cpuList, pattern)
    if okDup and makingOn then
        if computer.uptime() - (duplicateLoggedAt[pattern] or -math.huge) >= 300 then
            duplicateLoggedAt[pattern] = computer.uptime()
            printLog("AE 已經在做 " .. getName(pattern) .. "（CPU " .. tostring(makingOn) .. "），這次不下單")
        end
        return
    end
    if not free then
        cpuBusyRound = true
        if computer.uptime() - cpuBusyLoggedAt >= 300 then
            cpuBusyLoggedAt = computer.uptime()
            printLog("沒有空閒的 CPU 可下單！")
        end
        return
    end
    local entry = resolvePattern(pattern)
    if entry == nil then return end
    -- 不指定 CPU（見上方 anyFreeCpu 的說明）；第二個參數 prioritizePower = true：協處理器多、容量大的優先
    local ok, tracker, requestError = pcall(entry.request, amount, true)
    -- 出錯或回傳 nil（request 正常回傳 nil, 錯誤訊息 時 pcall 仍算成功）：樣板可能被拿掉，下次重新查
    if not ok or tracker == nil then
        shared.forgetPattern(pattern)
        markFailed(pattern, amount, ok and requestError or tracker)
        return
    end
    local okStatus, canceled = pcall(tracker.isCanceled)
    local why = failedReason(tracker)
    if not okStatus or canceled or why then
        markFailed(pattern, amount, why)
        return
    end
    table.insert(requestTrackers, 1, {pattern = pattern, tracker = tracker, startTime = computer.uptime(), amount = amount,
        busyBefore = busyBefore})
    currentlyCrafting[pattern] = amount
    printLog("+ "..tostring(math.floor(amount)).."x "..getName(pattern), colors.green)
    if failures[pattern] then failures[pattern] = false end
end

local hysteresis = 0.05
local filling = {} --[物品鍵] = true：正在分批補到目標量
local itemsPerCycle = 10
-- 下單檢查每 checkInterval 秒一輪（使用者要求：不要每 tick 讀 ME）：
-- 一輪開始時排好清單（只查有設定目標量的項目，不掃整個 ME），每次 update 查 itemsPerCycle 項分攤，
-- 查完就等到下一輪；沒有空閒 CPU 時這一輪剩下的不查。
local checkInterval = 10
local lastRoundAt = -math.huge
local pendingChecks = {}
local function startRound()
    pendingChecks = {}
    cpuBusyRound = false
    for label, level in pairs(shared.stockingLevels()) do
        if type(level) == "number" and level > 0 then
            table.insert(pendingChecks, label)
        end
    end
end
local function doCraftingTasks()
    if cpuBusyRound then pendingChecks = {} return end
    for i = 1, itemsPerCycle do
        if cpuBusyRound then pendingChecks = {} break end
        local label = table.remove(pendingChecks)
        if label == nil then break end
        local stockingLevel = shared.stockingLevels()[label] or 0
        local options = shared.itemOptions()[label] or {}
        if options.off then
            filling[label] = nil -- 停用的項目不補（補貨編輯頁的「啟用：關」）
        elseif stockingLevel > 0 and resolvePattern(label) ~= nil then
            local stocked = storedAmount(label)
            lastStored[label] = stocked
            if stocked ~= nil then
                local ordered = currentlyCrafting[label] or 0
                --低於下限才開始補；開始後分批補到目標量為止（filling），每批最多目標量的 batchPercent %
                --（最少 1 個、不超過缺的量），同一物品上一批還在做就不下新單。
                if stocked < math.ceil(stockingLevel * (1 - hysteresis)) then filling[label] = true end
                if stocked >= stockingLevel then filling[label] = nil end
                if filling[label] and ordered <= 0 then
                    local percent = tonumber(options.p) or tonumber(config.batchPercent) or 2
                    if percent < 1 then percent = 1 elseif percent > 100 then percent = 100 end
                    local batch = math.max(1, math.ceil(stockingLevel * percent / 100))
                    requestCraft(label, math.min(batch, stockingLevel - stocked))
                end
            end
        end
    end
end

local function checkFinishedTasks()
    --每輪讀一次 CPU 清單：認還沒認出的單、看已認到的那台還在不在忙（認不出逾時就不能自動取消）
    local needIdentify = #requestTrackers > 0
    if needIdentify then
        local me = meInterface()
        local list = me and cpuLib.list(me)
        if list then pcall(identifyCpus, list) end
    end
    -- 由後往前，移除項目時才不會跳過下一筆
    for i = #requestTrackers, 1, -1 do
        local tracker = requestTrackers[i]
        if tracker ~= nil then
            local okCanceled, canceled = pcall(tracker.tracker.isCanceled)
            local okDone, done = pcall(tracker.tracker.isDone)
            local why = failedReason(tracker.tracker)
            if why and not done then canceled = true end --計畫失敗：照被取消處理（換 CPU 或記失敗）
            local elapsed = computer.uptime() - (tracker.startTime or computer.uptime())
            local timeoutSeconds = (tonumber(config.timeoutMinutes) or 50) * 60
            if not okCanceled or not okDone then
                printLog("追蹤失敗，移除："..getName(tracker.pattern), colors.red)
                record(tracker.pattern, "lost", tracker.amount)
                currentlyCrafting[tracker.pattern] = 0
                table.remove(requestTrackers, i)
            elseif canceled and elapsed < planSeconds and why and why:find("missing resources?", 1, true) then
                --AE 找不到可用的 CPU（都在忙、仅限玩家或放不下）：不是缺料，不冷卻，紀錄寫「沒CPU」，60 秒內不再下單
                printLog("沒有可用的 CPU："..getName(tracker.pattern), colors.yellow)
                record(tracker.pattern, "nocpu", tracker.amount, why)
                noCpuUntil = computer.uptime() + 60
                currentlyCrafting[tracker.pattern] = 0
                table.remove(requestTrackers, i)
            elseif canceled and elapsed < planSeconds then
                --下單後很快就被取消或失敗：AE 算不出計畫（缺料）。記成下單失敗，下一輪再試。
                printLog("F "..tostring(math.floor(tracker.amount or 0)).."x "..getName(tracker.pattern)..
                    (why and ("："..why) or ""), colors.red)
                record(tracker.pattern, "failed", tracker.amount, why)
                failures[tracker.pattern] = true
                currentlyCrafting[tracker.pattern] = 0
                table.remove(requestTrackers, i)
            elseif canceled then
                printLog("- "..tostring(math.ceil(currentlyCrafting[tracker.pattern])).."x "..getName(tracker.pattern)..
                    (why and ("："..why) or ""), gui.accentColor())
                record(tracker.pattern, why and "failed" or "canceled", tracker.amount, why)
                currentlyCrafting[tracker.pattern] = 0
                table.remove(requestTrackers, i)
            elseif done then
                printLog("R "..tostring(math.ceil(currentlyCrafting[tracker.pattern])).."x "..getName(tracker.pattern), gui.primaryColor())
                record(tracker.pattern, "done", tracker.amount)
                currentlyCrafting[tracker.pattern] = 0
                table.remove(requestTrackers, i)
            elseif timeoutSeconds > 0 and elapsed > timeoutSeconds and not tracker.timedOut then
                if cancelStuckJob(tracker) then
                    printLog("逾時取消 "..getName(tracker.pattern), colors.red)
                    record(tracker.pattern, "timeout", tracker.amount)
                    currentlyCrafting[tracker.pattern] = 0
                    table.remove(requestTrackers, i)
                else
                    -- 認不出是哪台 CPU，或那台已經不是這張單：只提示一次，不猜、不重複取消
                    if tracker.cpuIndex == nil then
                        printLog("逾時，認不出是哪台 CPU，請手動取消 "..getName(tracker.pattern), colors.red)
                    else
                        printLog("逾時但無法取消 "..getName(tracker.pattern), colors.red)
                    end
                    record(tracker.pattern, "timeoutKept", tracker.amount)
                    tracker.timedOut = true
                end
            end
        end
    end
end


-- 回報給 Main：追蹤中的單數、失敗中的項目數（數字沒變就不會送出）
local lastPublish = -math.huge
local lastReport = nil
local function publishReport()
    local now = computer.uptime()
    if now - lastPublish < 1 then return end
    lastPublish = now
    local failed = 0
    for _, value in pairs(failures) do
        if value then failed = failed + 1 end
    end
    local data = {
        enabled = config.enabled and true or false,
        role = lease.role(),
        owner = lease.owner(),
        tracking = #requestTrackers,
        failed = failed,
        power = power,       -- ME 控制器電力（AE/t）：injection 產、usage 耗、idle 待機、stored、maxStored
        powerLog = powerLog, -- 近 1 小時產／耗，[序號] = {p, u}，每 60 秒一點
        history = nil,       -- 最近補貨紀錄（下方換成中文名稱的複本），見上方 record()
        lowPercent = math.floor((1 - hysteresis) * 100 + 0.5), -- 低於目標量這個 % 才開始補
        cpus = cpuSummary    -- {stock 補貨用, free 空閒, reserved 玩家保留, reservedBusy 保留中使用中, other 其他人用}
    }
    local shownHistory = {}
    for seq, entry in pairs(history) do
        shownHistory[seq] = {time = entry.time, item = reportName(entry.item), result = entry.result, amount = entry.amount,
            why = entry.why}
    end
    data.history = shownHistory
    -- 合成中的單：[i] = {i 物品名稱（中文）, cpu CPU 名稱, m 已經過分鐘}
    local crafts = {}
    for _, t in ipairs(requestTrackers) do
        table.insert(crafts, {i = reportName(getName(t.pattern) or t.pattern), cpu = t.cpuName,
            m = math.floor((now - (t.startTime or now)) / 60)})
    end
    data.crafts = crafts
    -- 補貨清單：每項一個頂層鍵 "item:<物品鍵>" = {n 名稱, t 目標量, s 上次查到的庫存, c 製作中}，
    -- 頂層分開才不會讓單則回報超過封包上限（report 依頂層鍵切段）。Main 的自動補貨設定頁讀這些顯示與修改。
    -- p 每次下單%、off 停用（補貨編輯頁的每項選項，沒有就不帶）。
    -- listVersion／listCount：清單版本與項目數，Main 用來確認收到的清單完整（不對就請這台整包重送）。
    local options = shared.itemOptions()
    local count = 0
    for label, level in pairs(shared.stockingLevels()) do
        if type(level) == "number" and level > 0 then
            local o = options[label] or {}
            count = count + 1
            data["item:" .. label] = {n = reportName(getName(label)), t = level, s = lastStored[label],
                c = (currentlyCrafting[label] or 0) > 0 or nil,
                f = failures[label] or nil,   -- 下單失敗（多半缺料），冷卻中
                q = filling[label] or nil,    -- 低於下限、正在分批補（沒在合成就是排隊）
                p = o.p, off = o.off}
        end
    end
    data.listVersion = shared.listVersion()
    data.listCount = count
    data.search = shared.searchResult() -- Main 的選樣板搜尋結果 {q, r = {{k, d}}, n, more, loading}
    lastReport = data
    report.publish("modules.tools.autostocker", data)
end

-- 補貨監控畫面（lib/graphics/stockPanel.lua）用：最近一次回報的內容
function crafting.reportData()
    return lastReport
end

-- 這台所在 ME 網路的 CPU 指紋（每 10 秒重讀一次）；讀不到 CPU 清單時為 nil（這段時間不下單）
local networkId, networkReadAt = nil, -math.huge
local function currentNetwork()
    local now = computer.uptime()
    if now - networkReadAt >= 10 then
        networkReadAt = now
        local list = cpuLib.list(meInterface())
        networkId = list and lease.networkFromCpus(list) or nil
        -- CPU 概況（監控面板）：自動補貨用掉幾台、空閒、玩家保留幾台（其中使用中）
        if list then
            --AE 自己挑 CPU，不知道哪台是補貨用的：補貨用掉幾台＝追蹤中的單數，忙碌的其他台算「其他人用」。
            --「玩家保留」只算設定頁「保留CPU」開頭相符的名稱（AE 的「仅限玩家」讀不到）。
            local reserved = cpuLib.reservedSet(config.reservedCpus)
            local summary = {stock = 0, free = 0, reserved = 0, reservedBusy = 0, other = 0}
            local busy = 0
            for i = 1, #list do
                local entry = list[i]
                if entry.name and reserved[entry.name] then
                    summary.reserved = summary.reserved + 1
                    if entry.busy then summary.reservedBusy = summary.reservedBusy + 1 end
                elseif not entry.busy then
                    summary.free = summary.free + 1
                else
                    busy = busy + 1
                end
            end
            summary.stock = math.min(#requestTrackers, busy)
            summary.other = busy - summary.stock
            cpuSummary = summary
        else
            cpuSummary = nil
        end
    end
    return networkId
end

-- 主選單：待命或確認中時顯示在模組清單與說明分頁（見 core/runtime.lua 的 getStatus）
function crafting.getStatus()
    return lease.status()
end

function crafting.stop()
    lease.stop()
end


-- 每次 update：檢查完成與逾時，輪到時下單（同一個 ME 網路只有負責的那台下單）
function crafting.update()
    pcall(readPower)
    publishReport()
    if meInterface() ~= nil then
        -- 同一個 ME 網路只有一台負責下單；待命時仍追蹤自己先前下的單
        local canOrder = lease.update(currentNetwork())
        -- 每 checkInterval 秒一輪：先檢查完成與逾時（CPU 全忙時更需要檢查卡住的單），再排好要查庫存的清單
        local now = computer.uptime()
        if now - lastRoundAt >= checkInterval then
            lastRoundAt = now
            checkFinishedTasks()
            if canOrder and config.enabled then startRound() else pendingChecks = {} end
        end
        if #pendingChecks > 0 then
            if canOrder and config.enabled then doCraftingTasks() else pendingChecks = {} end
        end
    end
end

return crafting
end
