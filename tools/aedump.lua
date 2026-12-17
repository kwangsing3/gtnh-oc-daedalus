-- AE 下單診斷（遊戲內執行，在接了 ME 控制器適配器的那台，也就是跑自動補貨的主機）。
-- 用途：核對 getCpus() 的欄位名稱與合成追蹤物件的方法，找出自動補貨下單失敗（缺料）的原因。
--
-- 用法（主選單按「命令列」回到 shell）：
--   /home/NIDAS/tools/aedump.lua                       只列 CPU 欄位
--   /home/NIDAS/tools/aedump.lua "Pulsating Iron Ingot" [數量] [damage]
--       另外用和自動補貨同一套方法找樣板、真的下單（預設 1 個，會用掉材料），
--       每秒記一次追蹤物件的狀態，共 15 秒。英文名稱照補貨編輯頁那一列下面灰字的物品鍵（「|」前面）。
-- 結果印在畫面上，也寫進 /home/aedump.txt；把那個檔的內容給 Claude。

package.path = package.path .. ";/home/NIDAS/?.lua;/home/NIDAS/lib/?.lua"
local component = require("component")
local serialization = require("serialization")
local computer = require("computer")

local args = {...}
local lines = {}
local function out(...)
    local parts = {}
    for i = 1, select("#", ...) do parts[#parts + 1] = tostring((select(i, ...))) end
    local text = table.concat(parts, " ")
    print(text)
    lines[#lines + 1] = text
end

local function save()
    local file = io.open("/home/aedump.txt", "w")
    if file then
        file:write(table.concat(lines, "\n"))
        file:close()
        print("已寫入 /home/aedump.txt")
    end
end

local function describe(value)
    if type(value) == "table" then
        local ok, text = pcall(serialization.serialize, value)
        if ok then return text end
    end
    return tostring(value) .. " (" .. type(value) .. ")"
end

--列出一個物件（table 或 OC 的 userdata）有哪些鍵
local function keysOf(object)
    local names = {}
    local ok = pcall(function()
        for key, value in pairs(object) do names[#names + 1] = tostring(key) .. ":" .. type(value) end
    end)
    if not ok then names[#names + 1] = "(pairs 不能用)" end
    local okMeta, meta = pcall(getmetatable, object)
    if okMeta and type(meta) == "table" then
        for key in pairs(meta) do names[#names + 1] = "meta." .. tostring(key) end
    end
    table.sort(names)
    return table.concat(names, ", ")
end

local ok, err = pcall(function()
    local me = nil
    for _, kind in ipairs({"me_controller", "me_interface"}) do
        for address in component.list(kind, true) do
            local proxy = component.proxy(address)
            if proxy and proxy.getCraftables then me = proxy out("ME 元件：" .. kind .. " " .. address:sub(1, 8)) break end
        end
        if me then break end
    end
    if me == nil then out("找不到有 getCraftables 的 ME 元件（適配器要貼 ME 控制器）") return end

    out("== getCpus() ==")
    local okCpus, cpus = pcall(me.getCpus)
    if not okCpus or type(cpus) ~= "table" then out("讀取失敗：" .. tostring(cpus)) return end
    out("共 " .. #cpus .. " 台")
    for i, entry in ipairs(cpus) do
        local fields = {}
        for key, value in pairs(entry) do
            if key ~= "cpu" then fields[#fields + 1] = tostring(key) .. "=" .. tostring(value) end
        end
        table.sort(fields)
        out(i .. ": " .. table.concat(fields, ", "))
        if i == 1 and entry.cpu ~= nil then out("   cpu 物件的鍵：" .. keysOf(entry.cpu)) end
    end

    local label = args[1]
    if label == nil then return end
    local amount = tonumber(args[2]) or 1
    local damage = tonumber(args[3])
    out("== getCraftables({label = " .. label .. (damage and (", damage = " .. damage) or "") .. "}) ==")
    local filter = {label = label}
    if damage then filter.damage = damage end
    local okList, list = pcall(me.getCraftables, filter)
    if not okList or type(list) ~= "table" then out("讀取失敗：" .. tostring(list)) return end
    out("找到 " .. #list .. " 個樣板（自動補貨用第 1 個）")
    for i, craftable in ipairs(list) do
        local okStack, stack = pcall(function()
            if craftable.getStack then return craftable.getStack() end
            return craftable.getItemStack()
        end)
        if okStack and type(stack) == "table" then
            out(i .. ": name=" .. tostring(stack.name) .. " damage=" .. tostring(stack.damage) .. " label=" .. tostring(stack.label))
        else
            out(i .. ": 讀不到物品 " .. tostring(stack))
        end
        if i == 1 then out("   樣板物件的鍵：" .. keysOf(craftable)) end
    end
    if list[1] == nil then return end

    --和自動補貨一樣：挑空閒、容量最大的 CPU 指定下單
    local best = nil
    for _, entry in ipairs(cpus) do
        if not entry.busy and entry.name and entry.name ~= "" then
            if best == nil or (tonumber(entry.storage) or 0) > (tonumber(best.storage) or 0) then best = entry end
        end
    end
    out("== request(" .. amount .. ", true, " .. tostring(best and best.name) .. ") ==")
    local okRequest, tracker, reason
    if best then
        okRequest, tracker, reason = pcall(list[1].request, amount, true, best.name)
    else
        okRequest, tracker, reason = pcall(list[1].request, amount)
    end
    out("pcall=" .. tostring(okRequest) .. " 回傳=" .. describe(tracker) .. " 第二個回傳=" .. describe(reason))
    if not okRequest or tracker == nil then return end
    out("追蹤物件的鍵：" .. keysOf(tracker))
    local probes = {"isDone", "isCanceled", "isComputing", "hasFailed", "isFailed", "getFailureReason",
        "getReason", "getStatus", "getMissing", "getMissingItems", "getCpu", "getCpuName"}
    local started = computer.uptime()
    for second = 0, 15 do
        local parts = {}
        for _, name in ipairs(probes) do
            local okGet, method = pcall(function() return tracker[name] end)
            if okGet and method ~= nil then
                local okCall, a, b = pcall(method)
                parts[#parts + 1] = name .. "=" .. (okCall and (describe(a) .. (b ~= nil and ("," .. describe(b)) or "")) or ("錯誤 " .. tostring(a)))
            end
        end
        out(string.format("%5.1f 秒：", computer.uptime() - started) .. table.concat(parts, "  "))
        local okDone, done = pcall(tracker.isDone)
        local okCanceled, canceled = pcall(tracker.isCanceled)
        if (okDone and done) or (okCanceled and canceled) then break end
        os.sleep(1)
    end
end)
if not ok then out("出錯：" .. tostring(err)) end
save()
