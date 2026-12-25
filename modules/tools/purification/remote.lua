--淨水廠設定的請求（editor.lua、監控面板用）：本機有跑淨水廠就直接呼叫，否則經 Main 轉給那台
--（server.downlink 的 kind "purification_set"，結果以 "purification_result" 直接送回本機；見 server/downlink.lua）。
--  remote.hosts() -> {主機名稱}, 原因        有淨水廠的主機（本機的在最前面）
--  remote.call(主機, 請求) -> 結果 或 nil, 錯誤     本機立刻有結果；遠端回傳 nil，之後用 remote.result() 拿
--  remote.result() -> 最近一次請求的結果（拿一次就清掉）；還沒回 nil
--不碰元件；平板安裝包也有這個檔。
local hostname = require("lib.utils.hostname")

local remote = {}
local moduleName = "modules.tools.purification"
local seq, answer = 0, nil
local registered = nil

local function runtime() return require("core.runtime") end

local function localModule()
    local record = runtime().get(moduleName)
    return record and type(record.func) == "table" and record.func.handle and record.func or nil
end

local function register(server)
    if server.downlink == nil or registered == server.downlink then return end
    registered = server.downlink
    server.downlink.on("purification_result", function(data)
        if type(data) == "table" and data.seq == seq then answer = data end
    end)
end

function remote.hosts()
    local list, seen = {}, {}
    local function add(name)
        if type(name) == "string" and not seen[name] then
            seen[name] = true
            table.insert(list, name)
        end
    end
    if localModule() then add(hostname.get()) end
    local server = runtime().serverModule()
    if server == nil then return list, "要先啟用區網連線" end
    local ok, data = pcall(server.feed, {"index"})
    local index = ok and type(data) == "table" and data.index or nil
    for _, entry in ipairs(type(index) == "table" and index or {}) do
        for _, module in ipairs(type(entry.modules) == "table" and entry.modules or {}) do
            if module == moduleName then add(entry.host) end
        end
    end
    if #list == 0 then return list, index == nil and "還沒收到 Main 的主機清單（連線中）" or "沒有主機在跑淨水廠" end
    return list
end

function remote.call(host, request)
    seq, answer = seq + 1, nil
    local own = localModule()
    if own and (host == nil or host == hostname.get()) then return own.handle(request) end
    if host == nil then return nil, "沒有主機在跑淨水廠" end
    local server = runtime().serverModule()
    if server == nil or server.downlink == nil or server.downlink.request == nil then return nil, "區網連線沒有啟用" end
    register(server)
    request.seq, request.reply, request.from = seq, hostname.get(), hostname.get()
    local ok, sent, reason = pcall(server.downlink.request, host, "purification_set", request)
    if not ok then return nil, tostring(sent) end
    if not sent then return nil, tostring(reason or "送不出去") end
    return nil
end

function remote.result()
    local result = answer
    answer = nil
    return result
end

return remote
