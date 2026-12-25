--Data for the monitor panels (lib/graphics/panels.lua), by key. The main server builds every key from what it
--already has; other computers build what they have themselves (their own host and module reports) and get
--the rest from the main server through server/downlink.lua (display hosts).
--Keys:
--  "hosts"                  topology-view collect() list: {{node = {...}, depth}, ...}
--  "machines"               {{address, name, source, state, problems, active, m10, h1, eu10, euH1, stuck, location}, ...}
--                           sorted by name; eu10／euH1 = 近 10 分／1 小時平均 EU/t，location = {x, y, z} 或 nil
--  "power"                  {total = powerTotal, sources = powerSources}
--  "index"                  {{host = name, modules = {module paths with report data}}, ...} for the panel menu
--  "report|<host>|<module>" that host's module report data (the table the module publishes)
--  "module|<module>"        {host, data}：本機有這個模組的回報就用本機的，否則（Main 上）依名稱第一台有回報的主機
--  local feed = require("server.feed")(namespace, {topology = view})
--  feed.build(keys) -> {[key] = data}   (keys missing or failing are left out)
local state = require("core.state")
local report = require("lib.utils.report")
local hostname = require("lib.utils.hostname")

return function(namespace, deps)
    local feed = {}

    local function isMain()
        return namespace.serverData and namespace.serverData.isMain == true
    end

    --Module reports by host name: [host] = data table ({[module path] = data}).
    local function reportsByHost()
        local hosts = {}
        if isMain() then
            local ok, list = pcall(namespace.moduleReportStore.getModuleReports)
            if ok and type(list) == "table" then
                for _, entry in ipairs(list) do
                    if type(entry.data) == "table" then hosts[tostring(entry.name)] = entry.data end
                end
            end
        end
        --This computer's own data is always current here.
        local okSnapshot, own = pcall(report.snapshot)
        if okSnapshot and type(own) == "table" then hosts[hostname.get()] = own end
        return hosts
    end

    local builders = {}

    function builders.hosts()
        return deps.topology.collect()
    end

    function builders.machines()
        local names = state.allMachines()
        local utilization = {}
        for _, data in pairs(reportsByHost()) do
            local display = data["modules.displays.machineDisplay"]
            if type(display) == "table" then
                for address, entry in pairs(display) do
                    if type(entry) == "table" then utilization[address] = entry end
                end
            end
        end
        local list = {}
        for address, status in pairs(namespace.statuses.multiblocks or {}) do
            if type(status) == "table" and not status.purification then --淨水廠有自己的面板
                local machine = names[address] or {}
                local util = utilization[address] or {}
                local stateName = type(status.state) == "table" and status.state.name or status.state
                table.insert(list, {
                    address = address,
                    name = tostring(machine.name or status.name or address:sub(1, 8)),
                    source = status.source,
                    state = stateName and tostring(stateName) or nil,
                    problems = tonumber(status.problems),
                    active = status.active,
                    m10 = tonumber(util.m10), -- 忙碌率 0～100（machinePanel 也收 0～1）
                    h1 = tonumber(util.h1),
                    eu10 = tonumber(util.e10), -- 平均 EU/t（機器顯示回報，子主機自己算好送來）
                    euH1 = tonumber(util.eh1),
                    stuck = util.stuck,
                    location = status.location or machine.location
                })
            end
        end
        table.sort(list, function(a, b) return a.name < b.name end)
        return list
    end

    --電力監控面板（lib/graphics/powerPanel.lua）：加總、各來源（加上到 Main 的跳數 depth）、總儲電歷史。
    --非 Main 只有本機讀值，當成一個來源。
    function builders.power()
        local sources = namespace.statuses.powerSources
        if sources == nil and type(namespace.statuses.power) == "table" and namespace.statuses.power.storedEU then
            sources = {{name = hostname.get(), isLocal = true, secondsAgo = 0, stale = false, status = namespace.statuses.power}}
        end
        local list = {}
        local hosts = reportsByHost()
        for _, source in ipairs(sources or {}) do
            local entry = {}
            for k, v in pairs(source) do entry[k] = v end
            local server = hosts[tostring(source.name)] and hosts[tostring(source.name)].server
            local host = type(server) == "table" and server._host or nil
            entry.depth = type(host) == "table" and tonumber(host.depth) or nil
            entry.secondsAgo = math.floor((tonumber(source.secondsAgo) or 0) / 5) * 5 --每 5 秒一格，畫面才不會每次都重畫
            table.insert(list, entry)
        end
        return {total = namespace.statuses.powerTotal or namespace.statuses.power, sources = list,
            history = namespace.powerTotalHistory}
    end

    function builders.index()
        local index = {}
        for host, data in pairs(reportsByHost()) do
            local modules = {}
            for module in pairs(data) do
                if module ~= "server" then table.insert(modules, module) end
            end
            table.sort(modules)
            table.insert(index, {host = host, modules = modules})
        end
        table.sort(index, function(a, b) return a.host < b.host end)
        return index
    end

    function feed.build(keys)
        local result = {}
        local hosts = nil
        for _, key in ipairs(keys or {}) do
            local host, module = tostring(key):match("^report|(.-)|(.+)$")
            local wanted = tostring(key):match("^module|(.+)$")
            local ok, data
            if wanted then
                hosts = hosts or reportsByHost()
                local own = hostname.get()
                if hosts[own] and hosts[own][wanted] ~= nil then
                    ok, data = true, {host = own, data = hosts[own][wanted]}
                else
                    local names = {}
                    for name, reports in pairs(hosts) do
                        if reports[wanted] ~= nil then table.insert(names, name) end
                    end
                    table.sort(names)
                    if names[1] then ok, data = true, {host = names[1], data = hosts[names[1]][wanted]} end
                end
            elseif host then
                hosts = hosts or reportsByHost()
                ok, data = true, hosts[host] and hosts[host][module]
            elseif builders[key] then
                ok, data = pcall(builders[key])
            end
            if ok and data ~= nil then result[key] = data end
        end
        return result
    end

    return feed
end
