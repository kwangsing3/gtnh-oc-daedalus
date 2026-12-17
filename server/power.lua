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
    --電力緩衝每 powerReadInterval 秒讀一次（getSensorInformation 每次 1 tick），之間沿用上一次讀值。
    local lastPowerRead, cachedPower, cachedAddress = -math.huge, nil, nil
    local localPowerName = nil

    --Power per source on the main server (see get-power-sources.lua).
    local getPowerSources, getPowerTotal = require("server.usecases.get-power-sources")(namespace)
    power.getPowerSources = getPowerSources
    power.getPowerTotal = getPowerTotal
    local savePowerHistory = require("server.usecases.save-power-history")(namespace)

    --After (re)connecting, send the reading at the next update.
    net.onConnect(function() lastPowerReport = -math.huge end)

    namespace.powerTotalHistory = namespace.powerTotalHistory or {}
    local lastHistorySample = -math.huge

    function power.update(isMain)
        --This computer's own power reading. "None" is what the settings page stores when no buffer is chosen.
        --讀藍波頓統一歸電力控制（使用者定案）：本機有啟用電力控制才讀、才回報；設定一樣是 serverData.powerAddress
        local powerAddress = namespace.serverData.powerAddress
        local okRuntime, runtime = pcall(require, "core.runtime")
        if not (okRuntime and runtime.get("modules.tools.powerControl")) then powerAddress = nil end
        local localPower = nil
        if powerAddress and powerAddress ~= "None" then
            local now = computer.uptime()
            if cachedPower == nil or cachedAddress ~= powerAddress or now - lastPowerRead >= constants.powerReadInterval then
                lastPowerRead, cachedAddress = now, powerAddress
                local okPower, reading = pcall(getPowerStatus, powerAddress, "Lapotronic Supercapacitor")
                if okPower and type(reading) == "table" then
                    cachedPower = reading
                else
                    if flags.debug then print("讀取電力緩衝失敗：" .. tostring(reading)) end
                    cachedPower = {state = states.MISSING}
                end
                if cachedPower.storedEU then
                    pcall(savePowerHistory, cachedPower.storedEU / cachedPower.EUCapacity)
                end
            end
            localPower = cachedPower
            if not isMain and computer.uptime() - lastPowerReport >= constants.powerReportInterval then
                uplink.send("local_power_status", serialization.serialize(localPower))
                lastPowerReport = computer.uptime()
            end
        else
            cachedPower, cachedAddress = nil, nil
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
        --電力監控面板的歷史圖：總儲電比例（Main 是加總，其他主機是本機讀值），每 30 秒一點、留 240 點（2 小時），不存檔。
        local now = computer.uptime()
        if now - lastHistorySample >= 30 then
            local reading = isMain and namespace.statuses.powerTotal or localPower
            local stored, capacity = tonumber(reading and reading.storedEU), tonumber(reading and reading.EUCapacity)
            if stored and capacity and capacity > 0 then
                lastHistorySample = now
                local list = namespace.powerTotalHistory
                table.insert(list, math.floor(stored / capacity * 1000 + 0.5) / 1000)
                while #list > 240 do table.remove(list, 1) end
            end
        end
    end

    return power
end
