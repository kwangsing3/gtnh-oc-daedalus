--元件存取層：AE2 合成 CPU（me_controller 的 getCpus()，OC 1.12.71-GTNH integration/appeng/NetworkControl.scala）。
--方法、回傳與出處見 .claude/skills/pre-push-check/reference/oc-gtnh-2.9.2.md「CPU 物件」。
--
--  aeCpu.list(me)            getCpus() -> {{index, name, storage, coprocessors, busy, cpu}, ...}；讀不到 nil, 原因
--  aeCpu.fingerprint(entry)  "名稱|容量|協處理器"：同一個索引換了 CPU（拆掉、重組）時會變
--  aeCpu.items(entry, which) which = "active"／"pending"／"stored" -> {[物品鍵] = 數量}, {[物品鍵] = 名稱}；
--                            讀不到 nil, 原因
--  aeCpu.finalOutput(entry)  這張單的成品 -> 物品鍵, 名稱；這台沒接合成監控器時 nil, aeCpu.noMonitor；
--                            有接、沒有目標成品（已全部交出或沒在做）時 nil, aeCpu.noOutput；其他錯誤 nil, 原因
--  aeCpu.cancel(entry)       取消這台目前的單，CPU 裡的材料退回網路 -> true；不忙時 false；出錯 nil, 原因
--  aeCpu.key(stack)          物品表 -> "內部名稱|damage"（流體沒有 damage：內部名稱）
--
--成本：上面每個方法都不是 direct，每次呼叫等一個伺服器 tick（約 0.05 秒）；呼叫端自己決定多久、讀幾台。
--內容（AE2 rv3-beta-1104-GTNH CraftingCPUCluster.getModernListOfItem）：
--  active  = waitingFor：已推給機器、還沒交回的量（缺料模式下缺的料也算在內）
--  pending = 每個樣板剩餘次數 × 樣板輸出（getCondensedAEOutputs，含副產物）
--  stored  = CPU 自己的庫存：交回的中間產物進這裡，成品直接送去下單的那一方（不進這裡）
--錯誤：元件呼叫一律 pcall，錯誤以 nil, 原因回傳，不往外丟。
local aeCpu = {}

--finalOutput 讀不到時 OC 給的原因（NetworkControl.scala 的原文，拿來比對，不要翻譯）
aeCpu.noMonitor = "No crafting monitor"
aeCpu.noOutput = "Nothing is crafted"

local function call(fn, ...)
    if fn == nil then return nil, "no method" end
    local ok, result, why = pcall(fn, ...)
    if not ok then return nil, tostring(result) end
    if result == nil then return nil, why end
    return result
end

function aeCpu.key(stack)
    if type(stack) ~= "table" then return nil end
    local name = stack.name
    if name == nil then return nil end
    if stack.damage ~= nil then return tostring(name) .. "|" .. tostring(math.floor(tonumber(stack.damage) or 0)) end
    return tostring(name)
end

local function amount(stack)
    return tonumber(stack.size) or tonumber(stack.amount) or 1
end

function aeCpu.list(me)
    if me == nil then return nil, "no ME" end
    local list, why = call(me.getCpus)
    if type(list) ~= "table" then return nil, why or "getCpus failed" end
    local result = {}
    for i, entry in ipairs(list) do
        if type(entry) == "table" then
            table.insert(result, {
                index = i, name = entry.name, storage = entry.storage, coprocessors = entry.coprocessors,
                busy = entry.busy and true or false, cpu = entry.cpu
            })
        end
    end
    return result
end

function aeCpu.fingerprint(entry)
    return tostring(entry.name or "") .. "|" .. tostring(entry.storage or "") .. "|" .. tostring(entry.coprocessors or "")
end

local methods = {active = "activeItems", pending = "pendingItems", stored = "storedItems"}

local function method(entry, name)
    if type(entry) ~= "table" or entry.cpu == nil then return nil end
    local ok, fn = pcall(function() return entry.cpu[name] end)
    return ok and fn or nil
end

function aeCpu.items(entry, which)
    local result, why = call(method(entry, methods[which] or which))
    if type(result) ~= "table" then return nil, why end
    local counts, labels = {}, {}
    for _, stack in ipairs(result) do
        local key = aeCpu.key(stack)
        if key then
            counts[key] = (counts[key] or 0) + amount(stack)
            if labels[key] == nil then labels[key] = stack.label or stack.name end
        end
    end
    return counts, labels
end

function aeCpu.finalOutput(entry)
    local stack, why = call(method(entry, "finalOutput"))
    if type(stack) ~= "table" then return nil, why end
    if stack.name == nil and type(stack[1]) == "table" then stack = stack[1] end
    local key = aeCpu.key(stack)
    if key == nil then return nil, "no name" end
    return key, stack.label or stack.name
end

function aeCpu.cancel(entry)
    return call(method(entry, "cancel"))
end

return aeCpu
