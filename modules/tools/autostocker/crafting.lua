-- 自動補貨的下單邏輯（從 modules/tools/autostocker.lua 拆出來；那邊只留畫面、設定與存檔）：
-- 挑 CPU、查庫存、下單、追蹤完成／逾時取消、回報給 Main、多台主機協調（autostockerLease.lua）。
-- local crafting = require("modules.tools.autostocker.crafting")(shared)
--   shared.config            設定表（enabled、stuckMinutes、batchPercent、maxCpus）
--   shared.stockingLevels()  目前的目標量表（讀檔時會換成新的表，所以用函式取）
--   shared.meInterface()     ME 元件或 nil
--   shared.resolvePattern(k) 樣板或 nil；shared.forgetPattern(k) 清掉快取
--   shared.printLog(text, color)、shared.getName(pattern)
--   shared.itemOptions()     每項選項 [物品鍵] = {p 每次下單%, off 停用}
--   shared.listVersion()     清單版本（任何改動 +1）；shared.searchResult() Main 要的樣板搜尋結果或 nil
local computer = require("computer")
local settings = require("core.settings")
local colors = require("lib.graphics.colors")
local gui = require("lib.graphics.gui")
local report = require("lib.utils.report")
local cpuLib = require("lib.utils.cpus")
local aeCpu = require("lib.components.aeCpu")
local itemKey = require("modules.tools.autostocker.itemKey")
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
-- 缺料紀錄（使用者要求 2027-01-01：缺料的單要留在監控畫面，事後找得到）：[物品鍵] = {since 首次缺料, last 最後一次,
-- n 試了幾次, amount 上次下單量, why AE 原文}（時間是 os.time()）。存 settings/autostockerShortages，重開機後還在。
-- 之後一次下單真的送上 CPU、庫存到目標、項目刪掉或停用、在補貨編輯頁按「清除缺料」才清掉（見 clearShortage）。
local shortages = {}
local cpuSummary = nil -- CPU 概況，currentNetwork() 每 10 秒更新（回報在它之前定義，所以先宣告）

-- 執行錯誤：一張單、一個項目出錯不能讓整輪停下來。記在 problem，autostocker.getProblem() 拿去標在主選單。
local problem = nil
local function guard(what, fn, ...)
    local ok, message = pcall(fn, ...)
    if ok then return true end
    if tostring(message):find("interrupted") then error(message, 0) end
    problem = what .. "：" .. tostring(message)
    return false
end

-- 最近補貨紀錄（給 Main 的監控牆面板）：[序號] = {time, item, result, amount}，只留最近 historySize 筆。
-- time：os.time()（遊戲世界時間，各主機一致）；item：物品名稱；amount：下單數量；
-- result（存英文、畫面再翻）：done 補完、failed 下單失敗（多半缺料）、canceled 被取消、
-- timeout 逾時已取消、timeoutKept 逾時但沒取消（沒指定 CPU 或找不到 CPU）、lost 追蹤失敗、
-- ended 已結束（AE 沒回報完成或取消，從 CPU 看出單子已經不在，分不出是做完還是取消）。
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

-- 缺料紀錄的讀寫（變動後最多每 5 秒存一次，stop 時一定存）
local shortageFile = "autostockerShortages"
do
    local ok, saved = pcall(settings.load, shortageFile, {})
    if ok and type(saved) == "table" then
        for key, entry in pairs(saved) do
            if type(key) == "string" and type(entry) == "table" then shortages[key] = entry end
        end
    end
end
local shortageDirty, shortageSavedAt = false, -math.huge
local function saveShortages(force)
    if not shortageDirty then return end
    local now = computer.uptime()
    if not force and now - shortageSavedAt < 5 then return end
    shortageSavedAt = now
    if settings.save(shortageFile, shortages) ~= false then shortageDirty = false end
