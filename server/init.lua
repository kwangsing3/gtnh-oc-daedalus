-- Import section

local component = require("component")
if not component.isAvailable("modem") then
    error("找不到網卡：主伺服器需要插入網卡或無線網卡才能執行。", 0)
end
local modem = component.modem
local serialization = require("serialization")
local event = require("event")
local computer = require("computer")
local hostname = require("lib.utils.hostname")

local getMultiblockStatus = require("server.usecases.get-multiblock-status")
local getPowerStatus = require("server.usecases.get-lsc-status")

local constants = require("configuration.constants")
local portNumber = constants.machineStatusPort
local timeScales = constants.scalesInSeconds

local namespace = {
    serverData = {},
    knownMachines = {},
    statuses = {multiblocks = {}, power = {}},
    --Main server only: reporting computers by source name -> {address = modem address, lastSeen = computer.uptime()}.
    --Not saved: uptime restarts at every boot.
    sources = {},
    --Main server only: power readings by source name (this computer included), see server.usecases.get-power-sources.
    --Not saved, like sources.
    powerSources = {},
    powerHistory = {}
}
for _, scale in ipairs(timeScales) do
    namespace.powerHistory[scale] = {}
end

local server = {}

--

function namespace.save()
    local file = io.open("/home/NIDAS/settings/serverData", "w")
    if file then
        file:write(serialization.serialize(namespace.serverData))
        file:close()
    end
    file = io.open("/home/NIDAS/settings/machineData", "w")
    if file then
        --powerSources/powerTotal are rebuilt every update from live reports, so they are not saved.
        file:write(serialization.serialize({multiblocks = namespace.statuses.multiblocks, power = namespace.statuses.power}))
        file:close()
    end
    file = io.open("/home/NIDAS/settings/known-machines", "w")
    if file then
        file:write(serialization.serialize(namespace.knownMachines))
        file:close()
    end
    file = io.open("/home/NIDAS/settings/power-history", "w")
    if file then
        file:write(serialization.serialize(namespace.powerHistory))
        file:close()
    end
end

local function load()
    local file = io.open("/home/NIDAS/settings/serverData", "r")
    if file then
        namespace.serverData = serialization.unserialize(file:read("*a")) or {}
        file:close()
    end
    file = io.open("/home/NIDAS/settings/machineData", "r")
    if file then
        namespace.statuses = serialization.unserialize(file:read("*a")) or {multiblocks = {}, power = {}}
        file:close()
    end
    file = io.open("/home/NIDAS/settings/known-machines", "r")
    if file then
        namespace.knownMachines = serialization.unserialize(file:read("*a")) or {}
        file:close()
    end
    file = io.open("/home/NIDAS/settings/power-history", "r")
    if file then
        namespace.powerHistory = serialization.unserialize(file:read("*a")) or {}
        for _, scale in ipairs(timeScales) do
            namespace.powerHistory[scale] = namespace.powerHistory[scale] or {}
        end
        file:close()
    end
end
load()

--Sets up the event listeners for the server
require("server.event-listen")(namespace)

-- Sets up configuration menu for the server
local configure = require("server.configure")(namespace)
function server.configure(x, y, _, _, _, page)
    return configure(x, y, page)
end

server.getPowerHistory = require("server.usecases.get-power-history")(namespace)

--Reporting computers seen by the main server, for the overview (and tablets later).
--Returns a list sorted by name: {name, address, secondsAgo, stale}.
function namespace.getSources()
    local list = {}
    local now = computer.uptime()
    for name, source in pairs(namespace.sources) do
        local secondsAgo = now - source.lastSeen
        table.insert(
            list,
            {name = name, address = source.address, secondsAgo = secondsAgo, stale = secondsAgo > constants.sourceStaleTime}
        )
    end
    table.sort(list, function(a, b) return a.name < b.name end)
    return list
end
server.getSources = namespace.getSources

--Power per source on the main server, for the HUD power display, tablets and the web later.
--server.getPowerSources(): list sorted by name {name, address, isLocal, secondsAgo, stale, status}
--server.getPowerTotal([list]): sum of the sources that are not stale (see get-power-sources.lua)
local getPowerSources, getPowerTotal = require("server.usecases.get-power-sources")(namespace)
server.getPowerSources = getPowerSources
server.getPowerTotal = getPowerTotal

local savePowerHistory = require("server.usecases.save-power-history")(namespace)

local savingInterval = 500
local savingCounter = savingInterval
local lastHeartbeat = -math.huge
local lastPowerReport = -math.huge
local localPowerName = nil
function server.update()
    local shouldBroadcastStatuses = false
    local statusesToBroadcast = {}

    for address, machine in pairs(namespace.knownMachines or {}) do
        local multiblockStatus = getMultiblockStatus(address, machine.name, machine.location)
        namespace.statuses.multiblocks[address] = namespace.statuses.multiblocks[address] or {}

        if multiblockStatus.state ~= namespace.statuses.multiblocks[address].state then
            shouldBroadcastStatuses = true
            statusesToBroadcast[address] = {
                state = multiblockStatus.state,
                problems = multiblockStatus.problems,
                name = machine.name,
                location = machine.location
            }
        end

        namespace.statuses.multiblocks[address] = multiblockStatus
    end
    if shouldBroadcastStatuses then
        if namespace.serverData.isMain then
            event.push("notification", serialization.serialize(statusesToBroadcast))
        else
            modem.broadcast(portNumber, "local_multiblock_statuses", serialization.serialize(statusesToBroadcast), hostname.get())
        end
    end

    --This computer's own power reading. "None" is what the settings page stores when no buffer is chosen.
    local powerAddress = namespace.serverData.powerAddress
    local localPower = nil
    if powerAddress and powerAddress ~= "None" then
        localPower = getPowerStatus(powerAddress, "Lapotronic Supercapacitor")
        if not namespace.serverData.isMain and computer.uptime() - lastPowerReport >= constants.powerReportInterval then
            modem.broadcast(portNumber, "local_power_status", serialization.serialize(localPower), hostname.get())
            lastPowerReport = computer.uptime()
        end
        if localPower.storedEU then
            savePowerHistory(localPower.storedEU / localPower.EUCapacity)
        end
    end

    if namespace.serverData.isMain then
        --The main server's own reading is one more source, under its own host name.
        local name = hostname.get()
        if localPowerName and localPowerName ~= name then
            namespace.powerSources[localPowerName] = nil
        end
        if localPower then
            namespace.powerSources[name] = {status = localPower, lastSeen = computer.uptime(), isLocal = true}
            localPowerName = name
        elseif localPowerName then
            namespace.powerSources[localPowerName] = nil
            localPowerName = nil
        end
        namespace.statuses.powerSources = getPowerSources()
        namespace.statuses.powerTotal = getPowerTotal(namespace.statuses.powerSources)
        --Modules that read one value (power control, HUD on older settings): own reading, else the total.
        namespace.statuses.power = localPower or namespace.statuses.powerTotal
    else
        namespace.statuses.powerSources = nil
        namespace.statuses.powerTotal = nil
        namespace.statuses.power = localPower
    end
    --Statuses are only sent when they change, so also tell the main server regularly that this computer is alive.
    if not namespace.serverData.isMain and computer.uptime() - lastHeartbeat >= constants.sourceHeartbeatInterval then
        modem.broadcast(portNumber, "source_heartbeat", hostname.get())
        lastHeartbeat = computer.uptime()
    end
    if savingCounter == savingInterval then
        namespace.save()
        savingCounter = 0
    end
    savingCounter = savingCounter + 1
    return namespace.statuses
end

return server
