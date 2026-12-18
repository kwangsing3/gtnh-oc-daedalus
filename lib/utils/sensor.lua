-- 解析 GT 的 getSensorInformation()：依關鍵字找行，不靠固定行號。
-- GTNH 2.9.2（GT5U 5.09.54.277）的格式和舊版不同，行數也依機器與狀態變動
-- （例如耗電只在 > 0 時出現、效率只在 > 0 時出現），所以一律找含關鍵字的那一行，找不到回預設值。
-- 關鍵字依另一個工作階段對照原始碼的結果；尚未在遊戲內 dump 核對。

local sensor = {}

local function strip(line)
    return (tostring(line or ""):gsub("§.", ""))
end
sensor.strip = strip

--第一個含 keywords 任一個（純文字比對，不分大小寫）的行；回傳去掉顏色碼的行與行號。
function sensor.find(lines, keywords)
    if type(lines) ~= "table" then return nil end
    for i, raw in ipairs(lines) do
        local line = strip(raw)
        local lower = line:lower()
        for _, keyword in ipairs(keywords) do
            if lower:find(keyword:lower(), 1, true) then return line, i, raw end
        end
    end
    return nil
end

--行裡 keyword 之後的第一個數字（可含千分位逗號與小數點）。
local function numberAfter(line, keyword)
    if line == nil then return nil end
    local lower = line:lower()
    local start = keyword and lower:find(keyword:lower(), 1, true) or 1
    if start == nil then start = 1 end
    local text = line:sub(start + (keyword and #keyword or 0))
    local digits = text:match("(%-?[%d,]*%.?%d+)")
    if digits == nil then return nil end
    return tonumber((digits:gsub(",", "")))
end
sensor.numberAfter = numberAfter

--需要維修的問題數：找含 "Problems" 或「问题」的行。
--舊格式是 "Problems: §c數字§r"（§c 後面的數字）；也接受 "Has Problems"。找不到當 0。
function sensor.problems(lines)
    local line, _, raw = sensor.find(lines, {"Problems", "问题", "問題"})
    if line == nil then return 0 end
    local colored = tostring(raw):match("§c(%d+)")
    if colored then return tonumber(colored) end
    local value = numberAfter(line, line:find("问题", 1, true) and "问题" or (line:find("問題", 1, true) and "問題" or "problems"))
    if value then return math.floor(value) end
    if line:lower():find("has problems", 1, true) then return 1 end
    return 0
end

--耗電 EU/t：找 "Currently uses" 或「大概功率」（舊版是 "Probably uses"）的行，只在耗電 > 0 時出現，找不到當 0。
function sensor.euPerTick(lines)
    local keywords = {"Currently uses", "Probably uses", "大概功率"}
    local line = sensor.find(lines, keywords)
    if line == nil then return 0 end
    for _, keyword in ipairs(keywords) do
        if line:lower():find(keyword:lower(), 1, true) then
            return math.floor(numberAfter(line, keyword) or 0)
        end
    end
    return 0
end

--效率（%）：2.9.2 是未翻譯的編碼字串 "GT5U.multiblock.scanner.efficiency\\數字"，只在效率 > 0 時出現；
--舊格式是 "Efficiency: 100.0 %"。找不到當 0。
--GT5 原始碼（MTEMultiBlockBase.getInfoData）：數字是 mEfficiency / 100，即百分比；超過 100 除以 100 的退路留著不影響。
function sensor.efficiency(lines)
    local line = sensor.find(lines, {"efficiency", "效率"})
    if line == nil then return 0 end
    local encoded = line:match("efficiency\\+([%d%.]+)")
    local value = tonumber(encoded or "") or numberAfter(line, line:lower():find("efficiency", 1, true) and "efficiency" or "效率")
    if value == nil then return 0 end
    if not line:find("%", 1, true) and value > 100 then value = value / 100 end
    return value
end

--LSC 的維修狀態：含 "maintenance_status.bad" 的行代表有問題（回 1），".ok" 代表正常（回 0）；
--都沒有時回傳 nil，由呼叫端退回舊的讀法。
function sensor.maintenance(lines)
    if sensor.find(lines, {"maintenance_status.bad"}) then return 1 end
    if sensor.find(lines, {"maintenance_status.ok"}) then return 0 end
    return nil
end

--用一個或多個反斜線切開（2.9.2 的編碼欄位用 \\ 分隔）。
function sensor.splitBackslash(line)
    local parts = {}
    for part in tostring(line or ""):gmatch("[^\\]+") do table.insert(parts, part) end
    return parts
end

return sensor
