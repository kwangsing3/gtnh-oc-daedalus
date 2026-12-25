--淨水廠（監控組，新介面模組）：每輪決定點決定下一輪每台單元開不開（調度），並對開著的單元精準投料（T1～T8）。
--規格：Claude Doc「淨水廠模組規格：閾值調度＋八級投料」。數字照 GT5U 5.09.54.277 原始碼，還沒在遊戲內實測。
--建議用專用子主機跑：每秒要輪詢每台單元，而且轉運器搬大量流體時整台電腦會停住（見 transposerFeed.lua）。
--
--分工：
--  這個檔        元件讀寫、每秒一輪的流程、驗收、事件、回報
--  purification/cycle.lua、scheduler.lua、feeders/t1～t8.lua、materials.lua   純邏輯，不碰元件
--  purification/form.lua     設定頁的欄位（本機與遠端共用），purification/editor.lua 畫面，remote.lua 遠端請求
--  lib/components/purification.lua、transposerFeed.lua   元件存取層
--  lib/graphics/purificationPanel.lua   監控面板（只用回報資料）
--用 interval = 1 的 update 跑，不用 ctx:every：主選單按「暫停」時 update 會停、計時器不會，
--暫停後不應該再動開關和投料。
--存檔 settings/purificationConfig（預設值見 defaults）：plants、units、tiers、materials 與全域參數。
--執行狀態不存檔，重開機時中途接手；唯一例外是單元的「人工」標記（manual），否則重開機後調度會把玩家手動關掉的
--單元又打開。
--錯誤：每台主控、每台單元各自 pcall，只標在那一台；含 interrupted 的照樣往外丟。
local component = require("component")
local computer = require("computer")
local components = require("core.components")
local me = require("lib.utils.me")
local device = require("lib.components.purification")
local transfer = require("lib.components.transposerFeed")
local newCycle = require("modules.tools.purification.cycle").new
local scheduler = require("modules.tools.purification.scheduler")
local materials = require("modules.tools.purification.materials")

local purification = {interface = 2, interval = 1}

local moduleName = "modules.tools.purification"
local eventLimit = 30
local lostAfter = 3 --主控連續幾次讀不到才算斷線

local feeders = {}
for tier = 1, 8 do feeders[tier] = require("modules.tools.purification.feeders.t" .. tier) end

local defaults = {
    multiplier = 5, decideAt = 90, checkAt = 95, reserve = 20, failLimit = 3, paused = false,
    ozone = 1024000, pac = 900000, heatCycles = 3, catalystWait = 2,
    plants = {}, units = {}, materials = {}
}

local context, config, saveConfig = nil, {}, function() return false end
local plants, units = {}, {} --[位址] = 執行狀態
local stock = {fluids = nil, items = {}, at = nil}
local power = nil
local events, eventSeq = {}, 0

local function save()
    local ok, reason = saveConfig()
    if not ok then error("淨水廠設定寫入失敗：" .. tostring(reason), 0) end
end

local function clock()
    local ok, text = pcall(os.date, "%H:%M:%S")
    return ok and text or ""
end

--color："w" 正常、"g" 灰、"y" 黃、"r" 紅
local function addEvent(color, text)
    eventSeq = eventSeq + 1
    table.insert(events, 1, {seq = eventSeq, time = clock(), color = color, text = text})
    while #events > eventLimit do table.remove(events) end
end

local function rethrow(message)
    if tostring(message):find("interrupted", 1, true) then error(message, 0) end
end

--------------------------------------------------------------------------------------------------
--設定
--------------------------------------------------------------------------------------------------

local function tierConfig(tier)
    return config.tiers[tier]
end

local function normalize()
    config.tiers = type(config.tiers) == "table" and config.tiers or {}
    for tier = 1, 8 do
        config.tiers[tier] = type(config.tiers[tier]) == "table" and config.tiers[tier] or {}
        local entry = config.tiers[tier]
        if entry.minimum == nil then entry.minimum = tier == 8 and 100000 or 0 end
        if entry.boost == nil then entry.boost = false end
    end
    for _, key in ipairs({"plants", "units", "materials"}) do
        if type(config[key]) ~= "table" then config[key] = {} end
    end
end

--設定的清單和執行狀態對齊（新增、刪除、改設定後都呼叫）
local function sync()
    local seen = {}
    for _, entry in ipairs(config.plants) do
        seen[entry.address] = true
        local plant = plants[entry.address] or {cycle = newCycle(), misses = 0, eut = 0}
        plant.cfg, plant.id = entry, entry.address
        plants[entry.address] = plant
    end
    for id in pairs(plants) do if not seen[id] then plants[id] = nil end end
    seen = {}
    for _, entry in ipairs(config.units) do
        entry.routes = type(entry.routes) == "table" and entry.routes or {}
        seen[entry.address] = true
        local unit = units[entry.address] or {fails = 0}
        unit.cfg, unit.id = entry, entry.address
        units[entry.address] = unit
    end
    for id in pairs(units) do if not seen[id] then units[id] = nil end end
