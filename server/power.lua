--Power reading of the main server module, split out of server/init.lua: this computer's buffer, the
--report to the main server, power history, and on the main server the per-source list and total.
--  local power = require("server.power")(namespace, uplink, net)
--  power.update(isMain)   sets namespace.statuses.power / powerSources / powerTotal
local serialization = require("serialization")
local computer = require("computer")
local constants = require("configuration.constants")
local hostname = require("lib.utils.hostname")
local flags = require("core.flags")
local states = require("server.entities.states")
local getPowerStatus = require("server.usecases.get-lsc-status")

return function(namespace, uplink, net)
    local power = {}
    local lastPowerReport = -math.huge
    local localPowerName = nil

    --Power per source on the main server (see get-power-sources.lua).
    local getPowerSources, getPowerTotal = require("server.usecases.get-power-sources")(namespace)
    power.getPowerSources = getPowerSources
    power.getPowerTotal = getPowerTotal
    local savePowerHistory = require("server.usecases.save-power-history")(namespace)

    --After (re)connecting, send the reading at the next update.
    net.onConnect(function() lastPowerReport = -math.huge end)

    function power.update(isMain)
        --This computer's own power reading. "None" is what the settings page stores when no buffer is chosen.
        local powerAddress = namespace.serverData.powerAddress
        local localPower = nil
        if powerAddress and powerAddress ~= "None" then
            local okPower, reading = pcall(getPowerStatus, powerAddress, "Lapotronic Supercapacitor")
            if okPower and type(reading) == "table" then
                localPower = reading
            else
                if flags.debug then print("讀取電力緩衝失敗：" .. tostring(reading)) end
                localPower = {state = states.MISSING}
            end
            if not isMain and computer.uptime() - lastPowerReport >= constants.powerReportInterval then
                uplink.send("local_power_status", serialization.serialize(localPower))
                lastPowerReport = computer.uptime()
            end
            if localPower.storedEU then
                savePowerHistory(localPower.storedEU / localPower.EUCapacity)
            end
        end

        if isMain then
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
    end

    return power
end
