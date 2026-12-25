-- Import section
local gtMachine = require("lib.components.gtMachine")
local purification = require("lib.components.purification")

local states = require("server.entities.states")
local uptime = require("computer").uptime

local getMachine = require("server.usecases.get-machine")

--

--One machine's status. The reading itself (which methods, the sensor text by keyword) is in
--lib/components/gtMachine.lua.
local function exec(address, name, location)
    local multiblock = getMachine(address, name, location)
    if not multiblock.address then
        multiblock.state = states.MISSING
        return multiblock
    end
    local reading, reason = gtMachine.read(multiblock)
    if reading == nil and reason == "no interface" then
        error("\n-----------------------------------------------------\n偵測到沒有介面的 GT 方塊實體！\n請檢查適配器旁是否有管線或線纜！\n-----------------------------------------------------")
    end
    if reading == nil then return {state = states.MISSING} end
    return {
        name = name,
        state = gtMachine.state(reading),
        progress = reading.progress,
        maxProgress = reading.maxProgress,
        problems = reading.problems,
        probablyUses = reading.euPerTick,
        efficiencyPercentage = reading.efficiency,
        location = location,
        active = reading.active,
        --淨水廠的主控與單元：機器面板、忙碌率、HUD 略過（它們沒有維修與耗電那幾行，有自己的面板）
        purification = purification.isPurification(reading.lines) or nil,
        --When this reading was taken (computer.uptime()); machines are read in turns, see server.update().
        sampledAt = uptime()
    }
end

return exec