end

--這一級狀態機用的參數（改了設定從下一輪生效）
local function paramsFor(tier)
    local boost = tierConfig(tier).boost and true or false
    local pac = config.pac
    if tier == 3 and boost then pac = math.min(pac, 800000) end
    return {boost = boost, ozone = config.ozone, pac = pac, heatCycles = config.heatCycles, catalystWait = config.catalystWait}
end

--單元綁哪台主控：設定的，沒設定而且只有一台主控時就是那台
local function plantOf(unit)
    if unit.cfg.plant and plants[unit.cfg.plant] then return plants[unit.cfg.plant] end
    if #config.plants == 1 then return plants[config.plants[1].address] end
    return nil
end

--------------------------------------------------------------------------------------------------
--元件：開關、投料動作、ME 與電力
--------------------------------------------------------------------------------------------------

local function setAllowed(unit, on, now)
    local proxy = components.proxy(unit.id)
    if proxy == nil then return false end
    unit.want, unit.setAt = on, now
    unit.tries = (unit.tries or 0) + 1
    device.setAllowed(proxy, on)
    return true
end

local function requestAllowed(unit, on, now)
    unit.tries = 0
    if unit.allowed == on then unit.expected = on unit.want = nil return end
    local ok, message = pcall(setAllowed, unit, on, now)
    if not ok then rethrow(message) end
end

local function markManual(unit, text)
    unit.cfg.manual = true
    unit.note = clock():sub(1, 5) .. " " .. text
    addEvent("y", unit.cfg.name .. " " .. text .. "，改為人工")
    save()
end

local function wiring(text) error({wiring = text}, 0) end

--一條路徑的轉運器與兩面；沒設定、找不到都是「接線」錯誤
local function route(unit, key)
    local label, optional = key, false
    for _, entry in ipairs(materials.routes[unit.cfg.tier]) do
        if entry.key == key then label, optional = entry.label, entry.optional end
    end
    local saved = unit.cfg.routes[key]
    if saved == nil or saved.transposer == nil or saved.from == nil or saved.to == nil then
        if optional then return nil end
        wiring("「" .. label .. "」的轉運器還沒設定")
    end
    local proxy = components.proxy(saved.transposer)
    if proxy == nil then wiring("「" .. label .. "」的轉運器找不到") end
    return {proxy = proxy, from = saved.from, to = saved.to}
end

--轉運器呼叫出錯算接線問題（元件不見、那一面沒有倉）
local function guarded(fn, ...)
    local result = table.pack(pcall(fn, ...))
    if result[1] then return table.unpack(result, 2, result.n) end
    rethrow(result[2])
    wiring("轉運器呼叫失敗：" .. tostring(result[2]))
end

local function buildActions(unit)
    local act = {}
    local tier = unit.cfg.tier
    --決定點一次看很多種原料：act.cache 是表時，同一台轉運器的同一面只讀一次（每次讀 1 tick）
    local function cached(kind, read, proxy, side)
        if act.cache == nil then return guarded(read, proxy, side) end
        local key = kind .. tostring(proxy.address) .. side
        if act.cache[key] == nil then act.cache[key] = guarded(read, proxy, side) end
        return act.cache[key]
    end
    local function countFluid(proxy, side, names)
        local total = 0
        for _, tank in ipairs(cached("f", transfer.fluids, proxy, side)) do
            for _, name in ipairs(names) do
                if tostring(name):lower() == tank.name then total = total + tank.amount break end
            end
        end
        return total
    end
    local function countItem(proxy, side, wanted)
        local total = 0
        for _, stack in ipairs(cached("i", transfer.items, proxy, side)) do
            if transfer.matches(stack, wanted) then total = total + stack.size end
        end
        return total
    end
    local function resolve(key) return materials.resolve(key, config.materials) end
    local function eachRoute(key, fn)
        for _, routeKey in ipairs(materials.routeKeys(tier, key)) do
            local path = route(unit, routeKey)
            if path and fn(path) then return end
        end
    end

    function act.give(key, amount, step)
        local item, moved, reason = resolve(key), 0, nil
        if item.kind == "item" and item.item == nil then return 0, item.label .. "還沒設定" end
        eachRoute(key, function(path)
            local count, why
            if item.kind == "fluid" then
                count, why = guarded(transfer.sendFluid, path.proxy, path.from, path.to, item.names, amount, step)
            else
                count, why = guarded(transfer.sendItem, path.proxy, path.from, path.to, item.item, amount)
            end
            moved, reason = count, reason or why
            return moved > 0
        end)
        return moved, reason
    end

    --機器那一面有多少（兩條路徑可能貼同一個倉，取較大的）
    function act.target(key)
        local item, amount = resolve(key), 0
        eachRoute(key, function(path)
            local count = 0
            if item.kind == "fluid" then
                count = countFluid(path.proxy, path.to, item.names)
            elseif item.item then
                count = countItem(path.proxy, path.to, item.item)
            end
            amount = math.max(amount, count)
        end)
        return amount
    end

    function act.source(key)
        local item, amount = resolve(key), 0
        eachRoute(key, function(path)
            if item.kind == "fluid" then
                amount = amount + countFluid(path.proxy, path.from, item.names)
            elseif item.item then
                amount = amount + countItem(path.proxy, path.from, item.item)
            end
        end)
        return amount
    end

    function act.drain(key, amount)
        local item, moved = resolve(key), 0
        eachRoute(key, function(path)
            moved = moved + guarded(transfer.sendFluid, path.proxy, path.to, path.from, item.names, amount - moved)
            return moved >= amount
        end)
        return moved
    end

    --觸媒回收（output）是從輸出匯流排搬到介面，其他路徑是把機器那一面收回介面
    local function returnPath(key)
        local path = route(unit, key)
        if key == "output" then return path.proxy, path.from, path.to end
        return path.proxy, path.to, path.from
    end
    function act.contents(key)
        local proxy, side = returnPath(key)
        return guarded(transfer.items, proxy, side)
    end
    function act.takeAll(key)
        local proxy, side, back = returnPath(key)
        for _, stack in ipairs(guarded(transfer.items, proxy, side)) do
            guarded(transfer.moveSlot, proxy, side, back, stack.slot, stack.size)
        end
    end

    function act.isItem(key, stack)
        local item = resolve(key)
        return item.item ~= nil and transfer.matches(stack, item.item)
    end
    function act.configured(key) return resolve(key).item ~= nil end

    function act.labels(key)
        local item, list = resolve(key), {}
        eachRoute(key, function(path)
            for _, tank in ipairs(guarded(transfer.fluids, path.proxy, path.from)) do
                for _, name in ipairs(item.names) do
                    if tostring(name):lower() == tank.name then table.insert(list, tank.label) end
                end
            end
        end)
        return list
    end

    --安全停用（臭氧超量）：和調度設的一樣算 OC 自己關的
    function act.disable(reason)
        if unit.allowed == false or unit.want == false then return end
        addEvent("r", unit.cfg.name .. " 停用：" .. reason)
        requestAllowed(unit, false, computer.uptime())
    end
    return act