end
-- 記一次缺料。第一次與原因變了才寫紀錄（最近補貨只記一筆，重試不洗版）；why 是給人看的文字，raw 是 AE 原文
local function noteShortage(pattern, amount, why, raw)
    local now = math.floor(os.time())
    local text = raw or why
    text = text and tostring(text):sub(1, 60) or nil
    amount = math.floor(tonumber(amount) or 0)
    local entry = shortages[pattern]
    if entry == nil then
        shortages[pattern] = {since = now, last = now, n = 1, amount = amount, why = text}
        printLog("F " .. tostring(amount) .. "x " .. tostring(getName(pattern)) .. (why and ("：" .. tostring(why)) or ""), colors.red)
        record(pattern, "failed", amount, why)
    else
        entry.last = now
        entry.n = math.floor(tonumber(entry.n) or 0) + 1
        entry.amount = amount
        if text ~= entry.why then
            entry.why = text
            record(pattern, "failed", amount, why)
        end
    end
    shortageDirty = true
end
-- 清掉缺料紀錄；reason 有值時寫一行紀錄。回傳有沒有清掉
local function clearShortage(pattern, reason)
    if shortages[pattern] == nil then return false end
    shortages[pattern] = nil
    shortageDirty = true
    if reason then printLog("缺料解除：" .. tostring(getName(pattern) or pattern) .. "（" .. reason .. "）", colors.green) end
    return true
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
-- 不指定時 AE 自己挑：空閒、放得下、不是「仅限玩家」的；prioritizePower = false 時協處理器少、容量小的優先。
-- 所以下單一律不指定 CPU，也不逐台試；保留給玩家的 CPU 請在遊戲裡設成「仅限玩家」。getCpus() 讀不到允許模式，只用來看還有沒有空閒的 CPU。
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
-- 物品比對一律經 itemKey.matches：新格式的鍵比內部名稱＋damage，舊鍵比名稱＋damage
local function cpuCall(entry, method)
    if type(entry) ~= "table" or entry.cpu == nil then return nil end
    local okGet, fn = pcall(function() return entry.cpu[method] end)
    if not okGet or fn == nil then return nil end
    local ok, result, why = pcall(fn)
    if ok and type(result) == "table" then return result end
    return nil, ok and why or result
end
local function listHas(result, pattern)
    if type(result) ~= "table" then return false end
    if itemKey.matches(result, pattern) then return true end
    for _, stack in ipairs(result) do
        if itemKey.matches(stack, pattern) then return true end
    end
    return false
end
local function cpuMakes(entry, pattern)
    for _, method in ipairs({"finalOutput", "pendingItems", "activeItems"}) do
        if listHas(cpuCall(entry, method), pattern) then return true end
    end
    return false
end
-- 重複下單檢查（照 AE2FC 等級維持器：同一物品已經在任何 CPU 上合成就不下；玩家手動下的也算）。
-- 每次下單前都掃一遍 getCpus()，不靠這台記憶體裡的追蹤，所以世界存檔、OC 重開機後也不會重複下單。
-- 先看最後產物（finalOutput）；那台 CPU 沒接合成監控器讀不到（nil, "No crafting monitor"）時，退回看
-- 等著做／正在做的物品（pendingItems、activeItems）有沒有它：那裡也有中間產物，別的單用到這個物品當材料時
-- 會等那張做完才補，寧可晚補也不重複佔 CPU。回傳格式照原始碼（物品表），未 dump。
-- 接了監控器、明確回「沒有目標成品」（aeCpu.noOutput）的那台，成品已經交完，不算在做。
-- 讀到的內容記在 entry 上（getCpus() 每次都是新的表），同一份清單問很多項目時每台只讀一次。
-- cpuMaking 回傳 true／false，讀不到時 nil；busyMaking 回傳 CPU 名稱（沒有時 nil）、有沒有讀不到的 CPU。
local function cpuMaking(entry, pattern)
    if not entry.finalRead then
        entry.finalRead = true
        entry.final, entry.finalWhy = cpuCall(entry, "finalOutput")
    end
    if entry.final ~= nil then return itemKey.matches(entry.final, pattern) end
    if entry.finalWhy == aeCpu.noOutput then return false end
    if not entry.listsRead then
        entry.listsRead = true
        entry.pendingList = cpuCall(entry, "pendingItems")
        entry.activeList = cpuCall(entry, "activeItems")
    end
    if listHas(entry.pendingList, pattern) or listHas(entry.activeList, pattern) then return true end
    if entry.pendingList == nil or entry.activeList == nil then return nil end
    return false
