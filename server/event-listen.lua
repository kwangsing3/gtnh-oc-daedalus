-- Import section

local flags = require("core.flags")
local event = require("event")
local addRobotMachine = require("server.usecases.add-robot-machine")
local serialization = require("serialization")
local computer = require("computer")
local hostname = require("lib.utils.hostname")
local modems = require("lib.utils.modems")
local report = require("lib.utils.report")

local component = require("component")
if not component.isAvailable("modem") then
    error("找不到網卡：主伺服器需要插入網卡或無線網卡才能執行。", 0)
end

local constants = require("configuration.constants")
local portNumber = constants.machineStatusPort
local robotResponseTime = constants.networkResponseTime
local serverResponseTime = constants.networkResponseTime

--

local function listen(server)
    local function updateMachineList(_, address, _)
        local comp = component.proxy(address)
        if comp.type == "waypoint" or comp.type == "gt_machine" or comp.type == "gt_batterybuffer" then
            addRobotMachine(address)
            event.timer(
                robotResponseTime + 0.5,
                function()
                    local file = io.open("/home/NIDAS/settings/known-machines", "r")
                    if file then
                        server.knownMachines = serialization.unserialize(file:read("*a")) or {}
                        file:close()
                    end
                end
            )
        end
    end
    event.listen("component_added", updateMachineList)

    -- Every network card listens; replies go out on the card the message came in on (see lib/utils/modems.lua).
    modems.openAll(portNumber)

    local function isMain()
        -- Identifies as main
        local function identifyAsMainServer(_, localAddress, sender, port, _, messageName)
            if port == portNumber and messageName == "are_you_the_main_server" then
                modems.send(localAddress, sender, portNumber, "I_am_the_main_server")
            end
        end
        event.listen("modem_message", identifyAsMainServer)

        modems.broadcast(portNumber, "get_status")
    end

    if server.serverData.isMain then
        isMain()
    elseif server.serverData.isMain == nil then
        -- Server not configured yet
        -- In case there's no response, server is main
        server.serverData.isMain = true

        local function detectMainServer(_, _, _, port, _, messageName)
            if port == portNumber and messageName == "I_am_the_main_server" then
                server.serverData.isMain = false
            end
        end

        event.listen("modem_message", detectMainServer)
        modems.broadcast(portNumber, "are_you_the_main_server")

        -- Ignores response after timeout
        event.timer(
            serverResponseTime,
            function()
                event.ignore("modem_message", detectMainServer)
                if server.serverData.isMain then
                    isMain()
                end
                server.save()
            end
        )
    else
        -- Server is local
        -- Sends it's statuses
        local function sendStatuses(_, localAddress, sender, port, _, messageName)
            if port == portNumber and messageName == "get_status" then
                local updatedStatuses = {}
                for address, status in pairs(server.statuses.multiblocks) do
                    updatedStatuses[address] = {state = status.state, problems = status.problems}
                end
                -- In pieces that fit a network packet
                for _, text in ipairs(report.chunkTable(updatedStatuses)) do
                    modems.send(localAddress, sender, portNumber, "local_multiblock_statuses", text, hostname.get())
                end
            end
        end
        event.listen("modem_message", sendStatuses)
    end

    -- Reports to the main server. A report arrives directly (modem_message) or relayed by another
    -- computer (server.uplink unwraps relay_report and calls server.handleReport with the original name).
    -- The source name is the last parameter; older versions send no name, the first characters of
    -- the sender's modem address are used instead.
    local handlers = {}
    function handlers.source_heartbeat(_, name, modulesText)
        if type(modulesText) == "string" then
            local ok, modules = pcall(serialization.unserialize, modulesText)
            if ok and type(modules) == "table" then server.moduleReportStore.setModules(name, modules) end
        end
    end
    function handlers.local_multiblock_statuses(_, name, arg)
        local ok, statuses = pcall(serialization.unserialize, arg)
        if not ok or type(statuses) ~= "table" then return end
        for address, status in pairs(statuses) do
            if type(status) == "table" then
                status.source = name
                server.statuses.multiblocks[address] = status
            end
        end
        event.push("notification", arg)
    end
    -- Power reports are kept per source on the main server; other computers only use their own reading.
    function handlers.local_power_status(sender, name, arg)
        local ok, status = pcall(serialization.unserialize, arg)
        if ok and type(status) == "table" then
            server.powerSources[name] = {status = status, address = sender, lastSeen = computer.uptime()}
        end
    end
    function handlers.module_report(sender, name, arg)
        local ok, content = pcall(serialization.unserialize, arg)
        if ok then server.moduleReportStore.applyReport(name, content, sender) end
    end

    function server.handleReport(sender, messageName, name, ...)
        local handler = handlers[messageName]
        if handler == nil or not server.serverData.isMain then return end
        if type(name) ~= "string" or name == "" then name = hostname.fromAddress(sender) end
        server.sources[name] = {address = sender, lastSeen = computer.uptime()}
        local ok, err = pcall(handler, sender, name, ...)
        if not ok and flags.debug then print("回報處理失敗：" .. tostring(err)) end
    end

    -- Parameters before the source name, per message. source_heartbeat: (name) from older versions,
    -- (serialized module list, name) from this one.
    local argCounts = {local_multiblock_statuses = 1, local_power_status = 1, module_report = 1}
    local function receiveReport(_, _, sender, port, _, messageName, ...)
        if port ~= portNumber or handlers[messageName] == nil then return end
        local n = select("#", ...)
        if messageName == "source_heartbeat" then
            local a, b = ...
            if n >= 2 then
                server.handleReport(sender, messageName, b, a)
            else
                server.handleReport(sender, messageName, a)
            end
        else
            local count = argCounts[messageName]
            local args = table.pack(...)
            server.handleReport(sender, messageName, args[count + 1], table.unpack(args, 1, count))
        end
    end
    event.listen("modem_message", receiveReport)
end

return listen