end

--ME 裡有多少（讀不到回傳 nil）
local function networkAmount(key)
    if stock.fluids == nil then return nil end
    local item = materials.resolve(key, config.materials)
    if item.kind == "item" then return stock.items[key] or 0 end
    local total = 0
    for _, name in ipairs(item.names) do total = total + (stock.fluids[tostring(name):lower()] or 0) end
    return total
end

local itemKeys, itemCursor = {}, 0
for _, entry in ipairs(materials.list) do
    if entry.kind == "item" then table.insert(itemKeys, entry.key) end
end

local function readItem(key)
    local item = materials.resolve(key, config.materials).item
    if item == nil then stock.items[key] = nil return end
    local proxy = me.get("getItemInNetwork")
    if proxy == nil then return end
    local found = proxy.getItemInNetwork({name = item.name, damage = item.damage or 0})
    stock.items[key] = type(found) == "table" and tonumber(found.size) or 0
end

--每 5 秒：流體一次全讀（各級水量與流體原料），物品每次只查 3 種輪流
local function readNetwork(now)
    local ok, message = pcall(function()
        local proxy = me.get("getFluidsInNetwork")
        if proxy == nil then error("找不到讀得到網路的 ME 元件", 0) end
        local list = proxy.getFluidsInNetwork()
        if type(list) ~= "table" then error("getFluidsInNetwork 沒有回傳清單", 0) end
        local fluids = {}
        for _, fluid in pairs(list) do
            if type(fluid) == "table" and fluid.name then
                local name = tostring(fluid.name):lower()
                fluids[name] = (fluids[name] or 0) + (tonumber(fluid.amount) or tonumber(fluid.size) or 0)
            end
        end
        for _ = 1, 3 do
            itemCursor = itemCursor % #itemKeys + 1
            readItem(itemKeys[itemCursor])
        end
        stock.fluids, stock.at, stock.problem = fluids, now, nil
    end)
    if not ok then
        rethrow(message)
        stock.problem = tostring(message)
        if stock.at == nil or now - stock.at > 30 then stock.fluids = nil end
    end
end

local function waterLevels()
    if stock.fluids == nil then return nil end
    local water = {}
    for tier = 1, 8 do water[tier] = stock.fluids["grade" .. tier .. "purifiedwater"] or 0 end
    return water
end

--LSC：Main 的電力總覽（所有主機加總），經區網連線
local function readPower()
    power = nil
    local server = context and context:server()
    if server == nil or server.feed == nil then return end
    local ok, data = pcall(server.feed, {"power"})
    if not ok then rethrow(data) return end
    local total = type(data) == "table" and type(data.power) == "table" and data.power.total or nil
    if type(total) ~= "table" then return end
    local stored, capacity = tonumber(total.storedEU), tonumber(total.EUCapacity)
    if stored and capacity and capacity > 0 then power = {stored = stored, capacity = capacity} end
end