end
local function busyMaking(list, pattern)
    local unknown = false
    for i = 1, #(list or {}) do
        local entry = list[i]
        if type(entry) == "table" and entry.busy then
            local making = cpuMaking(entry, pattern)
            if making then
                return entry.name ~= nil and entry.name ~= "" and entry.name or ("#" .. i), unknown
            end
            if making == nil then unknown = true end
        end
    end
    return nil, unknown
end

-- 進度（判斷卡住用）：CPU 裡等著做、正在做、存著的物品總數；三個都讀不到回傳 nil。
-- 數字有變就是有進度（做好一步、材料送回 CPU 都會變）。回傳格式未 dump：有 size 加 size，沒有就算筆數。
local function cpuProgress(entry)
    local parts, any = {}, false
    for _, method in ipairs({"pendingItems", "activeItems", "storedItems"}) do
        local result = cpuCall(entry, method)
        local total = 0
        if result ~= nil then
            any = true
            for _, stack in ipairs(result) do
                total = total + (type(stack) == "table" and tonumber(stack.size) or 1)
            end
        end
        table.insert(parts, tostring(total))
    end
    if not any then return nil end
    return table.concat(parts, ":")
end
local duplicateLoggedAt = {} -- [物品鍵] = 上次提示的時間

local function cpuFingerprint(entry)
    return tostring(entry.name) .. "|" .. tostring(entry.storage) .. "|" .. tostring(entry.coprocessors)
end
local identifySeconds = 300 -- 下單後這麼久內持續試著認 CPU
local function identifyCpus(list)
    local claimed = {}
    for _, t in ipairs(requestTrackers) do
        if t.cpuIndex and not t.cpuEnded then claimed[t.cpuIndex] = true end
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
            if type(entry) ~= "table" or cpuFingerprint(entry) ~= t.cpuFingerprint then
                t.cpuEnded = "changed" --清單順序變了或 CPU 拆了：單子可能還在別的位置（goneFromCpus 再確認）
            elseif not entry.busy then
                t.cpuEnded = "idle"
            else
                --成品交完、CPU 卻還忙（AE 留著沒推完的樣板，不會把單標成完成）
                local making = cpuMaking(entry, t.pattern)
                if entry.finalWhy == aeCpu.noOutput then
                    t.deliveredRounds = (t.deliveredRounds or 0) + 1
                else
                    t.deliveredRounds = 0
                    --規格相同的另一台、在做別的東西：索引已經不是這張單
                    if making == false then t.cpuEnded = "changed" end
                end
                --卡住改看進度（取代固定 50 分鐘）：那台 CPU 的剩餘數量有變就記下時間
                local progress = cpuProgress(entry)
                if progress == nil then
                    t.progressUnknown = true
                elseif progress ~= t.progress then
                    t.progress, t.progressAt, t.progressUnknown = progress, computer.uptime(), nil
                end
            end
        end
    end
end

-- 從 CPU 看單子是不是已經結束。不能只信追蹤物件：isDone／isCanceled 只是轉述 AE 的 CraftingLink，
-- ME 網路重組（斷線、區塊重載）後 link 還綁在舊網路上，或成品先交完、剩下的樣板後來才推完時，
-- 兩個都永遠是 false。那種單以前一直留在追蹤裡：一直計時、同一物品不再下單，
-- 佔滿「最多佔用CPU」後每一輪都在第一項就停下來，看起來就是不再下單。
-- 追蹤物件自己有結果時以它為準，所以這裡都多等一輪以上。回傳 "done"／"ended"，還在做或看不出來時 nil。
-- 看錯時不會重複下單：每次下單前 busyMaking 都會再掃一次 CPU。
local deliveredRounds = 2 -- 認出的那台連續幾輪說「沒有目標成品」就算做完
local idleRounds = 2      -- 認出的那台變閒後，第幾輪算結束
local goneRounds = 3      -- 沒有認出的 CPU 時，連續幾輪沒有任何 CPU 在做這個物品就算結束
local computingSeconds = 600 -- AE 還在算計畫時先不判斷；算超過這麼久當成沒有結果
local function goneFromCpus(t, list, now)
    if (t.deliveredRounds or 0) >= deliveredRounds then return "done" end
    if t.cpuEnded == "idle" then
        t.idleRounds = (t.idleRounds or 0) + 1
        return t.idleRounds >= idleRounds and "ended" or nil
    end
    if t.cpuIndex and not t.cpuEnded then return nil end
    local okComputing, computing = pcall(t.tracker.isComputing)
    if (not okComputing or computing) and now - (t.startTime or now) < computingSeconds then return nil end
    local making, unknown = busyMaking(list, t.pattern)
    if making or unknown then
        t.goneRounds = 0
        return nil
    end
    t.goneRounds = (t.goneRounds or 0) + 1
    return t.goneRounds >= goneRounds and "ended" or nil
