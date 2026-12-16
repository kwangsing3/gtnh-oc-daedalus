-- 子主機往 Main 回報的連線（上層）與多層轉送。
--
-- 非主伺服器：
-- - 開機與上層掉線時廣播 uplink_probe；Main 與「已連上 Main 的子主機」回 uplink_offer，
--   內容是 {depth = 到 Main 的跳數, path = 從回覆者到 Main 的主機名稱清單, boot = Main 的開機編號}。
--   收 constants.networkResponseTime 秒後選上層：設定頁有指定上層名稱且有回覆時用它，
--   否則選 depth 最小的（Main 本身 depth 0）。path 裡有自己名稱的回覆不採用（防繞圈）。
-- - 直接連上 Main（depth 1）時用 modem.send 送原本的訊息；經過其他子主機時，
--   把訊息包成 relay_report 送給上層，上層不拆內容、跳數加一往上送，Main 依原始主機名稱記。
-- - 每 constants.uplinkPingInterval 秒對上層送 uplink_ping，上層回 uplink_pong（同 offer 的內容）；
--   上層自己沒連上時回 uplink_lost。連續 constants.uplinkMissedPings 次沒回應或收到 uplink_lost，
--   就重新找上層。Main 的開機編號改變（Main 重開）時通知 onConnect，讓 server 整包重送。
--
-- relay_report 的參數：id, hops, maxHops, 原始訊息名稱, 內容, 原始主機名稱（最後一個）。
-- 原始訊息只有一個字串參數時（現有的回報都是），內容就是那個字串本身，不再序列化一次（跳脫字元會膨脹）；
-- 其他情況把參數序列化成表，訊息名稱後面加 "#t" 標記。超過封包上限（lib/utils/modems.lua）的不送、回傳 false，
-- 要送大的資料請先分段（report.chunkTable）。
-- 網卡：所有網卡都開 port、廣播；上層用聽到它回覆的那張網卡送。
-- id 是「原始主機名稱:開機編號:流水號」，每台主機記住最近收過的 id，重複的不再轉送；
-- hops 到 maxHops（constants.relayMaxHops）就丟掉。

local event = require("event")
local computer = require("computer")
local serialization = require("serialization")
local hostname = require("lib.utils.hostname")
local report = require("lib.utils.report")
local constants = require("configuration.constants")
local modems = require("lib.utils.modems")

local portNumber = constants.machineStatusPort

--這次開機的編號：Main 用它讓子主機發現 Main 重開；子主機用它組轉送訊息的 id。
local bootId = string.format("%x%x", math.random(0, 0x7FFFFFFF), math.floor((os.time() or 0) % 0x7FFFFFFF))

