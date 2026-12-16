-- Import section

local event = require("event")
local addRobotMachine = require("server.usecases.add-robot-machine")
local serialization = require("serialization")
local computer = require("computer")
local hostname = require("lib.utils.hostname")

local component = require("component")
if not component.isAvailable("modem") then
    error("找不到網卡：主伺服器需要插入網卡或無線網卡才能執行。", 0)
end
local modem = component.modem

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

    modem.open(portNumber)

    local function isMain()
        -- Identifies as main
        local function identifyAsMainServer(_, _, sender, port, _, messageName)
            if port == portNumber and messageName == "are_you_the_main_server" then
                modem.send(sender, portNumber, "I_am_the_main_server")
            end
        end
        event.listen("modem_message", identifyAsMainServer)

        -- Remembers when each reporting computer was last heard from, by its source name.
        -- Older versions send no name: the first characters of their modem address are used instead.
        local reportMessages = {
            local_multiblock_statuses = 2,
            local_power_status = 2,
            source_heartbeat = 1
        }
        local function recordSource(_, _, sender, port, _, messageName, ...)
            local nameIndex = reportMessages[messageName]
            if port ~= portNumber or not nameIndex then
                return
            end
            local name = select(nameIndex, ...)
            if type(name) ~= "string" or name == "" then
                name = hostname.fromAddress(sender)
            end
            server.sources[name] = {address = sender, lastSeen = computer.uptime()}
        end
        event.listen("modem_message", recordSource)

        -- Gets other server statuses
        local function updateMachineStatuses(_, _, sender, port, _, messageName, arg, name)
            if port == portNumber and messageName == "local_multiblock_statuses" then
                local statuses = serialization.unserialize(arg) or {}
                local source = (type(name) == "string" and name ~= "") and name or hostname.fromAddress(sender)
                for address, status in pairs(statuses) do
                    status.source = source
                    server.statuses.multiblocks[address] = status
                end
                event.push("notification", arg)
            end
        end
        event.listen("modem_message", updateMachineStatuses)
        modem.broadcast(portNumber, "get_status")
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
        modem.broadcast(portNumber, "are_you_the_main_server")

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
        local function sendStatuses(_, _, sender, port, _, messageName)
            if port == portNumber and messageName == "get_status" then
                local updatedStatuses = {}
                for address, status in pairs(server.statuses.multiblocks) do
                    updatedStatuses[address] = {state = status.state, problems = status.problems}
                end
                modem.send(
                    sender,
                    portNumber,
                    "local_multiblock_statuses",
                    serialization.serialize(updatedStatuses),
                    hostname.get()
                )
            end
        end
        event.listen("modem_message", sendStatuses)
    end

    -- Power reports are kept per source on the main server; other computers only use their own reading.
    local function updatePowerStatus(_, _, sender, port, _, messageName, arg, name)
        if port == portNumber and messageName == "local_power_status" and server.serverData.isMain then
            local status = serialization.unserialize(arg)
            if type(status) == "table" then
                if type(name) ~= "string" or name == "" then
                    name = hostname.fromAddress(sender)
                end
                server.powerSources[name] = {status = status, address = sender, lastSeen = computer.uptime()}
            end
        end
    end
    event.listen("modem_message", updatePowerStatus)
end

return listen