end
local planSeconds = 60 -- 下單後這麼久內被取消或失敗，當成 AE 排不進去（沒有可用的 CPU 或缺料）

-- 依內部名稱＋damage 向 ME 查目前庫存，查不到當 0
local function storedAmount(pattern)
    local _, damage, name = itemKey.parse(pattern)
    if name == nil then
        local entry = resolvePattern(pattern)
        name = entry and entry.name
    end
    if name == nil then return nil end
    damage = damage or 0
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

-- 取消卡住的單：只取消認出來的那台 CPU（identifyCpus）。
-- 認不出的單不取消：用物品名稱找 CPU 可能取消到別台主機或玩家手動下的同一物品的單。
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
    --讀得到最後產物而且不是這個物品：那台已經在做別張單（玩家的），不取消
    local final = cpuCall(entry, "finalOutput")
    if final ~= nil and not itemKey.matches(final, tracker.pattern) then return false end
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
    --OC 的原因（NetworkControl.scala）翻成中文，第二個回傳值是原文。
    --GTNH AE2（rv3-beta-1104-GTNH 的 CraftingJobV2）缺料時用 SimulateMissingItemResolver「假裝有料」把計畫算完，
    --future 不會被取消；OC 接著 submitJob，因為 isSimulation() 回 null，所以缺料和沒有可用的 CPU 都是
    --"missing resources?"（有問號）。沒問號的只在計畫算到一半出錯、被取消時出現。
    if why:find("missing resources?", 1, true) then
        return "缺料，或沒有放得下的 CPU", why
    elseif why:find("missing resources", 1, true) then
        return "AE 算不出合成計畫", why
    end
    return why, why
end

local function markFailed(pattern, amount, why, raw)
    noteShortage(pattern, amount, why, raw)
end

local capLoggedAt = -math.huge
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
    -- 不指定 CPU，交給 AE 挑（見上方 anyFreeCpu 的說明）。第二個參數 prioritizePower = false：AE 挑
    -- 協處理器最少、容量最小、放得下的那台（照 AE2FC 等級維持器），大 CPU 留給玩家的大單。
    -- AE 沒有可用的 CPU 時單子會失敗（missing resources?），下一輪（10 秒）再試，不另外等。
    local ok, tracker, requestError = pcall(entry.request, amount, false)
    -- 出錯或回傳 nil（request 正常回傳 nil, 錯誤訊息 時 pcall 仍算成功）：樣板可能被拿掉，下次重新查
    if not ok or tracker == nil then
        shared.forgetPattern(pattern)
        markFailed(pattern, amount, ok and requestError or tracker)
        return
    end
    local okStatus, canceled = pcall(tracker.isCanceled)
    local why, raw = failedReason(tracker)
    if not okStatus or canceled or why then
        markFailed(pattern, amount, why, raw)
        return
    end
    table.insert(requestTrackers, 1, {pattern = pattern, tracker = tracker, startTime = computer.uptime(), amount = amount,
        busyBefore = busyBefore, progressAt = computer.uptime(), stockBefore = lastStored[pattern]})
    currentlyCrafting[pattern] = amount
    --缺料紀錄不在這裡清：AE 還沒算完計畫，要等 checkTracker 看到真的送上 CPU 才清
    printLog("+ "..tostring(math.floor(amount)).."x "..getName(pattern), colors.green)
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
-- 起點輪流換（照 AE2FC 等級維持器）：清單依物品鍵排好，每輪從上一輪起點的下一項開始。
-- 一輪常常查到一半就停（CPU 滿、達到最多佔用台數），以前順序固定，排在後面的項目可能一直輪不到；
-- 某項一直失敗也不會每輪都排在最前面。pendingChecks 從尾端取，所以倒著放。
local roundStart = 0
local function startRound()
    pendingChecks = {}
    cpuBusyRound = false
    local labels = {}
    for label, level in pairs(shared.stockingLevels()) do
        if type(level) == "number" and level > 0 then
            table.insert(labels, label)
        end
    end
    table.sort(labels)
    local n = #labels
    if n == 0 then return end
    roundStart = roundStart % n
    for i = 1, n do
        pendingChecks[n - i + 1] = labels[(roundStart + i - 1) % n + 1]
    end
    roundStart = roundStart + 1
