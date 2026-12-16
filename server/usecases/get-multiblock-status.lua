-- Import section
local sensor = require("lib.utils.sensor")

local states = require("server.entities.states")
local uptime = require("computer").uptime

local getMachine = require("server.usecases.get-machine")

--

local function exec(address, name, location)
    local multiblock = getMachine(address, name, location)
    if not multiblock.address then
        multiblock.state = states.MISSING
        return multiblock
    end
    local sensorInformation = {}
    if multiblock.getSensorInformation then
        sensorInformation = multiblock:getSensorInformation()
    else
        error("\n-----------------------------------------------------\n偵測到沒有介面的 GT 方塊實體！\n請檢查轉接器旁是否有管線或線纜！\n-----------------------------------------------------")
    end
    if sensorInformation ~= nil then
        --Lines are found by keyword, not by line number: the 2.9.2 format differs from older versions
        --and lines come and go (power use and efficiency only show when > 0), see lib/utils/sensor.lua.
        local problems = sensor.problems(sensorInformation)

        --Running or not: isMachineActive() (from Computronics; for multiblocks GT sets it to mMaxProgresstime > 0,
        --the same as hasWork()), else hasWork(). One call either way, so the busy rate needs no extra call.
        local active
        if multiblock.isMachineActive ~= nil then
            active = multiblock.isMachineActive() and true or false
        else
            active = multiblock:hasWork() and true or false
        end
        local state = {}
        if multiblock:isWorkAllowed() then
            if active then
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

        local status = {
            name = name,
            state = state,
            progress = multiblock.getWorkProgress(),
            maxProgress = multiblock.getWorkMaxProgress(),
            problems = problems,
            probablyUses = sensor.euPerTick(sensorInformation),
            efficiencyPercentage = sensor.efficiency(sensorInformation),
            location = location,
            active = active,
            --When this reading was taken (computer.uptime()); machines are read in turns, see server.update().
            sampledAt = uptime()
        }
        return status
    else
        return {state = states.MISSING}
    end
end

return exec
