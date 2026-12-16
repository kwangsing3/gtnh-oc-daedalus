-- Import section

local flags = require("core.flags")
local component = require("component")
if not component.isAvailable("modem") then
    error("找不到網卡：主伺服器需要插入網卡或無線網卡才能執行。", 0)
end
local serialization = require("serialization")
local event = require("event")
local computer = require("computer")
local hostname = require("lib.utils.hostname")
local report = require("lib.utils.report")

local getMultiblockStatus = require("server.usecases.get-multiblock-status")
local getPowerStatus = require("server.usecases.get-lsc-status")
local states = require("server.entities.states")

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
    --Main server only: module reports by source name (this computer included), see server.usecases.get-module-reports.
    --Not saved, like sources.
    moduleReports = {},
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
        namespace.statuses.multiblocks = namespace.statuses.multiblocks or {}
        --Read times are computer.uptime() of the previous boot: drop them so old readings are not taken as new samples.
        for _, status in pairs(namespace.statuses.multiblocks) do
            if type(status) == "table" then status.sampledAt = nil end
        end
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

namespace.moduleReportStore = require("server.usecases.get-module-reports")(namespace)

--Sets up the event listeners for the server
require("server.event-listen")(namespace)

--Connection to the main server for non-main servers (direct or relayed), see server/uplink.lua.
local uplink = require("server.uplink")(namespace)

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

--Module reports per source on the main server: list sorted by name {name, modules, data, secondsAgo, stale, isLocal, via}.
server.getModuleReports = namespace.moduleReportStore.getModuleReports
--Uplink of this computer: {mode = "main"|"direct"|"relay"|"searching", parent, depth, path}.
server.getUplinkStatus = uplink.status
--Last wiring problem seen in the past 30 seconds (message) or nil, for the menu (see server.update).
function server.getProblem()
    local problem = namespace.problem
    if problem and computer.uptime() - problem.at < 30 then return problem.message end
    return nil
end

--For the menu's status bar and 回報來源 tab.
function server.isMain()
    return namespace.serverData.isMain == true
end
namespace.getUplinkStatus = uplink.status

local savePowerHistory = require("server.usecases.save-power-history")(namespace)

local savingInterval = 500
local savingCounter = savingInterval
local lastHeartbeat = -math.huge
local lastPowerReport = -math.huge
local lastModuleReport = -math.huge
local lastFullModuleReport = -math.huge
local localPowerName = nil
local readQueue = {}

--Machine statuses can be many: send them in pieces that fit a network packet (see report.chunkTable).
local function sendStatuses(statuses)
    for _, text in ipairs(report.chunkTable(statuses)) do
        if not uplink.send("local_multiblock_statuses", text) and flags.debug then
            print("機器狀態未送出（未連上或超過封包上限）")
        end
    end
end

local function sendHeartbeat()
    uplink.send("source_heartbeat", serialization.serialize(report.getEnabledModules()))
    lastHeartbeat = computer.uptime()
end

--After connecting to an uplink (or when the main server restarted), send everything again:
--statuses are otherwise only sent when they change.
uplink.onConnect(function()
    local all = {}
    for address, status in pairs(namespace.statuses.multiblocks) do
        if status.source == nil then
            all[address] = {state = status.state, problems = status.problems, name = status.name, location = status.location}
        end
    end
    sendHeartbeat()
    if next(all) ~= nil then sendStatuses(all) end
    lastPowerReport = -math.huge
    report.resend()
    lastModuleReport = -math.huge
end)

--Machines are read in turns, constants.machineReadsPerUpdate per update, so many machines do not slow every update.
local function nextMachinesToRead()
    local batch = {}
    for _ = 1, constants.machineReadsPerUpdate do
        if #readQueue == 0 then
            if #batch > 0 then break end
            for address in pairs(namespace.knownMachines or {}) do
                table.insert(readQueue, address)
            end
            if #readQueue == 0 then break end
        end
        local address = table.remove(readQueue)
        if namespace.knownMachines[address] then table.insert(batch, address) end
    end
    return batch
end

local function sendModuleReports()
    local now = computer.uptime()
    if now - lastModuleReport < constants.moduleReportInterval then return end
    lastModuleReport = now
    if namespace.serverData.isMain then
        namespace.moduleReportStore.setLocal(hostname.get(), report.getEnabledModules(), report.snapshot())
        return
    end
    local status = uplink.status()
    if status.mode ~= "direct" and status.mode ~= "relay" then return end
    local full = now - lastFullModuleReport >= constants.moduleFullReportInterval
    if full then lastFullModuleReport = now end
    for _, text in ipairs(report.collect(full)) do
        uplink.send("module_report", text)
    end
end

function server.update()
    local shouldBroadcastStatuses = false
    local statusesToBroadcast = {}

    uplink.update()
    for _, address in ipairs(nextMachinesToRead()) do
        local machine = namespace.knownMachines[address]
        --A reading that fails (unexpected sensor text, machine removed mid-call) keeps the previous status
        --instead of stopping the whole server loop.
        local okRead, multiblockStatus = pcall(getMultiblockStatus, address, machine.name, machine.location)
        if not okRead then
            --Wiring problems (e.g. "偵測到沒有介面") no longer stop the program: they are kept for the menu,
            --which marks the server as 錯誤 and shows the message (server.getProblem).
            if tostring(multiblockStatus):find("偵測到沒有介面", 1, true) then
                namespace.problem = {message = tostring(machine.name) .. "：" .. tostring(multiblockStatus), at = computer.uptime()}
            end
            if flags.debug then print("讀取機器失敗 " .. tostring(machine.name) .. "：" .. tostring(multiblockStatus)) end
            multiblockStatus = namespace.statuses.multiblocks[address] or {state = states.MISSING}
        end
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
            sendStatuses(statusesToBroadcast)
        end
    end

    --This computer's own power reading. "None" is what the settings page stores when no buffer is chosen.
    local powerAddress = namespace.serverData.powerAddress
    local localPower = nil
    if powerAddress and powerAddress ~= "None" then
        local okPower, power = pcall(getPowerStatus, powerAddress, "Lapotronic Supercapacitor")
        if okPower and type(power) == "table" then
            localPower = power
        else
            if flags.debug then print("讀取電力緩衝失敗：" .. tostring(power)) end
            localPower = {state = states.MISSING}
        end
        if not namespace.serverData.isMain and computer.uptime() - lastPowerReport >= constants.powerReportInterval then
            uplink.send("local_power_status", serialization.serialize(localPower))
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
        sendHeartbeat()
    end
    sendModuleReports()
    if namespace.serverData.isMain then
        namespace.statuses.moduleReports = namespace.moduleReportStore.getModuleReports()
    else
        namespace.statuses.moduleReports = nil
    end
    if savingCounter == savingInterval then
        namespace.save()
        savingCounter = 0
    end
    savingCounter = savingCounter + 1
    return namespace.statuses
end

return server
