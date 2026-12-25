--淨水廠投料用的原料與每級的轉運器路徑（資料表，純邏輯）。
--流體名稱照 GT5U 5.09.54.277 原始碼推得（材料名稱轉小寫；熔融是 molten.、電漿是 plasma. 開頭），
--物品是 metaitem 的編號；都還沒在遊戲內 dump。名稱不對時在淨水廠設定的「原料名稱」從介面裡挑，
--存在 purificationConfig.materials[原料] = {name[, damage, label]}，優先於這裡的預設。
--鏡片沒有預設：把 9 片依順序放進 T6 那個介面，在單元設定按「讀取鏡片」。
local materials = {}

local item01, item03 = "gregtech:gt.metaitem.01", "gregtech:gt.metaitem.03"

--順序就是設定頁「原料名稱」的順序
materials.list = {
    {key = "filter", label = "活性碳濾網", tier = 1, kind = "item", item = {name = item03, damage = 32233}},
    {key = "ozone", label = "臭氧", tier = 2, kind = "fluid", names = {"ozone"}},
    {key = "pac", label = "聚合氯化鋁", tier = 3, kind = "fluid", names = {"polyaluminiumchloride"}},
    {key = "base", label = "氫氧化鈉粉", tier = 4, kind = "item", item = {name = item01, damage = 2685}},
    {key = "acid", label = "鹽酸", tier = 4, kind = "fluid", names = {"hydrochloricacid_gt5u"}},
    {key = "plasma", label = "氦電漿", tier = 5, kind = "fluid", names = {"plasma.helium"}},
    {key = "coolant", label = "超級冷卻液", tier = 5, kind = "fluid", names = {"supercoolant"}},
    {key = "lens1", label = "鏡片 1 奧金", tier = 6, kind = "item"},
    {key = "lens2", label = "鏡片 2 琥珀", tier = 6, kind = "item"},
    {key = "lens3", label = "鏡片 3 風之", tier = 6, kind = "item"},
    {key = "lens4", label = "鏡片 4 綠寶石", tier = 6, kind = "item"},
    {key = "lens5", label = "鏡片 5 魔力鑽石", tier = 6, kind = "item"},
    {key = "lens6", label = "鏡片 6 藍黃玉", tier = 6, kind = "item"},
    {key = "lens7", label = "鏡片 7 紫水晶", tier = 6, kind = "item"},
    {key = "lens8", label = "鏡片 8 氟電氣石", tier = 6, kind = "item"},
    {key = "lens9", label = "鏡片 9 二鋰", tier = 6, kind = "item"},
    {key = "helium", label = "氦", tier = 7, kind = "fluid", names = {"helium"}},
    {key = "neon", label = "氖", tier = 7, kind = "fluid", names = {"neon"}},
    {key = "krypton", label = "氪", tier = 7, kind = "fluid", names = {"krypton"}},
    {key = "xenon", label = "氙", tier = 7, kind = "fluid", names = {"xenon"}},
    --UV～UMV 的超導基底都可以（倍率 1～2），介面裡有哪種就用哪種
    {key = "superconductor", label = "熔融超導基底", tier = 7, kind = "fluid", names = {
        "molten.longasssuperconductornameforuvwire", "molten.longasssuperconductornameforuhvwire",
        "molten.superconductoruevbase", "molten.superconductoruivbase", "molten.superconductorumvbase"}},
    {key = "neutronium", label = "熔融中子", tier = 7, kind = "fluid", names = {"molten.neutronium"}},
    {key = "up", label = "上夸克觸媒", tier = 8, kind = "item", item = {name = item03, damage = 32235}},
    {key = "down", label = "下夸克觸媒", tier = 8, kind = "item", item = {name = item03, damage = 32236}},
    {key = "strange", label = "奇夸克觸媒", tier = 8, kind = "item", item = {name = item03, damage = 32237}},
    {key = "charm", label = "魅夸克觸媒", tier = 8, kind = "item", item = {name = item03, damage = 32238}},
    {key = "bottom", label = "底夸克觸媒", tier = 8, kind = "item", item = {name = item03, damage = 32239}},
    {key = "top", label = "頂夸克觸媒", tier = 8, kind = "item", item = {name = item03, damage = 32240}},
    {key = "infinity", label = "熔融無盡", tier = 8, kind = "fluid", names = {"molten.infinity"}}
}

