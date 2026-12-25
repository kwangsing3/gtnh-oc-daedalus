--淨水廠的調度（純邏輯，不碰元件）：每輪決定點算一次，決定一台主控的每台單元下一輪開不開。
--規格：T1 → T8 依序；ME 裡這一級的水低於門檻才開；同級依並聯大到小逐台過「人工、原料、上一級水、電力」。
--
--  scheduler.plan(input) -> {units = {[id] = {on, reason, detail, eut}}, eut, energy, water, material}
--  input:
--    plant           要決定的主控 id
--    units           全部單元 {id, name, tier, plant, managed, manual, allowed, parallel（未知 nil）,
--                    blocked（不能開的原因）, needs = {{key, label, amount, own}}}；own = 這台自己已備好的量
--    water           {[級] = L}；nil = 讀不到 ME
--    stock           {[原料] = 量}（沒有的鍵當作 0）
--    thresholds      scheduler.thresholds() 的結果
--    limit           這台主控可用的 EU/t（已乘利用率）；nil = 沒填
--    power           {stored, capacity}；nil = 讀不到
--    reserve         LSC 保留比例 0～1
--    committed       其他主控已承諾的 {energy, water = {[級]}, material = {[原料]}}
--  on = nil 表示不要動它的開關。reason：on、enough 水足、material 缺料、water 缺水、power 電力、manual 人工、
--  unmanaged 不管理、nolimit 沒填能源倉上限、parallel 並聯未知、hold 維持（讀不到 ME 或電力）、blocked
--  scheduler.thresholds(units, minimum, multiplier) -> {[級] = L}, {[級] = 並聯合計}
--  scheduler.suggest(parallels, chances) -> {[級] = 建議並聯}（只顯示）
local scheduler = {}

scheduler.cycleTicks = 2400
--每並聯的基礎 EU/t（LuV、LuV、ZPM、ZPM、UV、UV、UHV、UEV）
scheduler.baseEUt = {30720, 30720, 122880, 122880, 491520, 491520, 1966080, 7864320}
local waterPerParallel = 1000

--門檻(k) = max(自己設的, 保供倍數 × 下一級並聯合計 × 1,000 L)；T8 只看自己設的
function scheduler.thresholds(units, minimum, multiplier)
    local parallels, thresholds = {}, {}
    for tier = 1, 9 do parallels[tier] = 0 end
    for _, unit in ipairs(units) do
        if unit.managed then parallels[unit.tier] = parallels[unit.tier] + (unit.parallel or 0) end
    end
    for tier = 1, 8 do
        thresholds[tier] = math.max(tonumber(minimum[tier]) or 0,
            tier < 8 and multiplier * parallels[tier + 1] * waterPerParallel or 0)
    end
    return thresholds, parallels
end

--P(k) = 進位(P(k+1) × 1,000 ÷ (900 × 預期成功率 k))
function scheduler.suggest(parallels, chances)
    local result = {}
    for tier = 1, 7 do
        local nextOne = parallels[tier + 1] or 0
        if nextOne > 0 then result[tier] = math.ceil(nextOne * 1000 / (900 * (chances[tier] or 100) / 100) - 1e-9) end
    end
    return result
end

function scheduler.plan(input)
    local plan = {units = {}, eut = 0, energy = 0, water = {}, material = {}}
    local committed = input.committed or {}
    local otherWater, otherMaterial = committed.water or {}, committed.material or {}
    local budget = nil
    if input.power then
        budget = input.power.stored - input.power.capacity * input.reserve - (committed.energy or 0)
    end

    local function waterLeft(tier)
        return (input.water and input.water[tier] or 0) - (otherWater[tier] or 0) - (plan.water[tier] or 0)
    end
    local function commit(unit)
        local eut = scheduler.baseEUt[unit.tier] * (unit.parallel or 1)
        plan.eut = plan.eut + eut
        plan.energy = plan.energy + eut * scheduler.cycleTicks
        if unit.tier > 1 then
            local from = unit.tier - 1
            local amount = math.min((unit.parallel or 1) * waterPerParallel, math.max(0, waterLeft(from)))
            plan.water[from] = (plan.water[from] or 0) + amount
        end
        for _, need in ipairs(unit.needs or {}) do
            local taken = math.max(0, need.amount - (need.own or 0))
            plan.material[need.key] = (plan.material[need.key] or 0) + taken
        end
        return eut
    end

    local mine = {}
    for tier = 1, 8 do mine[tier] = {} end
    for _, unit in ipairs(input.units) do
        if unit.plant == input.plant then table.insert(mine[unit.tier], unit) end
    end

    --人工、不管理的單元開關不動；開著的下一輪照樣會用電用水，先扣掉
    for tier = 1, 8 do
        for _, unit in ipairs(mine[tier]) do
            if unit.manual or not unit.managed then
                plan.units[unit.id] = {on = nil, reason = unit.managed and "manual" or "unmanaged"}
                if unit.allowed then plan.units[unit.id].eut = commit(unit) end
            end
        end
    end

    local function gate(unit)
        for _, need in ipairs(unit.needs or {}) do
            local have = (input.stock[need.key] or 0) - (otherMaterial[need.key] or 0) - (plan.material[need.key] or 0)
            if math.max(0, have) + (need.own or 0) < need.amount then return "material", need.label end
        end
        if unit.tier > 1 and waterLeft(unit.tier - 1) < waterPerParallel then return "water" end
        local eut = scheduler.baseEUt[unit.tier] * unit.parallel
        if plan.eut + eut > input.limit then return "power", "能源倉上限" end
        if plan.energy + eut * scheduler.cycleTicks > budget then return "power", "LSC 儲電" end
        return nil
    end

    for tier = 1, 8 do
        local list = mine[tier]
        table.sort(list, function(a, b)
            local pa, pb = a.parallel or 0, b.parallel or 0
            if pa ~= pb then return pa > pb end
            return tostring(a.name) < tostring(b.name)
        end)
        for _, unit in ipairs(list) do
            if plan.units[unit.id] == nil then
                local result = {}
                plan.units[unit.id] = result
                if input.limit == nil then
                    result.reason = "nolimit"
                elseif unit.blocked then
                    result.on, result.reason, result.detail = false, "blocked", unit.blocked
                elseif input.water == nil then
                    result.reason, result.detail = "hold", "讀不到 ME"
                    if unit.allowed then result.eut = commit(unit) end
                elseif (input.water[tier] or 0) >= input.thresholds[tier] then
                    result.on, result.reason = false, "enough"
                elseif budget == nil then
                    result.reason, result.detail = "hold", "讀不到電力"
                    if unit.allowed then result.eut = commit(unit) end
                elseif unit.parallel == nil then
                    result.on, result.reason = false, "parallel"
                else
                    local reason, detail = gate(unit)
                    if reason then
                        result.on, result.reason, result.detail = false, reason, detail
                    else
                        result.on, result.reason = true, "on"
                        result.eut = commit(unit)
                    end
                end
            end
        end
    end
    return plan
end

return scheduler
