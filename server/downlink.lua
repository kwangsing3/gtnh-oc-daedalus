--Main server -> other computers (the uplink only goes up). Used for display hosts (screens that show panels
--with the main server's data) and for settings the main server sends to a sub-host (autostocker).
--Routing: every computer remembers, per origin host name, the neighbour its messages came from (relay_report
--carries the origin; direct reports carry the name last). The main server sends "down" to that neighbour;
--a relay that is not the target forwards it the same way. Routes older than routeSeconds are dropped.
--Message "down": target, kind, id, part, total, chunk (6 parameters; OC allows 8). The payload is the
--serialized table cut into chunks of chunkBytes; the target joins the parts and calls the handler for kind.
--Display requests go up with uplink.send("display_request", serialized {id, keys}); the main server answers
--with feed.build(keys) as kind "display". A computer asks again every requestSeconds while a screen wants keys.
--  local downlink = require("server.downlink")(namespace, uplink, feed)
--  downlink.send(target, kind, data) -> true | false, reason   (main server)
--  downlink.on(kind, handler)        handler(data) on the target
--  downlink.want(keys)               keys a screen needs now (non-main); downlink.get(key) -> data, age
--  downlink.update()                 from server.update()
--  downlink.request(target, kind, data) -> true | false, reason   (any computer)
--Any computer -> any computer, through the main server (remote stock editing from sub-hosts and tablets):
--a non-main computer sends "remote_request" up (serialized {id, target, kind, data, from}); the main server
--delivers it itself when it is the target, otherwise sends it down as kind with downlink.send. Replies are
--requests too (target = the asker). Handlers get (data, from). Old main servers ignore "remote_request":
--the asker then sees no answer (its own timeout), nothing else breaks.
local computer = require("computer")
local event = require("event")
local serialization = require("serialization")
local constants = require("configuration.constants")
local modems = require("lib.utils.modems")
local hostname = require("lib.utils.hostname")
local interaction = require("lib.utils.interaction")

local portNumber = constants.machineStatusPort
local chunkBytes = 6000
local routeSeconds = 300
local requestSeconds = 5
local fastRequestSeconds = 1 --玩家正在操作畫面時（lib/utils/interaction.lua）每秒向 Main 要一次
local wantSeconds = 15
local partSeconds = 30

--Direct reports whose last parameter is the sender's host name.
local namedMessages = {source_heartbeat = true, module_report = true, display_request = true,
    local_power_status = true, local_multiblock_statuses = true, remote_request = true}

return function(namespace, uplink, feed)
    local downlink = {}
    local routes = {}     --[host] = {address, via, at}
    local handlers = {}
    local pending = {}    --[id] = {parts, total, at}
    local cache = {}      --[key] = {data, at}
    local wanted = {}     --[key] = time last wanted
    local answered = {}   --[request id] = time (a request heard on two network cards is answered once)
    local seq = 0
    local lastRequest = -math.huge

    local function isMain()
        return namespace.serverData and namespace.serverData.isMain == true
    end

    local function learn(name, sender, localAddress)
        if type(name) == "string" and name ~= hostname.get() then
            routes[name] = {address = sender, via = localAddress, at = computer.uptime()}
        end
    end

    function downlink.on(kind, handler)
        handlers[kind] = handler
    end

    local function deliver(kind, text)
        local ok, data = pcall(serialization.unserialize, text)
        if ok and handlers[kind] then pcall(handlers[kind], data, type(data) == "table" and data.from or nil) end
    end

    function downlink.send(target, kind, data)
        local route = routes[target]
        if route == nil then return false, "沒有到 " .. tostring(target) .. " 的路徑（它還沒回報過）" end
        local okText, text = pcall(serialization.serialize, data)
        if not okText then return false, tostring(text) end
        seq = seq + 1
        local id = hostname.get() .. ":" .. seq
        local total = math.max(1, math.ceil(#text / chunkBytes))
        for part = 1, total do
            local chunk = text:sub((part - 1) * chunkBytes + 1, part * chunkBytes)
            local sent = modems.send(route.via, route.address, portNumber, "down", target, kind, id, part, total, chunk)
            if not sent then return false, "傳送失敗" end
        end
        return true
    end

    --Main：把遠端請求交給目標（自己就是目標時直接交給處理函式）
    local function routeRequest(request)
        if type(request) ~= "table" or type(request.target) ~= "string" or type(request.kind) ~= "string" then
            return false, "請求格式不對"
        end
        local data = request.data
        if type(data) == "table" and data.from == nil then data.from = request.from end
        if request.target == hostname.get() then
            local handler = handlers[request.kind]
            if handler == nil then return false, "這台沒有處理 " .. request.kind .. " 的模組" end
            local ok, reason = pcall(handler, data, request.from)
            if not ok then return false, tostring(reason) end
            return true
        end
        return downlink.send(request.target, request.kind, data)
    end

    local function handleRemote(name, payload)
        local ok, request = pcall(serialization.unserialize, payload)
        if not ok or type(request) ~= "table" then return end
        local now = computer.uptime()
        if request.id then
            if answered[request.id] then return end
            answered[request.id] = now
        end
        request.from = request.from or name
        pcall(routeRequest, request)
    end

    function downlink.request(target, kind, data)
        seq = seq + 1
        local request = {id = hostname.get() .. ":q" .. seq, target = target, kind = kind, data = data, from = hostname.get()}
        if isMain() then return routeRequest(request) end
        local okText, text = pcall(serialization.serialize, request)
        if not okText then return false, tostring(text) end
        if #text > 7000 then return false, "內容太大" end
        local okSend, sent = pcall(uplink.send, "remote_request", text)
        if not okSend then return false, tostring(sent) end
        if not sent then return false, "送不出去（沒有連上上層主機）" end
        return true
    end

    local function answerRequest(name, payload)
        local ok, request = pcall(serialization.unserialize, payload)
        if not ok or type(request) ~= "table" or type(request.keys) ~= "table" then return end
        local now = computer.uptime()
        if request.id and answered[request.id] then return end
        if request.id then answered[request.id] = now end
        local okBuild, data = pcall(feed.build, request.keys)
        if okBuild then downlink.send(name, "display", data) end
    end

    local function onDown(localAddress, sender, target, kind, id, part, total, chunk)
        if type(target) ~= "string" or type(id) ~= "string" then return end
        if target ~= hostname.get() then
            local route = routes[target]
            if route then modems.send(route.via, route.address, portNumber, "down", target, kind, id, part, total, chunk) end
            return
        end
        part, total = tonumber(part), tonumber(total)
        if part == nil or total == nil or type(chunk) ~= "string" then return end
        if total == 1 then return deliver(kind, chunk) end
        local entry = pending[id] or {parts = {}, total = total, at = computer.uptime()}
        pending[id] = entry
        entry.parts[part] = chunk
        for i = 1, total do
            if entry.parts[i] == nil then return end
        end
        pending[id] = nil
        deliver(kind, table.concat(entry.parts))
    end

    local function onMessage(_, localAddress, sender, port, _, messageName, a, b, c, d, e, f)
        if port ~= portNumber then return end
        if messageName == "relay_report" then
            learn(f, sender, localAddress)
            if isMain() and d == "display_request" then answerRequest(f, e) end
            if isMain() and d == "remote_request" then handleRemote(f, e) end
        elseif messageName == "down" then
            onDown(localAddress, sender, a, b, c, d, e, f)
        elseif namedMessages[messageName] then
            local args = {a, b, c, d, e, f}
            local name = nil
            for i = #args, 1, -1 do
                if type(args[i]) == "string" then name = args[i] break end
            end
            learn(name, sender, localAddress)
            if isMain() and messageName == "display_request" then answerRequest(b, a) end
            if isMain() and messageName == "remote_request" then handleRemote(b, a) end
        end
    end

    downlink.on("display", function(data)
        if type(data) ~= "table" then return end
        local now = computer.uptime()
        for key, value in pairs(data) do cache[key] = {data = value, at = now} end
    end)

    function downlink.want(keys)
        local now = computer.uptime()
        for _, key in ipairs(keys or {}) do wanted[key] = now end
    end

    function downlink.get(key)
        local entry = cache[key]
        if entry == nil then return nil end
        return entry.data, computer.uptime() - entry.at
    end

    function downlink.update()
        local now = computer.uptime()
        for name, route in pairs(routes) do
            if now - route.at > routeSeconds then routes[name] = nil end
        end
        for id, entry in pairs(pending) do
            if now - entry.at > partSeconds then pending[id] = nil end
        end
        for id, at in pairs(answered) do
            if now - at > 60 then answered[id] = nil end
        end
        for key, entry in pairs(cache) do
            if now - entry.at > 120 then cache[key] = nil end
        end
        local wait = interaction.active() and fastRequestSeconds or requestSeconds
        if isMain() or now - lastRequest < wait then return end
        local keys = {}
        for key, at in pairs(wanted) do
            if now - at <= wantSeconds then table.insert(keys, key) else wanted[key] = nil end
        end
        if #keys == 0 then return end
        lastRequest = now
        seq = seq + 1
        pcall(uplink.send, "display_request", serialization.serialize({id = hostname.get() .. ":r" .. seq, keys = keys}))
    end

    modems.openAll(portNumber)
    event.listen("modem_message", onMessage)
    return downlink
end
