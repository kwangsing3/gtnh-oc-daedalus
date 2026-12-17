-- 選樣板的型態分類（使用者定案：只依礦詞的型態，不依材料）。樣板物品的 oreNames（礦詞）是「型態前綴＋材料」，
-- 例如 ingotSteel、plateCopper、wireGt01Copper、circuitGood；取開頭的小寫字（後面接 Gt 的連 Gt）當型態，
-- 認得的翻成中文，認不得的照原字。一個物品有多個礦詞就出現在多個型態；沒有礦詞的歸「其他」。
-- 補貨編輯頁（本機）與子主機回應 Main 的搜尋都用這裡，分類只在樣板清單或中文名稱變了時算一次。
local oreTypes = {}

oreTypes.ALL = "*"
oreTypes.OTHER = "~"

local labels = {
    ingot = "錠", plate = "板", dust = "粉", gear = "齒輪", stick = "桿", wireGt = "導線", cableGt = "線纜",
    foil = "箔", circuit = "電路", cell = "單元", nugget = "粒", block = "塊", gem = "寶石", ring = "環",
    bolt = "螺栓", screw = "螺絲", rotor = "轉子", spring = "彈簧", frameGt = "框架", pipe = "管", round = "滾珠",
    lens = "透鏡", wire = "線", plank = "木板", log = "原木", ore = "礦石", crushed = "粉碎礦", dye = "染料",
    wireFine = "細導線", toolHead = "工具頭", casing = "外殼", crafting = "合成材料", component = "零件",
    craftingTool = "工具", stone = "石頭", slab = "台階", glass = "玻璃", paper = "紙", food = "食物"
}
local aliases = {gearGt = "gear", stickLong = "stick"}

-- 礦詞 → 型態代號；不是「小寫開頭」的礦詞回傳 nil
function oreTypes.typeOf(oreName)
    if type(oreName) ~= "string" then return nil end
    local prefix = oreName:match("^(%l+)")
    if prefix == nil then return nil end
    local rest = oreName:sub(#prefix + 1)
    if rest:sub(1, 2) == "Gt" then
        prefix = prefix .. "Gt"
    elseif rest:sub(1, 4) == "Fine" and prefix == "wire" then
        prefix = "wireFine"
    elseif rest:sub(1, 4) == "Long" and prefix == "stick" then
        prefix = "stickLong"
    end
    return aliases[prefix] or prefix
end

function oreTypes.label(typeId)
    if typeId == oreTypes.ALL then return "全部" end
    if typeId == oreTypes.OTHER then return "其他" end
    return labels[typeId] or tostring(typeId)
end

-- craftables：[物品鍵] = 礦詞清單或 true（舊存檔或讀不到礦詞）。回傳
-- {entries = {{key, label, name, ores, oreText, types}}（依顯示名稱排序）, hasOres}
function oreTypes.build(craftables, getName, display)
    local entries, hasOres = {}, false
    for key, value in pairs(craftables) do
        local label = getName(key) or key
        local ores = type(value) == "table" and value or nil
        local types = {}
        local any = false
        for _, ore in ipairs(ores or {}) do
            local t = oreTypes.typeOf(ore)
            if t then types[t], any = true, true end
        end
        if any then hasOres = true end
        table.insert(entries, {key = key, label = label, name = display(label), ores = any and ores or nil,
            oreText = any and table.concat(ores, " ") or nil, types = any and types or nil})
    end
    table.sort(entries, function(a, b) return a.name < b.name end)
    return {entries = entries, hasOres = hasOres}
end

-- 各型態的數量：{{id, n}}，「全部」第一、其他依數量多到少、「其他」最後（只有 showAll 時才有）
function oreTypes.counts(index, showAll)
    local counts, total, other = {}, 0, 0
    for _, e in ipairs(index.entries) do
        if e.types then
            total = total + 1
            for t in pairs(e.types) do counts[t] = (counts[t] or 0) + 1 end
        elseif showAll then
            total = total + 1
            other = other + 1
        end
    end
    local list = {}
    for t, n in pairs(counts) do table.insert(list, {id = t, n = n}) end
    table.sort(list, function(a, b)
        if a.n ~= b.n then return a.n > b.n end
        return a.id < b.id
    end)
    table.insert(list, 1, {id = oreTypes.ALL, n = total})
    if showAll and other > 0 then table.insert(list, {id = oreTypes.OTHER, n = other}) end
    return list
end

-- 篩選：型態、是否含沒礦詞的、關鍵字（中英文名稱或礦詞，matches = itemNames.matches）
function oreTypes.filter(index, typeId, showAll, keyword, matches)
    local list = {}
    local lower = keyword and keyword ~= "" and string.lower(keyword) or nil
    for _, e in ipairs(index.entries) do
        local inType
        if typeId == oreTypes.OTHER then
            inType = e.types == nil
        elseif typeId == oreTypes.ALL or typeId == nil then
            inType = e.types ~= nil or showAll or not index.hasOres
        else
            inType = e.types ~= nil and e.types[typeId] == true
        end
        if inType and (lower == nil or matches(e.label, keyword)
            or (e.oreText ~= nil and string.find(string.lower(e.oreText), lower, 1, true) ~= nil)) then
            table.insert(list, e)
        end
    end
    return list
end

return oreTypes
