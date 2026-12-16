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
local computer = require("computer")
local event = require("event")
local serialization = require("serialization")
local constants = require("configuration.constants")
local modems = require("lib.utils.modems")
local hostname = require("lib.utils.hostname")

local portNumber = constants.machineStatusPort
local chunkBytes = 6000
local routeSeconds = 300
local requestSeconds = 5
local wantSeconds = 15
local partSeconds = 30

--Direct reports whose last parameter is the sender's host name.
local namedMessages = {source_heartbeat = true, module_report = true, display_request = true,
    local_power_status = true, local_multiblock_statuses = true}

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
        if ok and handlers[kind] then pcall(handlers[kind], data) end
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
        if isMain() or now - lastRequest < requestSeconds then return end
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
