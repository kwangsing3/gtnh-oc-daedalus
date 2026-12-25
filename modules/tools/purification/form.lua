--淨水廠設定頁的內容（在跑模組的那台產生，畫面在 editor.lua；本機直接呼叫，遠端經 purification_set）。
--  local form = require("modules.tools.purification.form")(shared)     shared 見 modules/tools/purification.lua
--  form.handle(request) -> result
--    {op = "page", page}              -> {page, title, rows, message, bad}
--    {op = "set", page, id, value}    -> 改設定、立刻存檔，回傳改好的那一頁
--    {op = "choices", page, id}       -> {page, id, title, choices = {{v = 值, l = 文字}}}
--  列：{k = 種類, id, l = 標籤, v = 值, s = 顯示文字, min, max, c = 顏色}
--    k："number"、"string"、"toggle"、"choice"（點了才要選項）、"action"（c = "r" 要按兩次）、"page"（id = 頁）、"text"
--一頁的內容經 modem 送，要在 7000 位元組內：列與選項都只放短字串。
local component = require("component")
local transposers = require("lib.utils.transposers")
local components = require("core.components")
local transfer = require("lib.components.transposerFeed")
local materials = require("modules.tools.purification.materials")

local maxChoices = 60
local ozoneLevels = {128000, 256000, 512000, 1024000}

return function(shared)
local form = {}

local function short(address) return tostring(address):sub(1, 8) end

local function findEntry(list, address)
    for index, entry in ipairs(list) do
        if entry.address == address then return entry, index end
    end
    return nil
end

local function plantName(address)
    local entry = findEntry(shared.config().plants, address)
    return entry and entry.name or "（無）"
end

local function sideName(address, side)
    if side == nil then return "（未選）" end
    local ok, name = pcall(transposers.inventoryName, address, side)
    return transposers.sideLabels[side] .. " " .. (ok and name and tostring(name):match("([^%.]+)$") or "")
end

--這種原料的來源面（第一台有設好的單元），給「原料名稱」挑東西用
local function eachSource(key, fn)
    local entry = materials.byKey[key]
    for _, unit in ipairs(shared.config().units) do
        if unit.tier == entry.tier or (key == "coolant" and unit.tier == 7) then
            for _, routeKey in ipairs(materials.routeKeys(unit.tier, key)) do
                local saved = unit.routes[routeKey]
                local proxy = saved and saved.transposer and saved.from and components.proxy(saved.transposer)
                if proxy then fn(proxy, saved.from) end
            end
        end
    end
end

--------------------------------------------------------------------------------------------------
--各頁
--------------------------------------------------------------------------------------------------
local pages = {}

function pages.main()
    local config = shared.config()
    local rows = {
        {k = "toggle", id = "paused", l = "暫停調度（只投料）", v = config.paused and true or false},
        {k = "page", id = "tiers", l = "各級門檻與加水"},
        {k = "page", id = "params", l = "週期、電力與投料參數"},
        {k = "page", id = "materials", l = "原料名稱"},
        {k = "action", id = "scan", l = "掃描適配器", s = "掃描"}
    }
    for _, entry in ipairs(config.plants) do
        local limit = tonumber(entry.limit)
        table.insert(rows, {k = "page", id = "plant|" .. entry.address, l = "主控 " .. entry.name,
            s = limit and limit > 0 and "" or "未填能源倉上限", c = "y"})
    end
    for _, entry in ipairs(config.units) do
        local unit = shared.units[entry.address]
        local text, color = "", "g"
        if unit then text, color = shared.unitState(unit) end
        table.insert(rows, {k = "page", id = "unit|" .. entry.address, l = entry.name, s = text, c = color})
    end
    return "淨水廠設定", rows
end

function pages.tiers()
    local rows, suggested = {}, shared.suggest()
    for tier = 1, 8 do
        local entry = shared.tierConfig(tier)
        table.insert(rows, {k = "number", id = "minimum|" .. tier, v = entry.minimum, min = 0, max = 2000000000,
            l = "T" .. tier .. " " .. materials.tierNames[tier] .. " 最低水量 L",
            s = suggested[tier] and ("建議並聯 " .. suggested[tier]) or nil})
        if tier ~= 4 and tier ~= 7 and tier ~= 8 then
            table.insert(rows, {k = "toggle", id = "boost|" .. tier, l = "T" .. tier .. " 有接加水", v = entry.boost and true or false})
        end
    end
    return "各級門檻與加水", rows