end
local function checkItem(label)
    local stockingLevel = shared.stockingLevels()[label] or 0
    local options = shared.itemOptions()[label] or {}
    if options.off then
        filling[label] = nil -- 停用的項目不補（補貨編輯頁的「啟用：關」）
        clearShortage(label, "已停用")
    elseif stockingLevel > 0 and resolvePattern(label) ~= nil then
        local stocked = storedAmount(label)
        lastStored[label] = stocked
        if stocked ~= nil then
            local ordered = currentlyCrafting[label] or 0
            --低於下限才開始補；開始後分批補到目標量為止（filling），每批最多目標量的 batchPercent %
            --（最少 1 個、不超過缺的量），同一物品上一批還在做就不下新單。
            if stocked < math.ceil(stockingLevel * (1 - hysteresis)) then filling[label] = true end
            if stocked >= stockingLevel then
                filling[label] = nil
                clearShortage(label, "庫存已到目標")
            end
            if filling[label] and ordered <= 0 then
                local percent = tonumber(options.p) or tonumber(config.batchPercent) or 2
                if percent < 1 then percent = 1 elseif percent > 100 then percent = 100 end
                local batch = math.max(1, math.ceil(stockingLevel * percent / 100))
                requestCraft(label, math.min(batch, stockingLevel - stocked))
            end
        end
    end
end
local function doCraftingTasks()
    for i = 1, itemsPerCycle do
        if cpuBusyRound then pendingChecks = {} break end
        local label = table.remove(pendingChecks)
        if label == nil then break end
        guard("檢查 " .. tostring(getName(label) or label) .. " 出錯", checkItem, label)
    end
end

-- 讀得到 CPU 清單、而且每一台都在忙（分辨 "missing resources?" 是沒 CPU 還是缺料）；讀不到時 false
local function noIdleCpu(list)
    if type(list) ~= "table" or #list == 0 then return false end
    for i = 1, #list do
        if type(list[i]) == "table" and not list[i].busy then return false end
    end
    return true
end

-- 結束追蹤：清掉「製作中」，下一輪就會照庫存重新檢查這個物品
local function endTracker(i, result, why)
    local tracker = table.remove(requestTrackers, i)
    currentlyCrafting[tracker.pattern] = 0
    if result then record(tracker.pattern, result, tracker.amount, why) end
end

