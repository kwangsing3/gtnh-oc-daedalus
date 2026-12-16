--Machines of the sub-hosts, on the main server. Each server reports the machines it reads as module report
--"server" = {[address] = name} (sent only when it changes; see server/machines.lua), so the main server
--always knows the current list of every sub-host.
--No 失聯 state and no old data (the user's decision): a machine is dropped from namespace.statuses.multiblocks
--when its sub-host no longer lists it or stops reporting (stale), and remote machines are never saved.
--Sub-hosts on versions without the list keep their machines while they report.
--  local remote = require("server.remote-machines")(namespace)
--  remote.update()   prunes statuses and sets core.state "remoteMachines" = {[address] = {name, source}}
local computer = require("computer")
local constants = require("configuration.constants")
local state = require("core.state")

return function(namespace)
    local remote = {}

    local function hostSecondsAgo(name, host)
        local lastSeen = host.lastSeen or 0
        local source = namespace.sources[name]
        if source and source.lastSeen > lastSeen then lastSeen = source.lastSeen end
        return computer.uptime() - lastSeen
    end

    function remote.update()
        local lists = {}   --[host] = {[address] = name} for hosts that send the list
        local alive = {}   --[host] = true when it reported recently
        for name, host in pairs(namespace.moduleReports or {}) do
            if not host.isLocal and hostSecondsAgo(name, host) <= constants.sourceStaleTime then
                alive[name] = true
                if type(host.data) == "table" and type(host.data.server) == "table" then
                    lists[name] = host.data.server
                end
            end
        end
        --Statuses that arrive before the first module report: the sender is alive.
        for name, source in pairs(namespace.sources or {}) do
            if computer.uptime() - source.lastSeen <= constants.sourceStaleTime then alive[name] = true end
        end

        local machines = {}
        for address, status in pairs(namespace.statuses.multiblocks) do
            local source = type(status) == "table" and status.source or nil
            if source ~= nil then
                local list = lists[source]
                local keep
                if list ~= nil then keep = type(list[address]) == "string" else keep = alive[source] == true end
                if keep then
                    machines[address] = {name = (list and list[address]) or status.name or address:sub(1, 8), source = source}
                else
                    namespace.statuses.multiblocks[address] = nil
                end
            end
        end
        --Listed machines whose status has not arrived yet are already selectable.
        for host, list in pairs(lists) do
            for address, name in pairs(list) do
                if type(address) == "string" and address:sub(1, 1) ~= "_" and machines[address] == nil and namespace.knownMachines[address] == nil then
                    machines[address] = {name = tostring(name), source = host}
                end
            end
        end
        state.set("remoteMachines", machines)
    end

    return remote
end
