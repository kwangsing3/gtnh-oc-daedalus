-- 自動補貨的物品鍵（存檔 stockingLevels、autostockerItems、樣板清單與回報都用它）：
--   新格式 "英文名稱|damage|內部名稱"（v1.94 起，內部名稱例如 gregtech:gt.metaitem.01）
--   舊格式 "英文名稱|damage"：同名的樣板分不出來，開機時由 autostocker.lua 查一次內部名稱轉成新格式。
-- 第一段一直是英文名稱，所以只取名稱的地方（getName、中文名稱、型態分類）不用改。
local itemKey = {}

-- 回傳 英文名稱, damage（數字或 nil）, 內部名稱（舊格式為 nil）
function itemKey.parse(key)
    if type(key) ~= "string" then return nil end
    local label, damage, name = string.match(key, "^(.*)|(%-?%d+)|([^|]*:[^|]*)$")
    if label ~= nil then return label, tonumber(damage), name end
    label, damage = string.match(key, "^(.*)|(%-?%d+)$")
    if label ~= nil then return label, tonumber(damage), nil end
    return key, nil, nil
end

function itemKey.make(label, damage, name)
    local key = tostring(label) .. "|" .. tostring(math.floor(tonumber(damage) or 0))
    if type(name) == "string" and name:find(":", 1, true) and not name:find("|", 1, true) then
        key = key .. "|" .. name
    end
    return key
end

function itemKey.isLegacy(key)
    local label, damage, name = itemKey.parse(key)
    return label ~= nil and damage ~= nil and name == nil
end

-- 物品表（getStack、finalOutput、CPU 的物品清單）是不是這個鍵的物品：
-- 新格式比內部名稱＋damage（物品表沒有 name 時退回比英文名稱）；舊格式比英文名稱＋damage。
-- damage 有一邊讀不到就不比。
function itemKey.matches(stack, key)
    if type(stack) ~= "table" then return false end
    local label, damage, name = itemKey.parse(key)
    if name ~= nil and stack.name ~= nil then
        if stack.name ~= name then return false end
    elseif stack.label ~= label then
        return false
    end
    return damage == nil or stack.damage == nil or tonumber(stack.damage) == damage
end

return itemKey
