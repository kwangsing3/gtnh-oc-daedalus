-- Import section

local settings = require("core.settings")
local state = require("core.state")
local flags = require("core.flags")
local event = require("event")
local addRobotMachine = require("server.usecases.add-robot-machine")
local serialization = require("serialization")
local computer = require("computer")
local hostname = require("lib.utils.hostname")
local modems = require("lib.utils.modems")
local report = require("lib.utils.report")

local component = require("component")
if not component.isAvailable("modem") then
    error("找不到網卡：區網連線需要插入網卡或無線網卡才能執行。", 0)
end

local constants = require("configuration.constants")
local portNumber = constants.machineStatusPort
local robotResponseTime = constants.networkResponseTime
local serverResponseTime = constants.networkResponseTime

--

local function listen(server)
    --監聽器的錯誤不往外丟（OpenOS 會直接印在主介面上），改記進 stepErrors，
    --由 server.getProblem() 在主選單標錯誤（30 秒內）；不回傳值（回傳 false 會被取消登記）
    local function record(name, message)
        server.stepErrors = server.stepErrors or {}
        server.stepErrors[name] = {message = tostring(message), at = computer.uptime()}
    end
    local function safe(fn)
        return function(...)
            local ok, message = pcall(fn, ...)
            if not ok then record("收訊息", message) end
        end
    end
    --新元件接上時，路徑點與機器加進已知機器。
    --事件本身帶元件類型，先看類型，只有要的才碰元件；元件接上又馬上斷開（區塊邊緣載入／卸載、
    --元件數超過上限、適配器重新掃描）時，到這裡已經 proxy 不到（nil），以前直接 index 而一直報
    --「event-listen.lua:29: attempt to index a nil value (local 'comp')」。整段包 pcall：
    --監聽器的錯誤 OpenOS 會印在畫面上，不能讓它打壞主流程。
    local wantedTypes = {waypoint = true, gt_machine = true, gt_batterybuffer = true}
    local function updateMachineList(_, address, componentType)
        local ok, message = pcall(function()
            if type(address) ~= "string" then return end
            local kind = componentType
            if kind == nil then
                local comp = component.proxy(address)
                kind = comp and comp.type
            end
            if not wantedTypes[kind] then return end
            if component.proxy(address) == nil then return end
            addRobotMachine(address)
            event.timer(
                robotResponseTime + 0.5,
                function()
                    pcall(function()
                        server.knownMachines = settings.load("known-machines", server.knownMachines)
                        state.set("knownMachines", server.knownMachines)
                    end)
                end
            )
        end)
        if not ok then record("新元件", message) end
    end
    event.listen("component_added", updateMachineList)

    -- Every network card listens; replies go out on the card the message came in on (see lib/utils/modems.lua).
    modems.openAll(portNumber)

    local function isMain()
        -- Identifies as main
        local function identifyAsMainServer(_, localAddress, sender, port, _, messageName)
            if port == portNumber and messageName == "are_you_the_main_server" then
                modems.send(localAddress, sender, portNumber, "I_am_the_main_server")
            end
        end
        event.listen("modem_message", safe(identifyAsMainServer))

        modems.broadcast(portNumber, "get_status")
    end

    if server.serverData.isMain then
        isMain()
    elseif server.serverData.isMain == nil then
        -- 還沒設定過：一律當子主機（使用者決定）。舊版會廣播問誰是 Main、沒人回就自動當 Main 並存檔，
        -- 輪流重開時（剛好 Main 在重開）會多出一台 Main 而永遠不再回報。要當 Main 請在設定頁勾「宣告自己是 Main」。
        server.serverData.isMain = false
        pcall(server.save)
    else
        -- Server is local
        -- Sends it's statuses
        local function sendStatuses(_, localAddress, sender, port, _, messageName)
            if port == portNumber and messageName == "get_status" then
                local updatedStatuses = {}
                for address, status in pairs(server.statuses.multiblocks) do
                    updatedStatuses[address] = {state = status.state, problems = status.problems}
                end
                -- In pieces that fit a network packet
                for _, text in ipairs(report.chunkTable(updatedStatuses)) do
                    modems.send(localAddress, sender, portNumber, "local_multiblock_statuses", text, hostname.get())
                end
            end
        end
        event.listen("modem_message", safe(sendStatuses))
    end

    -- Reports to the main server. A report arrives directly (modem_message) or relayed by another
    -- computer (server.uplink unwraps relay_report and calls server.handleReport with the original name).
    -- The source name is the last parameter; older versions send no name, the first characters of
    -- the sender's modem address are used instead.
    local handlers = {}
    function handlers.source_heartbeat(_, name, modulesText)
        if type(modulesText) == "string" then
            local ok, modules = pcall(serialization.unserialize, modulesText)
            if ok and type(modules) == "table" then server.moduleReportStore.setModules(name, modules) end
        end
    end
    function handlers.local_multiblock_statuses(_, name, arg)
        local ok, statuses = pcall(serialization.unserialize, arg)
        if not ok or type(statuses) ~= "table" then return end
        for address, status in pairs(statuses) do
            if type(status) == "table" then
                status.source = name
                server.statuses.multiblocks[address] = status
            end
        end
        event.push("notification", arg)
    end
    -- Power reports are kept per source on the main server; other computers only use their own reading.
    function handlers.local_power_status(sender, name, arg)
        local ok, status = pcall(serialization.unserialize, arg)
        if ok and type(status) == "table" then
            server.powerSources[name] = {status = status, address = sender, lastSeen = computer.uptime()}
        end
    end
    function handlers.module_report(sender, name, arg)
        local ok, content = pcall(serialization.unserialize, arg)
        if ok then server.moduleReportStore.applyReport(name, content, sender) end
    end

    function server.handleReport(sender, messageName, name, ...)
        local handler = handlers[messageName]
        if handler == nil or not server.serverData.isMain then return end
        if type(name) ~= "string" or name == "" then name = hostname.fromAddress(sender) end
        server.sources[name] = {address = sender, lastSeen = computer.uptime()}
        local ok, err = pcall(handler, sender, name, ...)
        if not ok and flags.debug then print("回報處理失敗：" .. tostring(err)) end
    end

    -- Parameters before the source name, per message. source_heartbeat: (name) from older versions,
    -- (serialized module list, name) from this one.
    local argCounts = {local_multiblock_statuses = 1, local_power_status = 1, module_report = 1}
    local function receiveReport(_, _, sender, port, _, messageName, ...)
        if port ~= portNumber or handlers[messageName] == nil then return end
        local n = select("#", ...)
        if messageName == "source_heartbeat" then
            local a, b = ...
            if n >= 2 then
                server.handleReport(sender, messageName, b, a)
            else
                server.handleReport(sender, messageName, a)
            end
        else
            local count = argCounts[messageName]
            local args = table.pack(...)
            server.handleReport(sender, messageName, args[count + 1], table.unpack(args, 1, count))
        end
    end
    event.listen("modem_message", safe(receiveReport))
end

return listen