end

function pages.params()
    local config = shared.config()
    return "週期、電力與投料參數", {
        {k = "number", id = "multiplier", l = "保供倍數（下一級幾輪的用水）", v = config.multiplier, min = 1, max = 100},
        {k = "number", id = "reserve", l = "LSC 保留 %", v = config.reserve, min = 0, max = 95},
        {k = "number", id = "decideAt", l = "決定點 %", v = config.decideAt, min = 50, max = 93},
        {k = "number", id = "checkAt", l = "驗收點 %", v = config.checkAt, min = 94, max = 98},
        {k = "number", id = "failLimit", l = "連續幾輪失敗就停用", v = config.failLimit, min = 1, max = 20},
        {k = "choice", id = "ozone", l = "T2 臭氧檔位 L", s = tostring(config.ozone)},
        {k = "choice", id = "pac", l = "T3 PAC 目標 L", s = tostring(config.pac)},
        {k = "number", id = "heatCycles", l = "T5 加熱循環次數", v = config.heatCycles, min = 1, max = 4},
        {k = "number", id = "catalystWait", l = "T8 每顆觸媒等幾秒", v = config.catalystWait, min = 1, max = 5},
        {k = "text", l = "改了從下一輪生效；T3 有接加水時最多送 800,000 L。"}
    }
end

function pages.materials()
    local config, rows = shared.config(), {}
    for _, entry in ipairs(materials.list) do
        local own = config.materials[entry.key]
        local text, color = "預設", nil
        if own then
            text = own.label or own.name
        elseif entry.kind == "item" and entry.item == nil then
            text, color = "未設定", "y"
        end
        table.insert(rows, {k = "choice", id = "material|" .. entry.key, l = "T" .. entry.tier .. " " .. entry.label, s = text, c = color})
    end
    return "原料名稱（從該級的 ME 介面挑）", rows
end

function pages.plant(address)
    local entry = findEntry(shared.config().plants, address)
    if entry == nil then return nil end
    return "主控 " .. entry.name, {
        {k = "string", id = "name", l = "名稱", v = entry.name},
        {k = "number", id = "limit", l = "能源倉上限 EU/t（全部能源倉合計）", v = tonumber(entry.limit) or 0, min = 0, max = 2000000000},
        {k = "text", l = "0 = 沒填：不自動開任何單元，也不動它們的開關。"},
        {k = "number", id = "utilization", l = "能源倉利用率 %", v = entry.utilization or 90, min = 1, max = 100},
        {k = "text", l = "適配器元件 " .. address},
        {k = "action", id = "remove", l = "從清單移除", s = "移除", c = "r"}
    }
end

