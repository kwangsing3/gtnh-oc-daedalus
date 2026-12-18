--元件存取層：TPS 卡（OC 本體的卡，元件 tps_card；OC TpsCard.scala，方法與出處見
--.claude/skills/pre-push-check/reference/oc-gtnh-2.9.2.md「tps_card」）。可選：沒插卡的主機照常運作，只顯示「缺少TPS卡」。
--
--  tpsCard.find()          插著的 TPS 卡 proxy，沒有時 nil（不丟錯）
--  tpsCard.read(proxy)     一次讀取 -> {dimMs, dimTps, serverMs, serverTps}
--      dimMs      這台主機所在維度最近 100 tick 的平均 tick 時間（毫秒）：getTickTimeInDim()（不給參數 = 卡所在的維度）
--      serverMs   整台伺服器最近 100 tick 的平均 tick 時間（毫秒）：getOverallTickTime()
--      dimTps、serverTps  1000 / 毫秒，最高 20（和卡的 convertTickTimeIntoTps 同一個算法，在 Lua 算，省一次呼叫）
--      數字取到小數 1 位（模組回報只放四捨五入過的數字）
--  tpsCard.state(reading)  -> "ok"（≥ 19）、"slow"（≥ 15）、"bad"，給面板上色
--兩個方法都不是 direct，每次呼叫佔 1 tick，一次讀取 2 tick；呼叫端自己節流（區網連線每 5 秒一次）。
--錯誤：維度沒載入時卡在 Java 端丟錯，元件呼叫的錯誤照樣往外丟，由呼叫端 pcall。
local component = require("component")

local tpsCard = {}

local function round1(value)
    return math.floor(value * 10 + 0.5) / 10
end

local function toTps(ms)
    if ms == nil or ms <= 0 then return 20 end
    return math.min(20, 1000 / ms)
end

function tpsCard.find()
    local ok, address = pcall(function() return component.list("tps_card", true)() end)
    if not ok or address == nil then return nil end
    local okProxy, proxy = pcall(component.proxy, address)
    if okProxy then return proxy end
    return nil
end

function tpsCard.read(proxy)
    if type(proxy) ~= "table" or proxy.getTickTimeInDim == nil then return nil, "no interface" end
    local dimMs = tonumber(proxy.getTickTimeInDim())
    local serverMs = tonumber(proxy.getOverallTickTime())
    if dimMs == nil and serverMs == nil then return nil, "no data" end
    local reading = {}
    if dimMs then reading.dimMs, reading.dimTps = round1(dimMs), round1(toTps(dimMs)) end
    if serverMs then reading.serverMs, reading.serverTps = round1(serverMs), round1(toTps(serverMs)) end
    return reading
end

function tpsCard.state(tps)
    tps = tonumber(tps)
    if tps == nil then return nil end
    if tps >= 19 then return "ok" end
    if tps >= 15 then return "slow" end
    return "bad"
end

return tpsCard