--------------------------------------------------------------------------------------------------
--調度
--------------------------------------------------------------------------------------------------

--並聯：連 3 輪一樣才採用；採用前先用最近一次的讀值。設定頁手填的是還沒讀過時（單元沒在跑就讀不到）與下限。
local function parallelOf(unit)
    local value = math.max(unit.parallel or unit.parallelSeen or 0, tonumber(unit.cfg.parallel) or 0)
    return value > 0 and value or nil
end

local function noteParallel(unit, value)
    if value == nil or value < 1 then return end
    if unit.parallelSeen == value then
        unit.parallelCount = (unit.parallelCount or 0) + 1
    else
        unit.parallelSeen, unit.parallelCount = value, 1
    end
    if unit.parallelCount >= 3 then unit.parallel = value end
end

local function schedulerUnits(withNeeds, plant)
    local list = {}
    for _, entry in ipairs(config.units) do
        local unit = units[entry.address]
        local owner = plantOf(unit)
        local item = {id = unit.id, name = entry.name, tier = entry.tier, plant = owner and owner.id or nil,
            managed = entry.managed ~= false, manual = entry.manual and true or false,
            allowed = unit.allowed and true or false, parallel = parallelOf(unit)}
        if withNeeds and owner == plant and item.managed and not item.manual then
            item.blocked = unit.wiring and "接線" or (unit.feeder and unit.feeder.blocked) or nil
            item.needs = {}
            unit.act = unit.act or buildActions(unit)
            unit.act.cache = {}
            for _, need in ipairs(materials.needs(entry.tier, paramsFor(entry.tier))) do
                local own = 0
                local ok, message = pcall(function()
                    own = unit.act.source(need.key)
                    if need.reuse then own = own + unit.act.target(need.key) end
                end)
                if not ok then
                    rethrow(message)
                    item.blocked = "接線"
                end
                table.insert(item.needs, {key = need.key, amount = need.amount, own = own,
                    label = materials.byKey[need.key].label})
            end
            unit.act.cache = nil
        end
        table.insert(list, item)
    end
    return list
end

local function currentThresholds()
    local minimum = {}
    for tier = 1, 8 do minimum[tier] = tierConfig(tier).minimum end
    return scheduler.thresholds(schedulerUnits(false), minimum, config.multiplier)
end

local function plantLimit(plant)
    local limit = tonumber(plant.cfg.limit)
    if limit == nil or limit <= 0 then return nil end
    return limit * (tonumber(plant.cfg.utilization) or 90) / 100
end

--其他主控已承諾的：這一輪剩下的電，加上已決定、還沒開始的下一輪的電、水、原料
local function committedByOthers(plant)
    local result = {energy = 0, water = {}, material = {}}
    for id, other in pairs(plants) do
        if id ~= plant.id then
            if other.cycle.running then
                result.energy = result.energy + (other.eut or 0) * (other.cycle.max - other.cycle.progress)
            end
            local pending = other.pending
            if pending then
                result.energy = result.energy + pending.energy
                for tier, amount in pairs(pending.water) do result.water[tier] = (result.water[tier] or 0) + amount end
                for key, amount in pairs(pending.material) do result.material[key] = (result.material[key] or 0) + amount end
            end
        end
    end
    return result
end