function pages.unit(address)
    local config = shared.config()
    local entry = findEntry(config.units, address)
    if entry == nil then return nil end
    local unit = shared.units[address]
    local state, color, value = shared.unitState(unit)
    local owner = shared.plantOf(unit)
    local rows = {
        {k = "text", l = "狀態：" .. state .. (value ~= "" and ("，" .. tostring(value)) or ""), c = color},
        {k = "string", id = "name", l = "名稱", v = entry.name},
        {k = "choice", id = "plant", l = "所屬主控", s = owner and owner.cfg.name or "（未選）", c = owner == nil and "y" or nil},
        {k = "toggle", id = "managed", l = "自動管理（調度與投料）", v = entry.managed ~= false},
        {k = "toggle", id = "manual", l = "人工（調度不碰開關）", v = entry.manual and true or false},
        {k = "number", id = "parallel", l = "並聯（還沒讀到時用）", v = tonumber(entry.parallel) or 0, min = 0, max = 1000000,
            s = "目前採用 " .. tostring(shared.parallelOf(unit) or "未知")}
    }
    for _, route in ipairs(materials.routes[entry.tier]) do
        local saved = entry.routes[route.key] or {}
        local note, noteColor = nil, nil
        local proxy = saved.transposer and components.proxy(saved.transposer)
        if saved.transposer and proxy == nil then
            note, noteColor = short(saved.transposer) .. " 找不到", "r"
        elseif proxy then
            local ok, rate = pcall(transfer.rate, proxy)
            note = short(saved.transposer) .. (ok and (" " .. math.floor(rate) .. " L/s") or "")
            --T2 一輪最多 1,024,000 L、T3 900,000 L，搬的時候整台電腦停住：預設速率 16,000 時兩級加起來超過一輪
            if ok and (entry.tier == 2 or entry.tier == 3) and rate < 32000 then noteColor = "r" end
        end
        table.insert(rows, {k = "choice", id = "transposer|" .. route.key, c = noteColor or (not route.optional and note == nil and "y" or nil),
            l = route.label .. " 轉運器" .. (route.optional and "（可不接）" or ""), s = note or "（未選）"})
        if saved.transposer then
            table.insert(rows, {k = "choice", id = "from|" .. route.key, l = "  從：" .. route.from, s = sideName(saved.transposer, saved.from),
                c = saved.from == nil and "y" or nil})
            table.insert(rows, {k = "choice", id = "to|" .. route.key, l = "  到：" .. route.to, s = sideName(saved.transposer, saved.to),
                c = saved.to == nil and "y" or nil})
        end
    end
    if entry.tier == 6 then
        table.insert(rows, {k = "action", id = "lenses", l = "介面裡 9 片照順序放好後", s = "讀取鏡片"})
    end
    table.insert(rows, {k = "action", id = "remove", l = "從清單移除（" .. short(address) .. "）", s = "移除", c = "r"})
    return "T" .. entry.tier .. " " .. materials.tierNames[entry.tier] .. "：" .. entry.name, rows
end

--------------------------------------------------------------------------------------------------
--改設定
--------------------------------------------------------------------------------------------------

local function bounded(value, low, high)
    value = tonumber(value)
    if value == nil then error("要填數字", 0) end
    return math.max(low, math.min(high, math.floor(value)))
end

local function cleanName(value, fallback)
    value = tostring(value or ""):gsub("^%s+", ""):gsub("%s+$", "")
    return value ~= "" and value:sub(1, 48) or fallback
end

