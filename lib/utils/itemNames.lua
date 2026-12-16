-- 物品英文名稱 → 繁體中文（data/item-names.txt，由 docs/development.md 的流程從 GTNH-Translations 產生）。
-- 檔案約 850 KB，整份讀進記憶體放不下：只查需要的名稱。itemNames.want(名稱表) 登記要查的英文名稱，
-- itemNames.step() 每次讀幾百行（在模組 update 裡呼叫，不卡住主程式），讀完一輪就有結果；
-- itemNames.get(英文) 回傳中文，沒有或還沒讀到時回傳 nil（畫面就照舊顯示英文）。
-- GT 的材料物品（「%s Ingot」這類）不逐一列在檔案裡，用前綴樣式＋材料名稱組出來。

local itemNames = {}

itemNames.path = "/home/NIDAS/data/item-names.txt"
local linesPerStep = 300

local found = {}      --英文 -> 中文
local wanted = {}     --還沒查過的英文 -> true
local pending = 0     --wanted 的數量
local checked = {}    --查過（不管有沒有找到）的英文 -> true
local prefixes = {}   --{before, after, zh}
local pass = nil      --讀檔中：{file, section, wantedNow, materialNeed}
local missing = false --檔案不存在（舊版沒有這個檔）

local function split(line)
    local tab = line:find("\t", 1, true)
    if not tab then return nil end
    return line:sub(1, tab - 1), line:sub(tab + 1)
end

--登記要查的英文名稱（table：陣列或集合皆可）。已查過的略過。
function itemNames.want(names)
    if missing or type(names) ~= "table" then return end
    for key, value in pairs(names) do
        local name = type(key) == "string" and key or value
        if type(name) == "string" and name ~= "" and not checked[name] and not wanted[name] then
            wanted[name] = true
            pending = pending + 1
        end
    end
end

--前綴樣式讀完後：每個要查的名稱可能是哪個材料（前後綴對得上），材料段只留這些。
local function materialCandidates(names)
    local need = {}
    for name in pairs(names) do
        for _, prefix in ipairs(prefixes) do
            local before, after = prefix.before, prefix.after
            if #name > #before + #after and name:sub(1, #before) == before and (after == "" or name:sub(-#after) == after) then
                local material = name:sub(#before + 1, #name - #after)
                need[material] = need[material] or {}
                table.insert(need[material], {name = name, zh = prefix.zh})
            end
        end
    end
    return need
end

local function finish()
    if pass and pass.file then pcall(pass.file.close, pass.file) end
    for name in pairs(pass.wantedNow) do checked[name] = true end
    pass = nil
end

--讀幾百行；回傳 true 表示還在讀。
function itemNames.step()
    if missing then return false end
    if pass == nil then
        if pending == 0 then return false end
        local ok, file = pcall(io.open, itemNames.path, "r")
        if not ok or not file then missing = true return false end
        pass = {file = file, section = nil, wantedNow = wanted, materialNeed = nil}
        wanted, pending = {}, 0
        prefixes = {}
    end
    for _ = 1, linesPerStep do
        local line = pass.file:read("l")
        if line == nil then finish() return false end
        if line:sub(1, 1) == "@" then
            pass.section = line:sub(2)
            if pass.section ~= "prefixes" and pass.materialNeed == nil then
                pass.materialNeed = materialCandidates(pass.wantedNow)
            end
        elseif line:sub(1, 1) ~= "#" then
            local english, chinese = split(line)
            if english then
                if pass.section == "names" then
                    if pass.wantedNow[english] then found[english] = chinese end
                elseif pass.section == "prefixes" then
                    local at = english:find("%s", 1, true)
                    local zat = chinese:find("%s", 1, true)
                    if at and zat then
                        table.insert(prefixes, {before = english:sub(1, at - 1), after = english:sub(at + 2), zh = chinese})
                    end
                elseif pass.section == "materials" then
                    local uses = pass.materialNeed and pass.materialNeed[english]
                    if uses then
                        for _, use in ipairs(uses) do
                            --逐項名稱優先於組出來的（names 段在後面，會覆蓋）
                            if found[use.name] == nil then
                                local zat = use.zh:find("%s", 1, true)
                                found[use.name] = use.zh:sub(1, zat - 1) .. chinese .. use.zh:sub(zat + 2)
                            end
                        end
                    end
                end
            end
        end
    end
    return true
end

function itemNames.get(english)
    return found[english]
end

--顯示用：有中文就用中文，否則原本的英文。
function itemNames.display(english)
    return found[english] or english
end

--搜尋用：英文（不分大小寫）或中文含有關鍵字。
function itemNames.matches(english, keyword)
    if keyword == nil or keyword == "" then return true end
    if string.find(string.lower(english), string.lower(keyword), 1, true) then return true end
    local chinese = found[english]
    return chinese ~= nil and string.find(chinese, keyword, 1, true) ~= nil
end

--檔案不存在（還沒更新到含對照表的版本）時為 true。
function itemNames.missing()
    return missing
end

return itemNames
