-- Import section
local parser = require "lib.utils.parser"

local states = require("server.entities.states")
local uptime = require("computer").uptime

local getMachine = require("server.usecases.get-machine")
local getNumberOfProblems = require("server.usecases.get-number-of-problems")
local getEfficiencyPercentage = require("server.usecases.get-efficiency-percentage")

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
        local gtPlusPlus = string.match(sensorInformation[5] or "", "EU") and 7 or 5
        if gtPlusPlus == 7 then gtPlusPlus = string.match(sensorInformation[18] or "", "Problems") and 18 or 7 end
        local problems = getNumberOfProblems(sensorInformation[gtPlusPlus])

        --Running or not: isMachineActive() when the component has it (GT machines), else hasWork() as before.
        --One call either way, so the busy rate of the machine display needs no extra call.
        --TODO: dump in game to confirm isMachineActive exists on gt_machine in GTNH 2.9.2.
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
            probablyUses = multiblock.getWorkMaxProgress() and parser.getInteger(sensorInformation[3]) or 0,
            efficiencyPercentage = getEfficiencyPercentage(sensorInformation[5]),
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
