--元件存取層：用轉運器精確送流體、送物品、收回（淨水廠投料用）。讀輸入倉判斷「卡住」的是
--lib/utils/transposers.lua，只讀不搬；這裡才會搬東西。
--方法、回傳與出處見 .claude/skills/pre-push-check/reference/oc-gtnh-2.9.2.md「transposer」（照 OC 1.12.71-GTNH
--原始碼 InventoryTransfer.scala，還沒在遊戲內 dump）。
--
--  feed.rate(proxy)                       流體速率（L/秒，getFluidTransferRate；沒有這個方法時當 16000）
--  feed.fluids(proxy, 面)                 {{name（小寫）, label, amount, capacity, tank}}，tank 從 1 起算
--  feed.sendFluid(proxy, 來源面, 目的面, names, 量[, 倍數])  -> 實際搬的量, 沒搬到的原因
--  feed.items(proxy, 面)                  {{slot, name, damage, size, label}}
--  feed.matches(格, item)                 是不是這種物品，item = {name, damage}
--  feed.sendItem(proxy, 來源面, 目的面, item, 個數) -> 實際搬的個數, 沒搬到的原因
--  feed.moveSlot(proxy, 來源面, 目的面, 格, 個數)  -> 實際搬的個數
--
--transferFluid 搬完會讓「整台電腦」停住 搬的量 ÷ 速率 秒，所以一次最多搬 batchSeconds 秒的量，
--大量的（T2、T3）由呼叫端每輪叫一次、照回傳的實際量記帳。
--來源槽參數從 0 起算（getFluidInTank 的槽從 1 起算），指到空槽會丟錯，所以先查有那種流體的槽。
--錯誤照樣往外丟，由呼叫端 pcall。
local feed = {}

local batchSeconds = 0.9 --每秒一輪，一批最多停 0.9 秒：預設速率 16,000 時 900,000 L 約 1 分鐘
local defaultRate = 16000
local rates = setmetatable({}, {__mode = "k"})

function feed.rate(proxy)
    if rates[proxy] == nil then
        local rate = nil
        if proxy.getFluidTransferRate ~= nil then rate = tonumber((proxy.getFluidTransferRate())) end
        rates[proxy] = rate or defaultRate
    end
    return rates[proxy]
end

local function contains(names, name)
    if names == nil then return true end
    for _, wanted in ipairs(names) do
        if tostring(wanted):lower() == name then return true end
    end
    return false
end

function feed.fluids(proxy, side)
    local tanks, reason = proxy.getFluidInTank(side)
    local list = {}
    if type(tanks) ~= "table" then return list, reason end
    for index, tank in pairs(tanks) do
        if type(index) == "number" and type(tank) == "table" and tank.name ~= nil and (tonumber(tank.amount) or 0) > 0 then
            table.insert(list, {tank = math.floor(index), name = tostring(tank.name):lower(), label = tostring(tank.label or tank.name),
                amount = math.floor(tonumber(tank.amount)), capacity = tonumber(tank.capacity)})
        end
    end
    table.sort(list, function(a, b) return a.tank < b.tank end)
    return list
end

function feed.sendFluid(proxy, from, to, names, amount, step)
    step = step or 1
    local source = nil
    for _, tank in ipairs(feed.fluids(proxy, from)) do
        if contains(names, tank.name) and tank.amount >= step then source = tank break end
    end
    if source == nil then return 0, "來源沒有這種流體" end
    local rate = feed.rate(proxy)
    if rate <= 0 then return 0, "轉運器沒有裝流體調節器（速率 0）" end
    local want = math.min(amount, source.amount, math.max(step, math.floor(rate * batchSeconds)))
    want = math.floor(want / step) * step
    if want <= 0 then return 0, "量不到一個單位" end
    local ok, moved = proxy.transferFluid(from, to, want, source.tank - 1)
    if type(moved) == "string" then return 0, moved end
    if not ok then return 0, "目的倉收不下" end
    return math.floor(tonumber(moved) or 0)
end

--getAll() 的索引從 0 還是從 1 起算沒有 dump：第一次讀到東西時用 getStackInSlot（從 1 起算）對一次，之後沿用
local knownShift = nil
local function slotShift(proxy, side, all)
    if knownShift ~= nil then return knownShift end
    if all[0] ~= nil then knownShift = 1 return 1 end
    for index, stack in pairs(all) do
        if type(index) == "number" and type(stack) == "table" and (tonumber(stack.size) or 0) > 0 then
            for shift = 0, 1 do
                local okSlot, real = pcall(proxy.getStackInSlot, side, index + shift)
                if okSlot and type(real) == "table" and real.name == stack.name and real.damage == stack.damage
                    and real.size == stack.size then
                    --下一格也一樣時分不出來，這次先用、下次再對
                    local okNext, other = pcall(proxy.getStackInSlot, side, index + 1 - shift)
                    local same = okNext and type(other) == "table" and other.name == stack.name and other.damage == stack.damage
                    if not same then knownShift = shift end
                    return shift
                end
            end
            return 0
        end
    end
    return 0
end

--getAllStacks().getAll() 一次讀一整面；讀不到時逐格讀
function feed.items(proxy, side)
    local list, all = {}, nil
    if proxy.getAllStacks ~= nil then
        local stacks = proxy.getAllStacks(side)
        if stacks ~= nil then
            local okGet, getAll = pcall(function() return stacks.getAll end)
            if okGet and getAll ~= nil then all = getAll() elseif type(stacks) == "table" then all = stacks end
        end
    end
    local function add(slot, stack)
        if type(slot) == "number" and type(stack) == "table" and (tonumber(stack.size) or 0) > 0 then
            table.insert(list, {slot = slot, name = tostring(stack.name), damage = math.floor(tonumber(stack.damage) or 0),
                size = math.floor(tonumber(stack.size)), label = tostring(stack.label or stack.name)})
        end
    end
    if type(all) == "table" then
        local shift = slotShift(proxy, side, all)
        for index, stack in pairs(all) do
            if type(index) == "number" then add(index + shift, stack) end
        end
    else
        for slot = 1, math.min(tonumber((proxy.getInventorySize(side))) or 0, 64) do
            add(slot, (proxy.getStackInSlot(side, slot)))
        end
    end
    table.sort(list, function(a, b) return a.slot < b.slot end)
    return list
end

local function matches(stack, item)
    return stack.name == item.name and stack.damage == (tonumber(item.damage) or 0)
end
feed.matches = matches

function feed.moveSlot(proxy, from, to, slot, count)
    local moved = proxy.transferItem(from, to, math.min(64, count), slot)
    if moved == true then return math.min(64, count) end
    return math.floor(tonumber(moved) or 0)
end

function feed.sendItem(proxy, from, to, item, count)
    local total, seen = 0, false
    for _, stack in ipairs(feed.items(proxy, from)) do
        if total >= count then break end
        if matches(stack, item) then
            seen = true
            total = total + feed.moveSlot(proxy, from, to, stack.slot, math.min(stack.size, count - total))
        end
    end
    if total == 0 then return 0, seen and "目的匯流排收不下" or "來源沒有這種物品" end
    return total
end

return feed
