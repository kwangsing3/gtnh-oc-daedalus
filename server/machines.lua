--Machine reading of the main server module, split out of server/init.lua.
--Machines are read in turns, constants.machineReadsPerUpdate per update, so many machines do not slow every update.
--  local machines = require("server.machines")(namespace)
--  machines.update() -> changed statuses ([address] = {state, problems, name, location}) or nil
local computer = require("computer")
local constants = require("configuration.constants")
local flags = require("core.flags")
local states = require("server.entities.states")
local getMultiblockStatus = require("server.usecases.get-multiblock-status")

return function(namespace)
    local machines = {}
    local readQueue = {}
    --每 machineRoundSeconds 秒最多開始一輪：一輪把全部機器排進佇列，每次 update 讀 machineReadsPerUpdate 台，
    --讀完就等到下一輪（以前讀完馬上重讀，機器多時每圈都在等非 direct 呼叫）。
    local roundStartedAt = -math.huge
    --停機（OFF）或維修中（BROKEN）的機器每 slowMachineSeconds（300）秒才讀一次（使用者定案），其他每輪都讀。
    --代價：這類機器重新開機或修好後，最久要 5 分鐘畫面才會變。
    local slowReadAt = {} --[address] = 上次讀這台慢速機器的時間
    local function isSlow(address)
        local status = namespace.statuses and namespace.statuses.multiblocks and namespace.statuses.multiblocks[address]
        local name = type(status) == "table" and type(status.state) == "table" and status.state.name or nil
        return name == states.OFF.name or name == states.BROKEN.name
    end

    local function nextMachinesToRead()
        local batch = {}
        for _ = 1, constants.machineReadsPerUpdate do
            if #readQueue == 0 then
                if #batch > 0 then break end
                local now = computer.uptime()
                if now - roundStartedAt < constants.machineRoundSeconds then break end
                roundStartedAt = now
                for address in pairs(namespace.knownMachines or {}) do
                    local okSlow, slow = pcall(isSlow, address)
                    if okSlow and slow then
                        if now - (slowReadAt[address] or -math.huge) >= constants.slowMachineSeconds then
                            slowReadAt[address] = now
                            table.insert(readQueue, address)
                        end
                    else
                        slowReadAt[address] = nil
                        table.insert(readQueue, address)
                    end
                end
                if #readQueue == 0 then break end
            end
            local address = table.remove(readQueue)
            if namespace.knownMachines[address] then table.insert(batch, address) end
        end
        return batch
    end

    --The machines this computer reads: {[address] = name}. server/init.lua reports it as module report "server",
    --so the main server lists them for the machine display and drops the ones that disappear
    --(server/remote-machines.lua).
    function machines.list()
        local list = {}
        for address, machine in pairs(namespace.knownMachines or {}) do
            if type(machine) == "table" then list[address] = tostring(machine.name or address:sub(1, 8)) end
        end
        return list
    end

    function machines.update()
        local changed = nil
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
                changed = changed or {}
                changed[address] = {
                    state = multiblockStatus.state,
                    problems = multiblockStatus.problems,
                    name = machine.name,
                    location = machine.location
                }
            end

            namespace.statuses.multiblocks[address] = multiblockStatus
        end
        return changed
    end

    return machines
end
