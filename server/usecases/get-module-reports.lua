-- 各主機各模組回報的資料，存在 Main（照電力 powerSources 的做法，依主機名稱分開存，不存檔）。
-- server.moduleReports[主機名稱] = {
--     modules = {模組路徑, ...}（心跳帶來的啟用清單，沒收到過心跳時為 nil）,
--     data = {[模組路徑] = 合併後的資料},
--     lastSeen = computer.uptime(), isLocal = bool, via = 轉送者的網卡位址或 nil
-- }

local uptime = require("computer").uptime
local report = require("lib.utils.report")
local constants = require("configuration.constants")

--

local function setModuleReports(server)
    local function entry(name)
        local host = server.moduleReports[name]
        if host == nil then
            host = {data = {}, lastSeen = uptime()}
            server.moduleReports[name] = host
        end
        return host
    end

    --心跳：記下這台啟用了哪些模組，丟掉已停用模組的資料。
    local function setModules(name, modules)
        if type(modules) ~= "table" then return end
        local host = entry(name)
        host.modules = modules
        host.lastSeen = uptime()
        local enabled = {}
        for _, module in ipairs(modules) do enabled[module] = true end
        for module in pairs(host.data) do
            if not enabled[module] then host.data[module] = nil end
        end
    end

    --module_report 的內容：{module = 模組路徑, full = bool, patch = 差異}。
    local function applyReport(name, content, via)
        if type(content) ~= "table" or type(content.module) ~= "string" then return end
        local host = entry(name)
        host.lastSeen = uptime()
        host.via = via
        if content.full then host.data[content.module] = {} end
        host.data[content.module] = report.apply(host.data[content.module], content.patch)
    end

    --Main 自己的模組資料直接存成本機來源（改名時移除舊名稱）。
    local localName = nil
    local function setLocal(name, modules, snapshot)
        if localName and localName ~= name then server.moduleReports[localName] = nil end
        localName = name
        server.moduleReports[name] = {
            modules = modules,
            data = report.copy(snapshot),
            lastSeen = uptime(),
            isLocal = true
        }
    end

    --依名稱排序的清單：{name, modules, data, secondsAgo, stale, isLocal, via}。
    --過時判斷用這台最後一次任何訊息的時間（server.sources），沒有時用最後一次回報的時間。
    local function getModuleReports()
        local list = {}
        local now = uptime()
        for name, host in pairs(server.moduleReports) do
            local lastSeen = host.lastSeen
            local source = server.sources[name]
            if source and source.lastSeen > lastSeen then lastSeen = source.lastSeen end
            local secondsAgo = now - lastSeen
            table.insert(list, {
                name = name,
                modules = host.modules,
                data = host.data,
                isLocal = host.isLocal or false,
                via = host.via,
                secondsAgo = secondsAgo,
                stale = not host.isLocal and secondsAgo > constants.sourceStaleTime
            })
        end
        table.sort(list, function(a, b) return a.name < b.name end)
        return list
    end

    return {
        setModules = setModules,
        applyReport = applyReport,
        setLocal = setLocal,
        getModuleReports = getModuleReports
    }
end

return setModuleReports