local function decide(plant, now)
    readNetwork(now)
    readPower()
    if config.paused then
        plant.pending = nil
        return
    end
    --剛開機時物品還沒輪流查完：沒查過的先補查，才不會誤判缺料
    for _, key in ipairs(itemKeys) do
        if stock.fluids and stock.items[key] == nil then
            local ok, message = pcall(readItem, key)
            if not ok then rethrow(message) end
        end
    end
    local amounts = {}
    for _, entry in ipairs(materials.list) do amounts[entry.key] = networkAmount(entry.key) end
    local plan = scheduler.plan({
        plant = plant.id, units = schedulerUnits(true, plant), water = waterLevels(), stock = amounts,
        thresholds = currentThresholds(), limit = plantLimit(plant), power = power, reserve = config.reserve / 100,
        committed = committedByOthers(plant)
    })
    plant.pending = plan
    local opened = 0
    for id, result in pairs(plan.units) do
        local unit = units[id]
        local before = unit.plan
        unit.plan = result
        if result.on ~= nil then requestAllowed(unit, result.on, now) end
        if result.on or (result.on == nil and unit.allowed) then opened = opened + 1 end
        if result.on == false and (before == nil or before.reason ~= result.reason or before.on ~= false) then
            local texts = {enough = "水已達門檻", material = "缺 " .. tostring(result.detail), water = "上一級水不夠",
                power = "電力不足（" .. tostring(result.detail) .. "）", parallel = "並聯未知，請在設定填並聯",
                blocked = tostring(result.detail)}
            addEvent(result.reason == "enough" and "g" or (result.reason == "material" and "r" or "y"),
                unit.cfg.name .. " 下一輪不開：" .. tostring(texts[result.reason] or result.reason))
        end
    end
    addEvent("g", (#config.plants > 1 and (plant.cfg.name .. " ") or "") .. "下一輪開 " .. opened .. " 台，整輪 " ..
        string.format("%.1fG EU", plan.energy / 1e9))
end

--------------------------------------------------------------------------------------------------
--每秒一輪
--------------------------------------------------------------------------------------------------

local function unitsOf(plant)
    local list = {}
    for _, entry in ipairs(config.units) do
        local unit = units[entry.address]
        if plantOf(unit) == plant then table.insert(list, unit) end
    end
    return list
end

local function plantLost(plant, now)
    plant.lost = true
    addEvent("r", plant.cfg.name .. " 讀不到，停止調度")
    if config.paused then return end
    for _, unit in ipairs(unitsOf(plant)) do
        if unit.cfg.tier >= 3 and unit.cfg.managed ~= false and not unit.cfg.manual and unit.allowed then
            unit.plan = {on = false, reason = "lost"}
            requestAllowed(unit, false, now)
        end
    end
end

local function stepPlant(plant, now)
    local proxy = components.proxy(plant.id)
    local ok, status = false, "適配器找不到主控"
    if proxy then ok, status = pcall(device.status, proxy) end
    if not ok then
        rethrow(status)
        plant.misses = plant.misses + 1
        plant.problem = tostring(status)
        if plant.misses >= lostAfter and not plant.lost then plantLost(plant, now) end
        return
    end
    plant.misses, plant.problem = 0, nil
    if plant.lost then
        plant.lost = false
        addEvent("w", plant.cfg.name .. " 恢復讀取")
    end
    plant.allowed = status.allowed
    for _, name in ipairs(plant.cycle:update(status, now, config.decideAt / 100, config.checkAt / 100)) do
        if name == "start" or name == "adopt" then
            plant.eut = plant.pending and plant.pending.eut or nil --沒算過（接手、暫停調度）時照實際運轉的加總，見 update
            plant.pending = nil
            plant.adopted = name == "adopt"
            plant.counting = true
            for _, unit in ipairs(unitsOf(plant)) do unit.begin = {adopt = name == "adopt"} end
        elseif name == "decide" then
            decide(plant, now)
        elseif name == "check" then
            for _, unit in ipairs(unitsOf(plant)) do unit.checkNow = true end
        else
            if name == "abort" then addEvent("y", plant.cfg.name .. " 本輪中止（斷電或主控被關）") end
            plant.pending, plant.eut = nil, 0
            for _, unit in ipairs(unitsOf(plant)) do unit.ended = true end
        end
    end
end

--開關：確認 OC 設的有沒有生效，沒有就 1 秒後重試一次；和 OC 上次設的不同就是有人（或機器自己）改了
local function watchSwitch(unit, now)
    if unit.want ~= nil then
        if unit.allowed == unit.want then
            unit.expected, unit.want = unit.want, nil
        elseif now - (unit.setAt or 0) >= 1 then
            if unit.tries < 2 then
                setAllowed(unit, unit.want, now)
            else
                addEvent("r", unit.cfg.name .. " 開關設不了")
                unit.expected, unit.want = unit.allowed, nil
            end
        end
        return
    end
    if unit.expected ~= nil and unit.allowed ~= unit.expected and unit.cfg.managed ~= false
        and not unit.cfg.manual and not config.paused then
        markManual(unit, unit.allowed and "被手動開啟" or "被手動停用（或機器自己停機）")
    end
    unit.expected = unit.allowed
end

local function beginRound(unit, plant)
    local previous, adopt = unit.feeder, unit.begin.adopt
    unit.begin, unit.checkNow, unit.lastFailed = nil, nil, false
    unit.running = unit.active
    unit.reading, unit.readAt = nil, nil
    --收尾：T8 的輸出匯流排、沒接著跑的 T6 的最後一片鏡片
    if previous and previous.cleanup and unit.wasRunning and (unit.cfg.tier ~= 6 or not unit.running) then
        unit.cleaning = {feeder = previous, left = 5}
    end
    unit.wasRunning = unit.running
    unit.feeder = nil
    local definition = feeders[unit.cfg.tier]
    if unit.cfg.managed ~= false and (unit.running or definition.prep) then
        unit.feeder = definition.new(paramsFor(unit.cfg.tier), previous, adopt)
    end
    if plant.counting and unit.running then plant.started = (plant.started or 0) + 1 end
end

local function validate(unit, now)
    unit.checkNow = nil
    local reading, feeder = unit.reading, unit.feeder
    if not unit.running or feeder == nil or reading == nil then return end
    noteParallel(unit, reading.parallel)
    local expected, chance = feeder.expected, reading.chance
    if expected == nil or chance == nil then return end
    if chance + 0.5 >= expected then
        unit.fails, unit.lastFailed = 0, false
        return
    end
    unit.fails, unit.lastFailed = unit.fails + 1, true
    local reason = (feeder.reason and feeder:reason()) or (feeder.problem and feeder.problem.detail)
        or ("成功率 " .. math.floor(chance) .. "%，預期 " .. math.floor(expected) .. "%")
    unit.failReason = reason
    addEvent("r", unit.cfg.name .. " 驗收失敗（連續第 " .. unit.fails .. " 輪）：" .. reason)
    if unit.fails >= config.failLimit and not unit.cfg.manual then
        if not config.paused then requestAllowed(unit, false, now) end
        markManual(unit, "連續 " .. unit.fails .. " 輪驗收失敗，已停用")
        unit.fails = 0
    end
end

local function stepContext(unit, plant, now)
    local cycle = plant.cycle
    return {
        now = now, elapsed = cycle:elapsed(), remaining = cycle:remaining(), fraction = cycle.fraction,
        running = unit.running, reading = unit.reading, act = unit.act,
        canFeed = cycle.fraction < config.decideAt / 100, canPrep = cycle.fraction < config.checkAt / 100,
        available = function(key)
            local network = networkAmount(key)
            if network == nil then return nil end
            return network + unit.act.source(key)
        end,
        event = function(color, text) addEvent(color, unit.cfg.name .. " " .. text) end
    }
end

local function stepUnit(unit, now)
    unit.act = unit.act or buildActions(unit)
    local proxy = components.proxy(unit.id)
    if proxy == nil then wiring("適配器找不到單元") end
    local okStatus, status = pcall(device.status, proxy)
    if not okStatus then
        rethrow(status)
        wiring("讀不到單元：" .. tostring(status))
    end
    unit.allowed, unit.active = status.allowed, status.active
    watchSwitch(unit, now)

    local plant = plantOf(unit)
    if plant == nil or plant.lost then return end
    if unit.begin then beginRound(unit, plant) end
    --週期交界：這台已經結束、主控的新一輪還沒看到，等下一秒
    if unit.running and not unit.active and not unit.ended and plant.cycle.fraction >= 0.97 then return end
    if unit.ended or (unit.running and not unit.active) then
        --主控停了，或這台自己中途停了
        if not unit.ended and unit.running then addEvent("y", unit.cfg.name .. " 中途停了") end
        if unit.running and unit.feeder and unit.feeder.cleanup then unit.cleaning = {feeder = unit.feeder, left = 5} end
        unit.ended, unit.running, unit.wasRunning, unit.checkNow = nil, false, false, nil
    end
    if unit.cleaning then
        local cleaning = unit.cleaning
        cleaning.left = cleaning.left - 1
        if cleaning.feeder:cleanup(stepContext(unit, plant, now)) or cleaning.left <= 0 then unit.cleaning = nil end
    end
    local feeder = unit.feeder
    if not plant.cycle.running then return end
    if unit.running then
        local due = unit.readAt == nil or now - unit.readAt >= feeders[unit.cfg.tier].poll
        if due or unit.checkNow or (feeder and feeder.readNow) then
            unit.reading = device.read(proxy)
            unit.reading.fresh = true
            unit.readAt = now
            if unit.reading.linkedAt then unit.linkedAt = unit.reading.linkedAt end
        elseif unit.reading then
            unit.reading.fresh = false
        end
    end
    if feeder then feeder:step(stepContext(unit, plant, now)) end
    if unit.checkNow then validate(unit, now) end
end

local function stepUnitSafely(unit, now)
    local ok, message = pcall(stepUnit, unit, now)
    if ok then
        unit.wiring, unit.failure = nil, nil
        return
    end
    if type(message) == "table" and message.wiring then
        if unit.wiring ~= message.wiring then
            unit.wiring = message.wiring
            addEvent("r", unit.cfg.name .. " 接線：" .. message.wiring)
            --投料做不了就別讓它白耗水；能源倉上限還沒填（剛掃描、還在設定）時不動開關
            local plant = plantOf(unit)
            if plant and plantLimit(plant) and unit.allowed and unit.cfg.managed ~= false and not unit.cfg.manual and not config.paused then
                requestAllowed(unit, false, now)
            end
        end
        return
    end
    rethrow(message)
    if unit.failure ~= tostring(message) then
        unit.failure = tostring(message)
        addEvent("r", unit.cfg.name .. " 錯誤：" .. unit.failure)
    end
end

--------------------------------------------------------------------------------------------------
--回報（每 5 秒；畫面只用這份資料，見 lib/graphics/purificationPanel.lua）
--------------------------------------------------------------------------------------------------

local nextText = {enough = "水足", material = "缺料", water = "缺水", power = "電力", parallel = "並聯未知",
    nolimit = "沒填上限", hold = "維持", manual = "不動", unmanaged = "不動", lost = "主控斷線", blocked = "接線"}

--狀態文字、顏色、關鍵值
local function unitState(unit)
    local feeder, plan = unit.feeder, unit.plan
    if unit.wiring then return "接線", "r", unit.wiring end
    if unit.failure then return "錯誤", "r", unit.failure end
    if unit.cfg.managed == false then return "不管理", "g", "" end
    local problem = feeder and feeder.problem
    local value = feeder and feeder.value or ""
    if problem and problem.level == "r" then return problem.short, "r", problem.detail end
    if unit.lastFailed then return "驗收失敗", "r", (unit.failReason or "") .. " · 連續 " .. unit.fails .. " 輪" end
    if unit.cfg.manual then return "人工", "y", unit.note or value end
    if unit.running then
        if problem then return problem.short, "y", problem.detail end
        return "運轉", "w", value
    end
    if plan and plan.on == false then
        if plan.reason == "enough" then return "閒置", "g", "水已達門檻" end
        if plan.reason == "material" then return "缺料", "r", "缺 " .. tostring(plan.detail) end
        return "跳過", "y", "本輪沒開：" .. (nextText[plan.reason] or plan.reason)
    end
    return "閒置", "g", ""
end

local rank = {r = 3, y = 2, w = 1, g = 0}

local function report()
    local thresholds, parallels = currentThresholds()
    local water = waterLevels()
    local chances = {}
    local data = {paused = config.paused and true or false, events = {}, tiers = {}, plants = {}}
    for tier = 1, 8 do
        data.tiers[tier] = {n = 0, run = 0, on = 0, w = water and math.floor(water[tier]) or nil,
            th = math.floor(thresholds[tier]), p = math.floor(parallels[tier]), eut = 0}
    end
    for _, entry in ipairs(config.units) do
        local unit = units[entry.address]
        local text, color, value = unitState(unit)
        local reading, plan, feeder = unit.reading, unit.plan, unit.feeder
        local tier = data.tiers[entry.tier]
        local willRun = unit.allowed and true or false
        if unit.want ~= nil then willRun = unit.want end
        tier.n = tier.n + 1
        if unit.running then tier.run = tier.run + 1 end
        if willRun then tier.on = tier.on + 1 end
        local parallel = parallelOf(unit)
        if willRun then tier.eut = tier.eut + scheduler.baseEUt[entry.tier] * (parallel or 1) end
        if feeder and feeder.expected then chances[entry.tier] = feeder.expected end
        local reason = plan and nextText[plan.reason] or nil
        if plan and plan.reason == "blocked" then reason = plan.detail end
        if tier.worst == nil or rank[color] > rank[tier.color] then
            tier.worst, tier.color, tier.value, tier.who = text, color, value, entry.name
        end
        if not willRun and reason and tier.why == nil then tier.why = reason end
        local chance = unit.running and reading and reading.chance or nil
        if chance then tier.ch = math.min(tier.ch or 100, math.floor(chance)) end
        data["u|" .. entry.address:sub(1, 8)] = {
            id = entry.address, n = entry.name, t = entry.tier, st = text, c = color, v = value,
            par = parallel and math.floor(parallel) or nil, ch = chance and math.floor(chance) or nil,
            fed = feeder and feeder.fed ~= "" and feeder.fed or nil, f = unit.fails, on = willRun,
            why = not willRun and reason or nil, m = entry.manual and true or nil, run = unit.running and true or nil
        }
    end
    for tier, amount in pairs(scheduler.suggest(parallels, chances)) do data.tiers[tier].adv = amount end
    for _, entry in ipairs(config.plants) do
        local plant = plants[entry.address]
        local limit = plantLimit(plant)
        table.insert(data.plants, {
            n = entry.name, on = plant.cycle.running, p = math.floor(plant.cycle.progress), m = math.floor(plant.cycle.max),
            r = plant.cycle.round, eut = math.floor(plant.eut or 0), lim = tonumber(entry.limit), full = limit ~= nil,
            nx = plant.pending and math.floor(plant.pending.eut) or nil, pr = plant.lost and plant.problem or nil,
            ad = plant.adopted and true or nil
        })
    end
    data.decide = config.decideAt
    if power then data.lsc = math.floor(power.stored / power.capacity * 100 + 0.5) end
    data.reserve = config.reserve
    if stock.fluids == nil then
        data.warn = "讀不到 ME：" .. tostring(stock.problem or "還沒讀到")
    elseif power == nil then
        data.warn = "讀不到電力：不新開單元"
    end
    for i = 1, math.min(8, #events) do
        data.events[i] = {t = events[i].time, c = events[i].color, s = events[i].text}
    end
    return data
end

--------------------------------------------------------------------------------------------------
--模組介面
--------------------------------------------------------------------------------------------------

local problemText = nil

--適配器上的淨水廠機器（{address, kind, tier}），給設定頁的「掃描」
local function scan()
    local found = {}
    for address in component.list("gt_machine", true) do
        local ok, kind, tier = pcall(function() return device.identify(components.proxy(address)) end)
        if not ok then rethrow(kind) elseif kind then table.insert(found, {address = address, kind = kind, tier = tier}) end
    end
    table.sort(found, function(a, b) return a.address < b.address end)
    return found
end

local form = require("modules.tools.purification.form")({
    config = function() return config end,
    changed = function() normalize() sync() save() end,
    scan = scan,
    tierConfig = tierConfig,
    units = units,
    plants = plants,
    unitState = unitState,
    parallelOf = parallelOf,
    plantOf = plantOf,
    event = addEvent,
    suggest = function()
        local _, parallels = currentThresholds()
        return scheduler.suggest(parallels, {70, 80, 100, 100, 99, 90, 100})
    end
})

--設定頁與遠端的請求，見 purification/form.lua
function purification.handle(request)
    return form.handle(request)
end

--遠端（Main、平板）改設定：kind "purification_set"，帶 reply 時把結果送回那台
local registered = nil
local function register()
    local server = context and context:server()
    if server == nil or server.downlink == nil or server.downlink == registered then return end
    registered = server.downlink
    server.downlink.on("purification_set", function(request)
        if type(request) ~= "table" or context == nil then return end
        local ok, result = pcall(form.handle, request)
        if not ok then result = {message = "設定失敗：" .. tostring(result), bad = true} end
        if request.from and request.op == "set" then addEvent("g", tostring(request.from) .. " 改了淨水廠設定") end
        if type(request.reply) == "string" then
            result.host, result.seq = require("lib.utils.hostname").get(), request.seq
            server.downlink.request(request.reply, "purification_result", result)
        end
        require("lib.utils.report").soon()
    end)
end

function purification.init(ctx)
    config, saveConfig = ctx:config("purificationConfig", defaults)
    context = ctx
    normalize()
    sync()
end

function purification.stop()
    context = nil
end

function purification.update(ctx, now)
    register()
    if ctx:throttle("network", 5) then
        readNetwork(now)
        readPower()
    end
    problemText = nil
    for _, entry in ipairs(config.plants) do
        local plant = plants[entry.address]
        local ok, message = pcall(stepPlant, plant, now)
        if not ok then
            rethrow(message)
            problemText = plant.cfg.name .. "：" .. tostring(message)
        end
    end
    for _, entry in ipairs(config.units) do
        --搬流體時電腦會停住，每台都用當下的時間
        stepUnitSafely(units[entry.address], computer.uptime())
    end
    for _, entry in ipairs(config.plants) do
        local plant = plants[entry.address]
        if plant.counting then
            plant.counting = nil
            if plant.eut == nil then
                plant.eut = 0
                for _, unit in ipairs(unitsOf(plant)) do
                    if unit.running then
                        local parallel = unit.reading and unit.reading.parallel or parallelOf(unit) or 1
                        plant.eut = plant.eut + scheduler.baseEUt[unit.cfg.tier] * parallel
                    end
                end
            end
            addEvent("w", (#config.plants > 1 and (plant.cfg.name .. " ") or "") .. "第 " .. plant.cycle.round .. " 輪" ..
                (plant.adopted and "接手" or "開始") .. "：" .. (plant.started or 0) .. " 台運轉")
            plant.started = nil
        end
    end
    if ctx:throttle("publish", 5) then ctx:publish(report()) end
end

--單元與主控的問題顯示在面板；這裡只報會讓整個模組沒作用的
function purification.getProblem()
    return problemText
end

function purification.getStatus()
    if #config.plants == 0 then return "待設定", "還沒有主控：按「開啟畫面」，在設定裡掃描適配器。", 0xFFC940 end
    for _, plant in pairs(plants) do
        if plant.lost then return "主控斷線", "讀不到主控，已停止調度並停用 T3～T8。", 0xFF5A5A end
    end
    if config.paused then return "只投料", "調度暫停中：只投料，不改任何開關。", 0xFFC940 end
    for _, plant in pairs(plants) do
        if plantLimit(plant) == nil then return "未填上限", "主控的能源倉上限還沒填，不會自動開單元；投料照做。", 0xFFC940 end
    end
    return nil
end

--------------------------------------------------------------------------------------------------
--畫面
--------------------------------------------------------------------------------------------------

local function openEditor()
    require("modules.tools.purification.editor").open(nil, nil)
end

function purification.windowButton()
    return {name = "淨水廠設定", func = openEditor}
end

local pages = {}
function purification.configure(x, y, gui, graphics, renderer, page)
    pages = {}
    local gpu = graphics.context().gpu
    gpu.setActiveBuffer(page)
    local lines = {
        "主控 " .. #config.plants .. " 台、單元 " .. #config.units .. " 台" .. (config.paused and "，調度暫停中（只投料）" or ""),
        "所有設定在「淨水廠設定」畫面，改了立刻存檔，從下一個決定點生效。",
        "Main 或平板：在淨水廠監控面板點一下畫面，按「淨水廠設定」。"
    }
    for i, line in ipairs(lines) do
        graphics.text(3, 2 * (y + 1 + i) - 1, line, i == 1 and gui.primaryColor() or gui.borderColor())
    end
    gpu.setActiveBuffer(0)
    table.insert(pages, gui.smallButton(x + 2, y + 6, "開啟淨水廠設定", function()
        local ok, message = pcall(openEditor)
        if not ok then
            rethrow(message)
            require("core.runtime").markError(moduleName, "設定畫面打不開：" .. tostring(message))
        end
    end))
    return pages
end

return purification