local function setUplink(server)
    local uplink = {}

    local state = {
        mode = "searching", -- searching（找上層中）、direct（直連 Main）、relay（經由其他子主機）
        parent = nil, -- {address, name, depth, path, boot}
        depth = nil, -- 自己到 Main 的跳數
        path = nil, -- 從自己到 Main 的主機名稱清單（含自己）
        mainBoot = nil
    }
    local offers = nil -- 找上層期間收到的回覆
    local probeUntil = 0
    local nextProbe = 0
    local lastPing = -math.huge
    local waitingPong = false
    local missedPings = 0
    local seq = 0
    local seen = {} -- relay id -> computer.uptime()
    local lastSeenCleanup = 0
    local connectListeners = {}

    local function isMain()
        return server.serverData.isMain == true
    end

    local function connected()
        return isMain() or state.mode == "direct" or state.mode == "relay"
    end

    --這台主機給下層的資訊：到 Main 的跳數、路徑、Main 的開機編號。
    local function ownInfo()
        if isMain() then
            return {depth = 0, path = {hostname.get()}, boot = bootId}
        end
        return {depth = state.depth, path = state.path, boot = state.mainBoot}
    end

    local function hasName(path, name)
        for _, entry in ipairs(path or {}) do
            if entry == name then return true end
        end
        return false
    end

    local function notifyConnect(reason)
        for _, listener in ipairs(connectListeners) do
            pcall(listener, reason)
        end
    end

    local function lose()
        state.mode = "searching"
        state.parent = nil
        state.depth = nil
        state.path = nil
        waitingPong = false
        missedPings = 0
        nextProbe = 0
    end

    local function adopt(offer)
        local previousBoot = state.mainBoot
        state.parent = offer
        state.depth = offer.depth + 1
        state.path = {hostname.get()}
        for _, name in ipairs(offer.path or {}) do table.insert(state.path, name) end
        state.mode = offer.depth == 0 and "direct" or "relay"
        state.mainBoot = offer.boot
        lastPing = computer.uptime()
        waitingPong = false
        missedPings = 0
        notifyConnect(previousBoot ~= offer.boot and "main_boot" or "connected")
    end

    local function pickOffer()
        local list = offers or {}
        offers = nil
        local preferred = report.getPreferredParent()
        local best = nil
        for _, offer in ipairs(list) do
            if preferred ~= nil and offer.name == preferred then
                best = offer
                break
            end
            if best == nil or offer.depth < best.depth then best = offer end
        end
        if best ~= nil then
            adopt(best)
        else
            nextProbe = computer.uptime() + constants.uplinkRetryInterval
        end
    end

    local function readInfo(text)
        local ok, info = pcall(serialization.unserialize, text)
        if not ok or type(info) ~= "table" or type(info.depth) ~= "number" then return nil end
        if type(info.path) ~= "table" then info.path = {} end
        return info
    end

    --送一則訊息給上層，最後一個參數固定帶 name（原始主機名稱）。
    local function forward(messageName, id, hops, maxHops, innerName, payload, origin)
        if state.mode == "direct" or state.mode == "relay" then
            return modems.send(state.parent.via, state.parent.address, portNumber, messageName, id, hops, maxHops, innerName, payload, origin)
        end
        return false
    end

    --非主伺服器送給 Main：直連時直接送原本的訊息，否則包成 relay_report。
    --參數不含主機名稱，這裡會加在最後。未連上時不送，回傳 false。
    function uplink.send(messageName, ...)
        if isMain() then return false end
        local name = hostname.get()
        if state.mode == "direct" then
            local args = table.pack(...)
            args[args.n + 1] = name
            return modems.send(state.parent.via, state.parent.address, portNumber, messageName, table.unpack(args, 1, args.n + 1))
        elseif state.mode == "relay" then
            seq = seq + 1
            local id = name .. ":" .. bootId .. ":" .. seq
            local args = table.pack(...)
            local innerName, payload = messageName, args[1]
            if args.n ~= 1 or type(payload) ~= "string" then
                innerName = messageName .. "#t"
                payload = serialization.serialize(args)
            end
            return (forward("relay_report", id, 0, constants.relayMaxHops, innerName, payload, name))
        end
        return false
    end

    function uplink.onConnect(listener)
        table.insert(connectListeners, listener)
    end

    --給設定頁與總覽：{mode, parent = 名稱, depth, path}。
    function uplink.status()
        if isMain() then
            return {mode = "main", depth = 0, path = {hostname.get()}}
        end
        return {
            mode = state.mode,
            parent = state.parent and state.parent.name,
            depth = state.depth,
            path = state.path
        }
    end

    --每次 server.update() 呼叫。
    function uplink.update()
        local now = computer.uptime()
        if now - lastSeenCleanup > 30 then
            for id, time in pairs(seen) do
                if now - time > constants.relaySeenTime then seen[id] = nil end
            end
            lastSeenCleanup = now
        end
        if isMain() then return end
        if state.mode ~= "searching" and offers ~= nil and now >= probeUntil then
            offers = nil -- 等手動指定上層的這一輪結束了，沒有回覆就維持原上層
        end
        if state.mode == "searching" then
            if offers ~= nil then
                if now >= probeUntil then pickOffer() end
            elseif now >= nextProbe then
                offers = {}
                probeUntil = now + constants.networkResponseTime
                modems.broadcast(portNumber, "uplink_probe", hostname.get())
            end
            return
        end
        if waitingPong and now - lastPing > constants.networkResponseTime then
            waitingPong = false
            missedPings = missedPings + 1
            if missedPings >= constants.uplinkMissedPings then
                lose()
                return
            end
        end
        if not waitingPong and now - lastPing >= constants.uplinkPingInterval then
            lastPing = now
            waitingPong = true
            modems.send(state.parent.via, state.parent.address, portNumber, "uplink_ping", hostname.get())
        end
        --手動指定的上層出現了但目前接在別台：重新找一次（下一輪 probe 會選它）。
        local preferred = report.getPreferredParent()
        if preferred ~= nil and state.parent.name ~= preferred and now >= nextProbe then
            nextProbe = now + constants.uplinkRetryInterval
            offers = {}
            probeUntil = now + constants.networkResponseTime
            modems.broadcast(portNumber, "uplink_probe", hostname.get())
        end
    end

    --只在找上層期間（offers 不是 nil）收 offer。已連上時的重新尋找（等手動指定的上層）
    --只接受指定的那台，其他回覆不換上層。
    local function onOffer(localAddress, sender, infoText, name)
        local info = readInfo(infoText)
        if info == nil or type(name) ~= "string" or offers == nil then return end
        if hasName(info.path, hostname.get()) then return end
        info.address = sender
        info.via = localAddress
        info.name = name
        if state.mode == "searching" then
            table.insert(offers, info)
        elseif name == report.getPreferredParent() then
            offers = nil
            adopt(info)
        end
    end

    local function onMessage(_, localAddress, sender, port, _, messageName, a, b, c, d, e, f)
        if port ~= portNumber then return end
        if messageName == "uplink_probe" then
            if type(a) == "string" and a ~= hostname.get() and connected() then
                local info = ownInfo()
                if not hasName(info.path, a) then
                    modems.send(localAddress, sender, portNumber, "uplink_offer", serialization.serialize(info), hostname.get())
                end
            end
        elseif messageName == "uplink_offer" then
            if not isMain() then onOffer(localAddress, sender, a, b) end
        elseif messageName == "uplink_ping" then
            if connected() then
                modems.send(localAddress, sender, portNumber, "uplink_pong", serialization.serialize(ownInfo()), hostname.get())
            else
                modems.send(localAddress, sender, portNumber, "uplink_lost", hostname.get())
            end
        elseif messageName == "uplink_pong" then
            if not isMain() and state.parent and sender == state.parent.address then
                local info = readInfo(a)
                waitingPong = false
                missedPings = 0
                if info == nil or hasName(info.path, hostname.get()) then
                    lose()
                    return
                end
                local previousBoot = state.mainBoot
                state.depth = info.depth + 1
                state.path = {hostname.get()}
                for _, name in ipairs(info.path) do table.insert(state.path, name) end
                state.mainBoot = info.boot
                if previousBoot ~= info.boot then notifyConnect("main_boot") end
            end
        elseif messageName == "uplink_lost" then
            if not isMain() and state.parent and sender == state.parent.address then lose() end
        elseif messageName == "relay_report" then
            -- a = id, b = hops, c = maxHops, d = 原始訊息名稱, e = 序列化參數, f = 原始主機名稱
            if type(a) ~= "string" or type(d) ~= "string" or type(f) ~= "string" then return end
            if seen[a] then return end
            seen[a] = computer.uptime()
            local hops = (tonumber(b) or 0) + 1
            local maxHops = tonumber(c) or constants.relayMaxHops
            if isMain() then
                if server.handleReport == nil then return end
                local inner = d:match("^(.*)#t$")
                if inner == nil then
                    server.handleReport(sender, d, f, e)
                else
                    local ok, args = pcall(serialization.unserialize, e)
                    if ok and type(args) == "table" then
                        server.handleReport(sender, inner, f, table.unpack(args, 1, args.n or #args))
                    end
                end
            elseif hops < maxHops and f ~= hostname.get() then
                forward("relay_report", a, hops, maxHops, d, e, f)
            end
        end
    end
    modems.openAll(portNumber)
    event.listen("modem_message", onMessage)

    return uplink
end

return setUplink