--把適配器上還不在清單裡的淨水廠機器加進來
local function scan()
    local config, added = shared.config(), 0
    local found = shared.scan()
    for _, machine in ipairs(found) do
        if machine.kind == "plant" and not findEntry(config.plants, machine.address) then
            table.insert(config.plants, {address = machine.address, utilization = 90,
                name = string.char(65 + #config.plants % 26)})
            added = added + 1
        elseif machine.kind == "unit" and not findEntry(config.units, machine.address) then
            local same = 1
            for _, entry in ipairs(config.units) do
                if entry.tier == machine.tier then same = same + 1 end
            end
            table.insert(config.units, {address = machine.address, tier = machine.tier, managed = true, routes = {},
                name = "T" .. machine.tier .. "-" .. same})
            added = added + 1
        end
    end
    table.sort(config.units, function(a, b)
        if a.tier ~= b.tier then return a.tier < b.tier end
        return a.name < b.name
    end)
    return "找到 " .. #found .. " 台淨水廠機器，新增 " .. added .. " 台"
end

--T6：介面裡照格子順序的前 9 種不同鏡片
local function readLenses(entry)
    local saved = entry.routes.main or {}
    local proxy = saved.transposer and saved.from and components.proxy(saved.transposer)
    if proxy == nil then error("先選好轉運器和 ME 介面那一面", 0) end
    local stacks = transfer.items(proxy, saved.from)
    if #stacks ~= 9 then error("介面裡要剛好 9 格鏡片，現在有 " .. #stacks .. " 格", 0) end
    local seen = {}
    for _, stack in ipairs(stacks) do
        local id = stack.name .. "|" .. stack.damage
        if seen[id] then error("有兩格是同一種鏡片：" .. stack.label, 0) end
        seen[id] = true
    end
    for i, stack in ipairs(stacks) do
        shared.config().materials["lens" .. i] = {name = stack.name, damage = stack.damage, label = stack.label}
    end
    return "已照格子順序記下 9 片鏡片，請核對「原料名稱」"
end

local function setMain(id, value)
    local config = shared.config()
    if id == "paused" then
        config.paused = value and true or false
        shared.event("y", config.paused and "調度暫停，只投料" or "調度恢復")
    elseif id == "scan" then
        return scan()
    end
end

local function setTier(id, value)
    local field, tier = tostring(id):match("^(%a+)|(%d)$")
    local entry = shared.tierConfig(tonumber(tier))
    if field == "minimum" then entry.minimum = bounded(value, 0, 2000000000) end
    if field == "boost" then entry.boost = value and true or false end
end

local limits = {multiplier = {1, 100}, reserve = {0, 95}, decideAt = {50, 93}, checkAt = {94, 98}, failLimit = {1, 20},
    heatCycles = {1, 4}, catalystWait = {1, 5}, ozone = {128000, 1024000}, pac = {100000, 900000}}
local function setParam(id, value)
    local limit = limits[id]
    if limit then shared.config()[id] = bounded(value, limit[1], limit[2]) end
end

local function setMaterial(id, value)
    local key = tostring(id):match("^material|(.+)$")
    if materials.byKey[key] == nil then return end
    --value：false = 用預設，否則 {name, damage, label}
    shared.config().materials[key] = type(value) == "table" and value.name and
        {name = tostring(value.name), damage = tonumber(value.damage), label = value.label} or nil
end

local function setPlant(address, id, value)
    local config = shared.config()
    local entry, index = findEntry(config.plants, address)
    if entry == nil then error("這台主控已經不在清單", 0) end
    if id == "name" then entry.name = cleanName(value, entry.name) end
    if id == "limit" then entry.limit = bounded(value, 0, 2000000000) end
    if id == "utilization" then entry.utilization = bounded(value, 1, 100) end
    if id == "remove" then
        table.remove(config.plants, index)
        return "已移除 " .. entry.name, "main"
    end
end

local function setUnit(address, id, value)
    local config = shared.config()
    local entry, index = findEntry(config.units, address)
    if entry == nil then error("這台單元已經不在清單", 0) end
    local field, route = tostring(id):match("^(%a+)|(%a+)$")
    if field then
        local saved = entry.routes[route] or {}
        entry.routes[route] = saved
        if field == "transposer" then
            saved.transposer, saved.from, saved.to = value or nil, nil, nil
            if not value then entry.routes[route] = nil end
        elseif field == "from" or field == "to" then
            saved[field] = tonumber(value)
        end
    elseif id == "name" then
        entry.name = cleanName(value, entry.name)
    elseif id == "plant" then
        entry.plant = value or nil
    elseif id == "managed" then
        entry.managed = value and true or false
        shared.event("w", entry.name .. (entry.managed and " 改為自動管理" or " 不管理"))
    elseif id == "manual" then
        entry.manual = value and true or nil
        --交回自動：失敗次數歸零，以現在的開關當基準，下一個決定點重新判斷
        local unit = shared.units[address]
        unit.fails, unit.lastFailed, unit.note = 0, false, value and "在設定改的" or nil
        unit.expected, unit.want = nil, nil
        shared.event("w", entry.name .. (value and " 改為人工" or " 交回自動"))
    elseif id == "parallel" then
        entry.parallel = bounded(value, 0, 1000000)
    elseif id == "lenses" then
        return readLenses(entry)
    elseif id == "remove" then
        table.remove(config.units, index)
        return "已移除 " .. entry.name, "main"
    end
end

--------------------------------------------------------------------------------------------------
--選項
--------------------------------------------------------------------------------------------------

local function sideChoices(address)
    local list = {}
    for side = 0, 5 do table.insert(list, {v = side, l = sideName(address, side)}) end
    return list
end

local function materialChoices(key)
    local entry, list, seen = materials.byKey[key], {{v = false, l = "用預設"}}, {}
    eachSource(key, function(proxy, side)
        local found = entry.kind == "fluid" and transfer.fluids(proxy, side) or transfer.items(proxy, side)
        for _, thing in ipairs(found) do
            local id = thing.name .. "|" .. tostring(thing.damage)
            if not seen[id] then
                seen[id] = true
                table.insert(list, {v = {name = thing.name, damage = thing.damage, label = thing.label},
                    l = thing.label .. "（" .. (thing.damage and (thing.name:match("([^:]+)$") .. ":" .. thing.damage) or thing.name) .. "）"})
            end
        end
    end)
    return list
end

local function choices(page, id)
    local address = tostring(page):match("^unit|(.+)$")
    if id == "ozone" then
        local list = {}
        for _, amount in ipairs(ozoneLevels) do table.insert(list, {v = amount, l = amount .. " L"}) end
        return "T2 臭氧檔位", list
    elseif id == "pac" then
        local list = {}
        for i = 9, 1, -1 do table.insert(list, {v = i * 100000, l = i .. "00,000 L"}) end
        return "T3 PAC 目標", list
    elseif tostring(id):match("^material|") then
        local key = id:match("^material|(.+)$")
        return materials.byKey[key].label .. "：介面裡的東西", materialChoices(key)
    elseif address and id == "plant" then
        local list = {{v = false, l = "（自動：只有一台主控時）"}}
        for _, entry in ipairs(shared.config().plants) do table.insert(list, {v = entry.address, l = plantName(entry.address)}) end
        return "所屬主控", list
    elseif address then
        local entry = findEntry(shared.config().units, address)
        local field, route = tostring(id):match("^(%a+)|(%a+)$")
        if entry and field == "transposer" then
            local list = {{v = false, l = "（不接）"}}
            for transposer in component.list("transposer", true) do
                local near = {}
                for side = 0, 5 do
                    local ok, name = pcall(transposers.inventoryName, transposer, side)
                    if ok and name then
                        table.insert(near, transposers.sideLabels[side] .. " " .. tostring(name):match("([^%.]+)$"):sub(1, 24))
                    end
                end
                table.insert(list, {v = transposer, l = short(transposer) .. "  " .. table.concat(near, "、")})
            end
            return "選轉運器", list
        elseif entry and entry.routes[route] and entry.routes[route].transposer then
            return field == "from" and "從哪一面拿" or "放到哪一面", sideChoices(entry.routes[route].transposer)
        end
    end
    return "選項", {}
end

--------------------------------------------------------------------------------------------------

local function buildPage(page)
    local kind, address = tostring(page or "main"):match("^(%a+)|(.+)$")
    local title, rows
    if kind == "plant" or kind == "unit" then
        title, rows = pages[kind](address)
    elseif pages[page] and page ~= "plant" and page ~= "unit" then
        title, rows = pages[page]()
    end
    if title == nil then
        page = "main"
        title, rows = pages.main()
    end
    return {page = page, title = title, rows = rows}
end

local function apply(page, id, value)
    local kind, address = tostring(page):match("^(%a+)|(.+)$")
    if kind == "plant" then return setPlant(address, id, value) end
    if kind == "unit" then return setUnit(address, id, value) end
    if page == "tiers" then return setTier(id, value) end
    if page == "params" then return setParam(id, value) end
    if page == "materials" then return setMaterial(id, value) end
    return setMain(id, value)
end

local function guard(fn, ...)
    local result = table.pack(pcall(fn, ...))
    if not result[1] and tostring(result[2]):find("interrupted", 1, true) then error(result[2], 0) end
    return table.unpack(result, 1, result.n)
end

function form.handle(request)
    local page = request.page or "main"
    if request.op == "choices" then
        local ok, title, list = guard(choices, page, request.id)
        if not ok then return {page = page, message = "讀不到選項：" .. tostring(title), bad = true} end
        while #list > maxChoices do table.remove(list) end
        return {page = page, id = request.id, title = title, choices = list}
    end
    local message, bad = nil, nil
    if request.op == "set" then
        local ok, text, nextPage = guard(apply, page, request.id, request.value)
        if ok then
            message, page = text or "已存檔", nextPage or page
            local okSave, reason = guard(shared.changed)
            if not okSave then message, bad = tostring(reason), true end
        else
            message, bad = tostring(text), true
        end
    end
    local ok, result = guard(buildPage, page)
    if not ok then return {page = page, title = "設定", rows = {}, message = tostring(result), bad = true} end
    result.message, result.bad = message, bad
    return result
end

return form
end
