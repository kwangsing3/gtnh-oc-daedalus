--Data for the monitor panels (lib/graphics/panels.lua), by key. The main server builds every key from what it
--already has; other computers build what they have themselves (their own host and module reports) and get
--the rest from the main server through server/downlink.lua (display hosts).
--Keys:
--  "hosts"                  topology-view collect() list: {{node = {...}, depth}, ...}
--  "machines"               {{address, name, source, state, problems, active, m10, stuck}, ...} sorted by name
--  "power"                  {total = powerTotal, sources = powerSources}
--  "index"                  {{host = name, modules = {module paths with report data}}, ...} for the panel menu
--  "report|<host>|<module>" that host's module report data (the table the module publishes)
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
            if type(status) == "table" then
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
                    m10 = tonumber(util.m10),
                    stuck = util.stuck
                })
            end
        end
        table.sort(list, function(a, b) return a.name < b.name end)
        return list
    end

    function builders.power()
        return {total = namespace.statuses.powerTotal or namespace.statuses.power, sources = namespace.statuses.powerSources}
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
            local ok, data
            if host then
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
