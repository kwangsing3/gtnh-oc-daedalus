--Network side of the main server module, split out of server/init.lua: the uplink (server/uplink.lua),
--machine statuses, heartbeats and module reports. Message names and arguments are unchanged.
--  local net = require("core.net")(namespace, uplink)
--  net.sendStatuses(statuses)   changed machine statuses, in pieces that fit a packet
--  net.update(isMain)           heartbeat and module reports when they are due
--  net.onConnect(fn)            fn() after connecting to an uplink (or the main server restarted)
local serialization = require("serialization")
local computer = require("computer")
local constants = require("configuration.constants")
local hostname = require("lib.utils.hostname")
local report = require("lib.utils.report")
local flags = require("core.flags")

return function(namespace, uplink)
    local net = {}
    local lastHeartbeat = -math.huge
    local lastModuleReport = -math.huge
    local lastFullModuleReport = -math.huge
    local connectHandlers = {}

    --Machine statuses can be many: send them in pieces that fit a network packet (see report.chunkTable).
    function net.sendStatuses(statuses)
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

    function net.onConnect(fn)
        table.insert(connectHandlers, fn)
    end

    --After connecting to an uplink (or when the main server restarted), send everything again:
    --statuses are otherwise only sent when they change.
    uplink.onConnect(function()
        local all = {}
        for address, status in pairs(namespace.statuses.multiblocks) do
            if status.source == nil then
                all[address] = {state = status.state, problems = status.problems, name = status.name, location = status.location,
                    purification = status.purification}
            end
        end
        sendHeartbeat()
        if next(all) ~= nil then net.sendStatuses(all) end
        for _, fn in ipairs(connectHandlers) do fn() end
        report.resend()
        lastModuleReport = -math.huge
    end)

    local function sendModuleReports(isMain)
        local now = computer.uptime()
        if not report.takeSoon() and now - lastModuleReport < constants.moduleReportInterval then return end
        lastModuleReport = now
        if isMain then
            namespace.moduleReportStore.setLocal(hostname.get(), report.getEnabledModules(), report.snapshot())
            return
        end
        local status = uplink.status()
        if status.mode ~= "direct" and status.mode ~= "relay" then return end
        local full = now - lastFullModuleReport >= constants.moduleFullReportInterval
        if full then lastFullModuleReport = now end
        -- collect() 送出前就把這次的內容記成「已送」，有一段沒送出去（封包過大、網卡出錯）
        -- 那段差異就永遠補不回來，要等 300 秒的整包重送；所以有失敗就下一輪整包重送。
        local failed = false
        for _, text in ipairs(report.collect(full)) do
            if not uplink.send("module_report", text) then failed = true end
        end
        if failed then report.resend() end
    end

    function net.update(isMain)
        --Statuses are only sent when they change, so also tell the main server regularly that this computer is alive.
        if not isMain and computer.uptime() - lastHeartbeat >= constants.sourceHeartbeatInterval then
            sendHeartbeat()
        end
        sendModuleReports(isMain)
    end

    return net
end