local function checkTracker(i, list)
    local tracker = requestTrackers[i]
    local okCanceled, canceled = pcall(tracker.tracker.isCanceled)
    local okDone, done = pcall(tracker.tracker.isDone)
    local why, raw = failedReason(tracker.tracker)
    if why and not done then canceled = true end --計畫失敗：照被取消處理（換 CPU 或記失敗）
    --計畫算完、真的送上 CPU（不再計算、也沒失敗）：這個物品的缺料紀錄清掉
    if not why and not tracker.submitted then
        local okComputing, computing = pcall(tracker.tracker.isComputing)
        if okComputing and computing == false then
            tracker.submitted = true
            clearShortage(tracker.pattern, "已送上 CPU")
        end
    end
    local now = computer.uptime()
    local elapsed = now - (tracker.startTime or now)
    local name = getName(tracker.pattern)
    local amountText = tostring(math.ceil(tracker.amount or 0)) .. "x " .. name
    --卡住：認出的那台 CPU 剩餘數量（identifyCpus 的 cpuProgress）stuckMinutes 分鐘沒變（0 = 不取消）。
    --認不出 CPU 或讀不到進度就無法判斷，只在同樣久之後提示一次，不取消。
    local stuckSeconds = (tonumber(config.stuckMinutes) or 20) * 60
    local stalled = stuckSeconds > 0 and now - (tracker.progressAt or tracker.startTime or now) > stuckSeconds
    if not okCanceled or not okDone then
        printLog("追蹤失敗，移除："..name, colors.red)
        endTracker(i, "lost")
        return
    elseif canceled and elapsed < planSeconds and raw and raw:find("missing resources?", 1, true) and noIdleCpu(list) then
        --"missing resources?" 又看到所有 CPU 都在忙：沒有可用的 CPU，紀錄寫「沒CPU」，下一輪再試。
        --還有空閒的 CPU 時多半是缺料（或空閒的都放不下、仅限玩家），走下面記缺料。
        printLog("沒有可用的 CPU："..name, colors.yellow)
        endTracker(i, "nocpu", raw)
        return
    elseif canceled and why then
        --缺料或算不出計畫：記進缺料紀錄（留在補貨監控畫面），下一輪再試。
        --沒有失敗原因的是玩家剛下單就取消，走下面的「取消」。
        noteShortage(tracker.pattern, tracker.amount, why, raw)
        endTracker(i, nil)
        return
    elseif canceled then
        printLog("- "..amountText, gui.accentColor())
        endTracker(i, "canceled")
        return
    elseif done then
        printLog("R "..amountText, gui.primaryColor())
        endTracker(i, "done")
        return
    end
    local gone = list and goneFromCpus(tracker, list, now)
    if gone then
        --庫存多了這一批的量就當做完；分不出做完還是取消時記「已結束」
        local stocked = storedAmount(tracker.pattern)
        if stocked and tracker.stockBefore and stocked - tracker.stockBefore >= (tracker.amount or 0) then gone = "done" end
        if gone == "done" then
            printLog("R "..amountText, gui.primaryColor())
        else
            printLog("- "..amountText.."：CPU 上已經沒有這張單，當成結束", gui.accentColor())
        end
        endTracker(i, gone)
    elseif stalled and not tracker.timedOut then
        local minutes = math.floor(stuckSeconds / 60)
        if tracker.cpuIndex == nil or tracker.progressUnknown then
            --看不到進度：不知道是不是卡住，只提示一次（不記成逾時，面板不會標紅）
            printLog((tracker.cpuIndex == nil and "認不出是哪台 CPU" or "讀不到 CPU 進度") .. "，" .. minutes ..
                " 分鐘了還沒做完，卡住請手動取消 " .. name, colors.yellow)
            tracker.timedOut = true
        elseif cancelStuckJob(tracker) then
            printLog("卡住 " .. minutes .. " 分鐘沒進度，已取消 "..name, colors.red)
            endTracker(i, "timeout")
        else
            -- 那台已經不是這張單或取消失敗：只提示一次，不猜、不重複取消
            printLog("卡住但無法取消 "..name, colors.red)
            record(tracker.pattern, "timeoutKept", tracker.amount)
            tracker.timedOut = true
        end
    end
end

