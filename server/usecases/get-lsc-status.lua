-- Import section

local parser = require("lib.utils.parser")
local sensor = require("lib.utils.sensor")

local states = require("server.entities.states")

local getMachine = require("server.usecases.get-machine")
local getNumberOfProblems = require("server.usecases.get-number-of-problems")

--

local function exec(address, name, location)
    local lsc = getMachine(address, name, location, require("server.entities.mocks.mock-lsc"))
    if not lsc.address then
        lsc.state = states.MISSING
        return lsc
    end

    local sensorInformation = lsc:getSensorInformation()
    if sensorInformation ~= nil then
        --getSensorInformation() is not a direct call (one tick each), so it is called once and the line count reused.
        local lineCount = #sensorInformation
        --Check for battery buffer: 2.9.2 has stored and capacity in line 2, separated by backslashes.
        if require("component").list()[address] == "gt_batterybuffer" then
            local energyData = sensor.splitBackslash(sensorInformation[2])
            if #energyData < 2 then energyData = parser.split(sensorInformation[3] or "", "/") end
            sensorInformation[2] = energyData[1]
            sensorInformation[3] = energyData[2]
        --Ergon Addition
        elseif string.match(sensorInformation[2] or "", "Ergon") then
            sensorInformation[2] = sensorInformation[3]
            sensorInformation[3] = sensorInformation[4]
        end
        --Maintenance: the line holding maintenance_status.bad / .ok; older formats fall back to the old line numbers.
        local problems = sensor.maintenance(sensorInformation)
        if problems == nil then
            if lineCount > 16 then
                problems = getNumberOfProblems(sensorInformation[13])
            else
                problems = getNumberOfProblems(sensorInformation[9])
            end
        end

        local state = nil
        if lsc:isWorkAllowed() then
            if lsc:hasWork() then
                state = states.ON
            else
                state = states.IDLE
            end
        else
            state = states.OFF
        end

        if problems > 0 then
            state = states.BROKEN
        end
        local status = nil
        if lineCount > 20 then
            status = {
            name = name,
            state = state,
            storedEU = parser.getInteger(sensorInformation[2]),
            EUCapacity = parser.getInteger(sensorInformation[5]),
            problems = problems,
            passiveLoss = parser.getInteger(sensorInformation[7] or 0),
            location = location,
            EUIn = parser.getInteger(sensorInformation[8] or 0),
            EUOut = parser.getInteger(sensorInformation[9] or 0),
            wirelessEU = parser.getInteger(sensorInformation[23] or 0)
        }
        elseif lineCount > 16 then
            status = {
            name = name,
            state = state,
            storedEU = parser.getInteger(sensorInformation[2]),
            EUCapacity = parser.getInteger(sensorInformation[5]),
            problems = problems,
            passiveLoss = parser.getInteger(sensorInformation[7] or 0),
            location = location,
            EUIn = parser.getInteger(sensorInformation[8] or 0),
            EUOut = parser.getInteger(sensorInformation[9] or 0),
            wirelessEU = parser.getInteger(sensorInformation[18] or 0)
        }
        else
            status = {
            name = name,
            state = state,
            storedEU = parser.getInteger(sensorInformation[2]),
            EUCapacity = parser.getInteger(sensorInformation[3]),
            problems = problems,
            passiveLoss = parser.getInteger(sensorInformation[4] or 0),
            location = location,
            EUIn = parser.getInteger(sensorInformation[5] or 0),
            EUOut = parser.getInteger(sensorInformation[6] or 0),
            wirelessEU = parser.getInteger(sensorInformation[15] or 0)
        }
        end
        return status
    else
        return {state = states.MISSING}
    end
end

return exec
