-- 遠端補貨（使用者定案：隨手補貨）：任何一台（子主機、平板這種顯示端）都能看、改、搜尋某台主機的補貨清單。
-- 資料一律經 Main：
--   看清單：feed 的 report|主機|modules.tools.autostocker（Main 讀自己收到的回報，其他主機向 Main 要）
--   改清單：server.downlink.request(主機, "autostocker_set", 內容)，Main 轉給那台（自己是目標就直接改）
--   搜尋：同上，內容帶 search 與 reply = 本機名稱；那台收到就立刻把那一頁回給 reply（kind "autostocker_search_result"），
--         不用等 10 秒一次的模組回報。舊版主機不會立刻回，畫面退回讀它回報裡的 search。
-- 不碰 ME、不搶下單權；沒有區網連線時什麼都做不了（回傳空清單與原因）。所有呼叫都包 pcall。
--   local remote = require("modules.tools.autostocker.remote")
--   remote.hosts() -> {{name, data, stale, secondsAgo, isLocal}}    remote.send(主機, 內容) -> ok, 原因
--   remote.search(主機, 請求) -> ok, 原因                            remote.searchResult(主機) -> 結果 或 nil
local computer = require("computer")
local hostname = require("lib.utils.hostname")

local remote = {}
local moduleName = "modules.tools.autostocker"
local results = {}      -- [主機] = {result, at}
local handlerSet = nil  -- 登記過處理函式的 downlink（區網連線重新載入時要重登）

local function serverModule()
    local okRuntime, runtime = pcall(require, "core.runtime")
    local record = okRuntime and runtime.get("server")
    return record and type(record.func) == "table" and record.func or nil
end

local function isMain(server)
    return server and server.isMain and server.isMain() or false
end

local function ensureHandler(server)
    if server == nil or server.downlink == nil or handlerSet == server.downlink then return end
    handlerSet = server.downlink
    server.downlink.on("autostocker_search_result", function(data)
        if type(data) ~= "table" or type(data.host) ~= "string" or type(data.result) ~= "table" then return end
        results[data.host] = {result = data.result, at = computer.uptime()}
    end)
end

-- 有回報自動補貨的主機：Main 讀收到的回報（含自己），其他主機從 Main 要
function remote.hosts()
    local server = serverModule()
    if server == nil then return {}, "要先啟用區網連線" end
    pcall(ensureHandler, server)
    local hosts = {}
    if isMain(server) then
        local ok, list = pcall(server.getModuleReports)
        for _, entry in ipairs(ok and type(list) == "table" and list or {}) do
            local data = type(entry.data) == "table" and entry.data[moduleName]
            if type(data) == "table" then
                table.insert(hosts, {name = entry.name, data = data, stale = entry.stale,
                    secondsAgo = entry.secondsAgo, isLocal = entry.isLocal})
            end
        end
        return hosts
    end
    local okIndex, indexData = pcall(server.feed, {"index"})
    local index = okIndex and type(indexData) == "table" and indexData.index or nil
    local keys, names = {}, {}
    for _, entry in ipairs(type(index) == "table" and index or {}) do
        for _, module in ipairs(type(entry.modules) == "table" and entry.modules or {}) do
            if module == moduleName then
                table.insert(names, entry.host)
                table.insert(keys, "report|" .. tostring(entry.host) .. "|" .. moduleName)
            end
        end
    end
    if #keys == 0 then
        if index == nil then return hosts, "還沒收到 Main 的主機清單（連線中）" end
        return hosts
    end
    local okData, data = pcall(server.feed, keys)
    data = okData and type(data) == "table" and data or {}
    for i, name in ipairs(names) do
        local entry = data[keys[i]]
        table.insert(hosts, {name = name, data = type(entry) == "table" and entry or nil,
            isLocal = name == hostname.get()})
    end
    return hosts
end

function remote.send(host, change)
    local server = serverModule()
    if server == nil or server.downlink == nil or server.downlink.request == nil then
        return false, "區網連線沒有啟用"
    end
    pcall(ensureHandler, server)
    if type(change) == "table" then change.from = hostname.get() end
    local ok, sent, reason = pcall(server.downlink.request, host, "autostocker_set", change)
    if not ok then return false, tostring(sent) end
    return sent, reason
end

-- 搜尋：結果直接回到本機（reply），在 remote.searchResult(主機) 拿
function remote.search(host, request)
    request = type(request) == "table" and request or {}
    request.reply = hostname.get()
    results[host] = nil
    return remote.send(host, request)
end

function remote.searchResult(host)
    local entry = results[host]
    if entry == nil then return nil end
    if computer.uptime() - entry.at > 300 then results[host] = nil return nil end
    return entry.result
end

return remote