local function checkFinishedTasks()
    --每輪讀一次 CPU 清單：認還沒認出的單、看已認到的那台還在不在忙、單子還在不在
    local list = nil
    if #requestTrackers > 0 then
        local me = meInterface()
        list = me and cpuLib.list(me)
        --清單是空的（ME 斷電時 AE 不列未啟動的 CPU）不能當成單子不見了
        if list and #list == 0 then list = nil end
        if list then guard("認 CPU 出錯", identifyCpus, list) end
    end
    -- 由後往前，移除項目時才不會跳過下一筆
    for i = #requestTrackers, 1, -1 do
        local tracker = requestTrackers[i]
        if not guard("檢查合成單出錯", checkTracker, i, list) and requestTrackers[i] == tracker then
            endTracker(i, nil) --出錯的單不留著，否則每輪都錯、一直佔名額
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
    --缺料紀錄：項目被刪掉（不在清單或目標量 0）就一起清掉。清單整個是空的（還沒讀到存檔）時不清
    local levels = shared.stockingLevels()
    local hasLevels = next(levels) ~= nil
    local failed = 0
    for key in pairs(shortages) do
        if type(levels[key]) == "number" and levels[key] > 0 then
            failed = failed + 1
        elseif hasLevels then
            clearShortage(key)
        end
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
    -- 合成 CPU（補貨監控右欄）：每台忙碌的 CPU [i] = {n CPU 名稱, f 成品（中文）, m 已經過分鐘, e 開機前就在做, a 自動補貨下的}
    -- 時間用合成計時自己看到的開始時間（不用 ME 的）；自動補貨下的單用下單時間（較早的那個）。
    -- cpuSkipped：超過合成計時「最多追蹤CPU」沒列出的台數。合成計時沒載入時兩個都是 nil（面板右欄全給最近補貨）
    if shared.cpuJobs then
        local okJobs, jobs, skipped = pcall(shared.cpuJobs)
        if okJobs and type(jobs) == "table" then
            local list = {}
            for _, job in ipairs(jobs) do
                local started, ours = job.startedAt, false
                for _, t in ipairs(requestTrackers) do
                    if t.cpuIndex == job.index and not t.cpuEnded then
                        ours = true
                        if t.startTime and (started == nil or t.startTime < started) then started = t.startTime end
                    end
                end
                table.insert(list, {n = job.name, f = job.final,
                    m = math.max(0, math.floor((now - (started or now)) / 60)), e = (job.early and not ours) or nil, a = ours or nil})
            end
            table.sort(list, function(a, b)
                if a.m ~= b.m then return a.m > b.m end
                return tostring(a.f) < tostring(b.f)
            end)
            data.cpuJobs = list
            data.cpuSkipped = tonumber(skipped) and skipped > 0 and math.floor(skipped) or nil
        end
    end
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
                f = shortages[label] and true or nil, -- 缺料中（缺料紀錄還在）
                fs = shortages[label] and shortages[label].since or nil, -- 從什麼時候開始缺料（os.time()）
                fn = shortages[label] and shortages[label].n or nil,     -- 試了幾次
                fa = shortages[label] and shortages[label].amount or nil, -- 上次下單量
                fw = shortages[label] and shortages[label].why or nil,    -- AE 原文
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
        -- CPU 概況（監控面板）：自動補貨用掉幾台、空閒、其他人用
        if list then
            --AE 自己挑 CPU，不知道哪台是補貨用的：補貨用掉幾台＝追蹤中的單數，忙碌的其他台算「其他人用」。
            --保留給玩家的 CPU 改在遊戲裡設成「仅限玩家」（OC 讀不到這個設定），舊的「保留CPU」設定不再使用，
            --所以 reserved 一律是 0（面板 reserved 為 0 時不顯示那一項）。
            local summary = {stock = 0, free = 0, reserved = 0, reservedBusy = 0, other = 0}
            local busy = 0
            for i = 1, #list do
                local entry = list[i]
                if type(entry) ~= "table" then
                    -- 略過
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

-- 最近一次執行錯誤（拿走後清掉），沒有時 nil；由 autostocker.getProblem() 標在主選單
function crafting.takeProblem()
    local message = problem
    problem = nil
    return message
end

function crafting.stop()
    pcall(saveShortages, true)
    lease.stop()
end

-- 補貨編輯頁的「清除缺料」（本機，或別台經 autostocker_set 的 clearShortage）。回傳有沒有清掉
function crafting.clearShortage(key, who)
    local cleared = clearShortage(key, who and ("由 " .. tostring(who) .. " 清除") or "手動清除")
    if cleared then pcall(saveShortages, true) end
    return cleared
end

-- 舊物品鍵轉成新格式（autostocker.lua 開機轉換時呼叫）：追蹤中的單與各項狀態跟著換鍵，
-- 轉換前下的單才不會被當成沒在做而重下。
function crafting.renameKey(old, new)
    if old == new then return end
    if shortages[old] ~= nil then shortageDirty = true end
    for _, map in ipairs({currentlyCrafting, lastStored, shortages, filling, duplicateLoggedAt}) do
        if map[old] ~= nil and map[new] == nil then map[new] = map[old] end
        map[old] = nil
    end
    for _, t in ipairs(requestTrackers) do
        if t.pattern == old then t.pattern = new end
    end
    for i = #pendingChecks, 1, -1 do
        if pendingChecks[i] == old then table.remove(pendingChecks, i) end
    end
end


-- 每次 update：檢查完成與逾時，輪到時下單（同一個 ME 網路只有負責的那台下單）
function crafting.update()
    pcall(readPower)
    pcall(saveShortages)
    guard("回報出錯", publishReport)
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
