-- 各模組回報給 Main 的共用格式。
--
-- 模組呼叫 report.publish(模組代號, 資料表) 交出自己目前的資料（只放平均值或整數，數字先四捨五入，
-- 免得小數點跳動就要重送）。server 模組每隔 constants.moduleReportInterval 秒呼叫 report.collect()，
-- 只把和上次送出時不同的部分做成 patch 送給 Main；每 constants.moduleFullReportInterval 秒、
-- 或上層連線改變時（report.resend()），才整包重送一次（full = true），補回中途掉的訊息。
--
-- patch 的格式：和資料表同樣的巢狀結構，只含有變化的鍵；表格一律往下比對，
-- 被刪掉的鍵列在同一層的 "__del" 清單裡。Main 用 report.apply() 合併。
--
-- 這台主機啟用了哪些模組由 configuration/menu.lua 呼叫 report.setEnabledModules() 設定，
-- 隨 source_heartbeat 送給 Main。

local serialization = require("serialization")

local report = {}

local DEL = "__del"
--OC 的網路封包預設上限 8192 位元組，還要留空間給訊息名稱與轉送用的欄位。
local maxPayload = 6000

--附屬回報：[模組] = 跟著它一起跑、但用自己的代號回報的部分。啟用那個模組時，這些代號也算啟用
--（能 publish，也放進心跳的清單，Main 才不會把資料當成停用模組的丟掉）。
--合成計時已併入自動補貨，回報代號沿用舊的，舊版 Main 與已存的面板選擇照樣能用。
local companions = {
    ["modules.tools.autostocker"] = {"modules.tools.craftTiming"}
}

local enabledModules = {}
local enabledSet = nil -- 尚未設定啟用清單時為 nil，不擋任何模組
local preferredParent = nil
local current = {} -- 模組代號 -> 最新資料
local sent = {} -- 模組代號 -> 上次送出時的資料（深拷貝）
local forceFull = true

local function copy(value)
    if type(value) ~= "table" then return value end
    local result = {}
    for k, v in pairs(value) do result[k] = copy(v) end
    return result
end
report.copy = copy

--old 到 new 的差異；沒有差異時回傳 nil。
local function diff(old, new)
    local patch, changed = {}, false
    old = type(old) == "table" and old or {}
    for k, v in pairs(new) do
        if type(v) == "table" then
            local sub = diff(old[k], v)
            if sub ~= nil or type(old[k]) ~= "table" then
                patch[k] = sub or {}
                changed = true
            end
        elseif old[k] ~= v then
            patch[k] = v
            changed = true
        end
    end
    local removed = nil
    for k in pairs(old) do
        if new[k] == nil then
            removed = removed or {}
            table.insert(removed, k)
        end
    end
    if removed then
        patch[DEL] = removed
        changed = true
    end
    return changed and patch or nil
end
report.diff = diff

--把 patch 合併進 target（就地修改），回傳 target。
local function apply(target, patch)
    if type(target) ~= "table" then target = {} end
    if type(patch) ~= "table" then return target end
    if type(patch[DEL]) == "table" then
        for _, k in ipairs(patch[DEL]) do target[k] = nil end
    end
    for k, v in pairs(patch) do
        if k ~= DEL then
            if type(v) == "table" then
                target[k] = apply(target[k], v)
            else
                target[k] = v
            end
        end
    end
    return target
end
report.apply = apply

--模組代號一律用模組路徑（例如 "modules.displays.machineDisplay"），和啟用清單相同，
--Main 才能依心跳裡的清單丟掉已停用模組的資料。停用的模組不再送資料。
function report.setEnabledModules(list)
    enabledModules = {}
    local enabled = {}
    enabledSet = enabled
    local function add(module)
        if type(module) ~= "string" or enabled[module] then return end
        table.insert(enabledModules, module)
        enabled[module] = true
    end
    for _, module in ipairs(list or {}) do
        add(module)
        for _, companion in ipairs(companions[module] or {}) do add(companion) end
    end
    for module in pairs(current) do
        if not enabled[module] then
            current[module] = nil
            sent[module] = nil
        end
    end
end

