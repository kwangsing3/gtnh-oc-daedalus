-- Power readings kept per source on the main server, and their total.
-- server.powerSources[name] = {status = LSC status, address = modem address or nil, lastSeen = computer.uptime(), isLocal = bool}

local uptime = require("computer").uptime
local states = require("server.entities.states")
local constants = require("configuration.constants")

--

local sumFields = {"storedEU", "EUCapacity", "EUIn", "EUOut", "passiveLoss", "problems"}

--States arrive serialized from other computers, so compare by name, not by table.
local function stateName(status)
    return status and status.state and status.state.name
end

local function setGetPowerSources(server)
    --List sorted by name: {name, address, isLocal, secondsAgo, stale, status}.
    local function getPowerSources()
        local list = {}
        local now = uptime()
        for name, source in pairs(server.powerSources) do
            local secondsAgo = now - source.lastSeen
            table.insert(
                list,
                {
                    name = name,
                    address = source.address,
                    isLocal = source.isLocal or false,
                    secondsAgo = secondsAgo,
                    stale = secondsAgo > constants.sourceStaleTime,
                    status = source.status
                }
            )
        end
        table.sort(list, function(a, b) return a.name < b.name end)
        return list
    end

    --Total of the sources that are not stale and have a reading.
    --Wireless EU is one shared network, so it takes the largest value instead of the sum.
    local function getPowerTotal(list)
        list = list or getPowerSources()
        local total = {name = "All", state = states.MISSING, wirelessEU = 0, sources = 0, staleSources = 0}
        for _, field in ipairs(sumFields) do
            total[field] = 0
        end
        local anyOff = false
        for _, source in ipairs(list) do
            local status = source.status
            if source.stale then
                total.staleSources = total.staleSources + 1
            elseif status and stateName(status) ~= states.MISSING.name and status.storedEU then
                total.sources = total.sources + 1
                for _, field in ipairs(sumFields) do
                    total[field] = total[field] + (tonumber(status[field]) or 0)
                end
                total.wirelessEU = math.max(total.wirelessEU, tonumber(status.wirelessEU) or 0)
                if stateName(status) == states.OFF.name then
                    anyOff = true
                end
            end
        end
        if total.sources > 0 then
            total.state = anyOff and states.OFF or states.ON
            if total.problems > 0 then
                total.state = states.BROKEN
            end
        end
        return total
    end

    return getPowerSources, getPowerTotal
end

return setGetPowerSources