materials.byKey = {}
for _, entry in ipairs(materials.list) do materials.byKey[entry.key] = entry end

--每級的轉運器路徑：來源面 → 目的面。from／to 是設定頁上那兩個面的說明。
--T7 的第二條可不接：7 種流體放不進一個流體介面時，兩個介面各接一台轉運器。
materials.routes = {
    {{key = "main", label = "濾網", from = "ME 介面", to = "輸入匯流排"}},
    {{key = "main", label = "臭氧", from = "ME 介面", to = "臭氧輸入倉"}},
    {{key = "main", label = "PAC", from = "ME 介面", to = "PAC 輸入倉"}},
    {{key = "base", label = "氫氧化鈉", from = "ME 介面", to = "專用匯流排"},
        {key = "acid", label = "鹽酸", from = "ME 介面", to = "專用輸入倉"}},
    {{key = "plasma", label = "氦電漿", from = "ME 介面", to = "電漿輸入倉"},
        {key = "coolant", label = "冷卻液", from = "ME 介面", to = "冷卻液輸入倉"}},
    {{key = "main", label = "鏡片", from = "ME 介面", to = "鏡片倉"}},
    {{key = "main", label = "流體 1", from = "ME 介面", to = "輸入倉"},
        {key = "second", label = "流體 2", from = "ME 介面", to = "輸入倉", optional = true}},
    {{key = "main", label = "觸媒", from = "ME 介面", to = "觸媒匯流排"},
        {key = "infinity", label = "熔融無盡", from = "ME 介面", to = "無盡輸入倉"},
        {key = "output", label = "觸媒回收", from = "輸出匯流排", to = "ME 介面"}}
}

--這種原料走哪幾條路徑（依序試）
function materials.routeKeys(tier, key)
    if tier == 4 or tier == 5 then return {key} end
    if tier == 7 then return {"main", "second"} end
    if tier == 8 and key == "infinity" then return {"infinity"} end
    return {"main"}
end

--設定裡指定的優先。回傳 {kind, label, names} 或 {kind, label, item}；沒設定的鏡片 item = nil
function materials.resolve(key, overrides)
    local entry = materials.byKey[key]
    if entry == nil then return nil end
    local own = type(overrides) == "table" and overrides[key] or nil
    local result = {key = key, kind = entry.kind, label = entry.label, names = entry.names, item = entry.item}
    if type(own) == "table" and own.name then
        if entry.kind == "fluid" then result.names = {own.name} else result.item = {name = own.name, damage = own.damage or 0} end
    end
    return result
end

--這一級一輪要備的原料 {{key, amount, reuse}}（調度的「缺料」用）；reuse：已經在機器裡的也算
function materials.needs(tier, params)
    if tier == 1 then return {{key = "filter", amount = 1, reuse = true}} end
    if tier == 2 then return {{key = "ozone", amount = 128000, reuse = true}} end --最低檔都湊不到才算缺料
    if tier == 3 then return {{key = "pac", amount = params.pac}} end
    if tier == 4 then return {{key = "base", amount = 250}, {key = "acid", amount = 2500}} end
    if tier == 5 then
        return {{key = "plasma", amount = 100 * params.heatCycles}, {key = "coolant", amount = 2000 * params.heatCycles}}
    end
    local list = {}
    if tier == 6 then
        for i = 1, 9 do table.insert(list, {key = "lens" .. i, amount = 1, reuse = true}) end
    elseif tier == 7 then
        list = {{key = "helium", amount = 10000}, {key = "neon", amount = 7500}, {key = "krypton", amount = 5000},
            {key = "xenon", amount = 2500}, {key = "superconductor", amount = 1440}, {key = "neutronium", amount = 4608},
            {key = "coolant", amount = 10000}}
    elseif tier == 8 then
        for _, key in ipairs({"up", "down", "strange", "charm", "bottom", "top"}) do table.insert(list, {key = key, amount = 3}) end
        table.insert(list, {key = "infinity", amount = 6048})
    end
    return list
end

materials.tierNames = {"澄清", "臭氧", "絮凝", "中和", "電漿", "紫外", "除氣", "重子"}

return materials