--顯示用的模組清單：主模組也在清單裡時，拿掉它的附屬回報（合成計時算自動補貨的一部分，不另外列）。
--還沒更新、單獨啟用合成計時的主機照樣列出來。
function report.withoutCompanions(list)
    local hidden, result = {}, {}
    for _, module in ipairs(list or {}) do
        for _, companion in ipairs(companions[module] or {}) do hidden[companion] = true end
    end
    for _, module in ipairs(list or {}) do
        if not hidden[module] then table.insert(result, module) end
    end
    return result
end

function report.getEnabledModules()
    return enabledModules
end

--Daedalus 設定頁指定的上層主機名稱；"None" 或空白表示自動選。
function report.setPreferredParent(name)
    if type(name) == "string" then
        name = name:match("^%s*(.-)%s*$")
        if name == "" or name == "None" then name = nil end
    else
        name = nil
    end
    preferredParent = name
end

function report.getPreferredParent()
    return preferredParent
end

function report.publish(module, data)
    if type(module) ~= "string" or type(data) ~= "table" then return end
    if enabledSet ~= nil and not enabledSet[module] then return end
    current[module] = data
end

--這台主機自己的最新資料（Main 直接存成本機來源用）。
function report.snapshot()
    return current
end

--下次 collect() 整包重送（上層連線改變、Main 重開時）。
function report.resend()
    forceFull = true
end

--過 seconds 秒（預設 2）後就送一次差異，不等 moduleReportInterval（10 秒）：
--別台改了這台的設定（例如補貨清單），要讓改的那台快點看到結果。等 2 秒是讓模組先 publish 新資料。
local soonAt = nil
function report.soon(seconds)
    local at = require("computer").uptime() + (tonumber(seconds) or 2)
    if soonAt == nil or at < soonAt then soonAt = at end
end

--到時間了就回傳 true 並清掉（core/net.lua 每次 update 檢查）
function report.takeSoon()
    if soonAt == nil or require("computer").uptime() < soonAt then return false end
    soonAt = nil
    return true
end

--把一個模組的 patch 依頂層鍵切成數段，每段序列化後不超過 maxPayload。
local function split(module, patch, full)
    local whole = {module = module, full = full, patch = patch}
    local text = serialization.serialize(whole)
    if #text <= maxPayload then return {text} end
    local pieces, chunk, size, first = {}, {}, 0, true
    local function flush()
        if next(chunk) == nil and not first then return end
        table.insert(pieces, serialization.serialize({module = module, full = full and first, patch = chunk}))
        chunk, size, first = {}, 0, false
    end
    for k, v in pairs(patch) do
        local part = serialization.serialize({[k] = v})
        if size > 0 and size + #part > maxPayload then flush() end
        chunk[k] = v
        size = size + #part
    end
    flush()
    return pieces
end

--把一個以鍵區分的表（例如 {機器位址 = 狀態}）切成數段，每段序列化後不超過 maxBytes（預設 maxPayload）。
--收的一方逐段合併即可。單一項目就超過時那段會超過上限，送出時會被擋下。
function report.chunkTable(tbl, maxBytes)
    maxBytes = maxBytes or maxPayload
    local whole = serialization.serialize(tbl)
    if #whole <= maxBytes then return {whole} end
    local pieces, chunk, size = {}, {}, 0
    for k, v in pairs(tbl) do
        local part = #serialization.serialize({[k] = v})
        if size > 0 and size + part > maxBytes then
            table.insert(pieces, serialization.serialize(chunk))
            chunk, size = {}, 0
        end
        chunk[k] = v
        size = size + part
    end
    if next(chunk) ~= nil then table.insert(pieces, serialization.serialize(chunk)) end
    return pieces
end

--回傳要送出的訊息內容清單（每筆是一段序列化字串），並記下已送出的資料。
--full 為 true 時整包重送。
function report.collect(full)
    full = full or forceFull
    forceFull = false
    local messages = {}
    for module, data in pairs(current) do
        local patch
        if full then
            patch = copy(data)
        else
            patch = diff(sent[module], data)
        end
        if patch ~= nil then
            for _, text in ipairs(split(module, patch, full)) do
                table.insert(messages, text)
            end
            sent[module] = copy(data)
        end
    end
    return messages
end

return report
