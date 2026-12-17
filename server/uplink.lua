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
    --手動「搜尋 Main」（主伺服器設定頁的按鈕）：{until} 進行中；結果 {text, ok, at}
    local manual = nil
    local manualResult = nil
    --診斷：最後一次成功送出、最後一次收到上層回覆（computer.uptime()）；Main 記最近收到的搜尋（最多 5 筆）。
    local lastSent, lastHeard = nil, nil
    local probeLog = {}
    --兩台都勾了「宣告自己是 Main」時互相看得到：Main 每 30 秒廣播 main_hello，收到別台的就記下來。
    local otherMain, lastHello = nil, -math.huge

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

    --連線狀態給主選單清單（server.getStatus）：開始找上層的時間、最近一次自動搜尋 {at, responses}
    local searchingSince = computer.uptime()
    local lastAutoProbe = nil

    local function lose()
        if state.mode ~= "searching" then searchingSince = computer.uptime() end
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
        lastAutoProbe = {at = computer.uptime(), responses = #list}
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
            local sent = modems.send(state.parent.via, state.parent.address, portNumber, messageName, table.unpack(args, 1, args.n + 1))
            if sent then lastSent = computer.uptime() end
            return sent
        elseif state.mode == "relay" then
            seq = seq + 1
            local id = name .. ":" .. bootId .. ":" .. seq
            local args = table.pack(...)
            local innerName, payload = messageName, args[1]
            if args.n ~= 1 or type(payload) ~= "string" then
                innerName = messageName .. "#t"
                payload = serialization.serialize(args)
            end
            local sent = forward("relay_report", id, 0, constants.relayMaxHops, innerName, payload, name)
            if sent then lastSent = computer.uptime() end
            return (sent)
        end
        return false
    end

    --手動搜尋 Main：廣播 uplink_probe，networkResponseTime 秒後在 uplink.update() 決定結果。
    --回傳 true，或 false, 原因（本機是 Main、搜尋中）。
    function uplink.search()
        if isMain() then return false, "本機就是 Main" end
        if manual ~= nil then return false, "搜尋中" end
        local now = computer.uptime()
        manual = {["until"] = now + constants.networkResponseTime}
        manualResult = nil
        offers = {}
        probeUntil = manual["until"]
        local ok, err = pcall(modems.broadcast, portNumber, "uplink_probe", hostname.get())
        if ok and not err then ok, err = false, "沒有網卡送得出去（" .. modems.describeText() .. "）" end
        if not ok then
            manual, offers = nil, nil
            manualResult = {text = "廣播失敗：" .. tostring(err), ok = false, at = now}
            return false, manualResult.text
        end
        return true
    end

    --手動搜尋的狀態：{searching = true} 或上次的結果 {text, ok, secondsAgo}，沒搜尋過為 nil。
    function uplink.searchStatus()
        if manual ~= nil then return {searching = true} end
        if manualResult == nil then return nil end
        if manualResult.detail then
            return {text = manualResult.text .. "；" .. manualResult.detail, ok = manualResult.ok,
                secondsAgo = computer.uptime() - manualResult.at}
        end
        return {text = manualResult.text, ok = manualResult.ok, secondsAgo = computer.uptime() - manualResult.at}
    end

    function uplink.onConnect(listener)
        table.insert(connectListeners, listener)
    end

    --給設定頁與總覽：{mode, parent = 名稱, depth, path}。
    function uplink.status()
        if isMain() then
            return {mode = "main", depth = 0, path = {hostname.get()}}
        end
        local now = computer.uptime()
        return {
            mode = state.mode,
            parent = state.parent and state.parent.name,
            depth = state.depth,
            path = state.path,
            sentAgo = lastSent and (now - lastSent) or nil,
            heardAgo = lastHeard and (now - lastHeard) or nil,
            searchingFor = state.mode == "searching" and (now - searchingSince) or nil,
            lastProbeAgo = lastAutoProbe and (now - lastAutoProbe.at) or nil,
            lastProbeResponses = lastAutoProbe and lastAutoProbe.responses or nil
        }
    end

    --Main 的設定頁：最近收到的搜尋 {name, secondsAgo, card, replied, reason}，新的在前。
    function uplink.probeLog()
        local now = computer.uptime()
        local list = {}
        for i = #probeLog, 1, -1 do
            local entry = probeLog[i]
            table.insert(list, {name = entry.name, secondsAgo = now - entry.at, card = entry.card,
                replied = entry.replied, reason = entry.reason})
        end
        return list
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
        if isMain() then
            if now - lastHello >= 30 then
                lastHello = now
                pcall(modems.broadcast, portNumber, "main_hello", hostname.get())
            end
            return
        end
        --手動搜尋結束：選回覆裡最好的（指定的上層，否則跳數最少）。還沒連上就接上它；已連上時只換到
        --指定的上層或跳數更少的，否則維持原上層。
        if manual ~= nil and now >= manual["until"] then
            manual = nil
            local list = offers or {}
            offers = nil
            local preferred = report.getPreferredParent()
            local best = nil
            local names = {}
            for _, offer in ipairs(list) do
                table.insert(names, tostring(offer.name) .. "（" .. (offer.depth == 0 and "Main" or (offer.depth .. " 跳")) ..
                    "，經 " .. tostring(offer.via):sub(1, 4) .. "）")
                if preferred ~= nil and offer.name == preferred then best = offer break end
                if best == nil or offer.depth < best.depth then best = offer end
            end
            local detail = (#names > 0 and ("回應：" .. table.concat(names, "、") .. "；") or "") .. modems.describeText()
            if best == nil then
                if state.mode == "searching" then
                    nextProbe = now + constants.uplinkRetryInterval
                    manualResult = {text = "找不到 Main（" .. #list .. " 個回應）", ok = false, at = now, detail = detail}
                else
                    manualResult = {text = "沒有收到回應，維持目前的上層 " .. tostring(state.parent and state.parent.name), ok = true, at = now, detail = detail}
                end
            elseif state.mode == "searching" or best.name == preferred
                or (state.depth ~= nil and best.depth + 1 < state.depth) then
                adopt(best)
                manualResult = {text = "已加入：" .. (best.depth == 0 and "直接連上 Main " or "經由 ") .. tostring(best.name), ok = true, at = now, detail = detail}
            else
                manualResult = {text = "目前的上層 " .. tostring(state.parent and state.parent.name) .. " 已是最近的，維持不變", ok = true, at = now, detail = detail}
            end
            return
        end
        if manual ~= nil then return end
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
        lastHeard = computer.uptime()
        if state.mode == "searching" or manual ~= nil then
            table.insert(offers, info)
        elseif name == report.getPreferredParent() then
            offers = nil
            adopt(info)
        end
    end

    --sender 是這台自己的另一張網卡（同時有有線與無線網卡時，自己的廣播會從另一張收到）。
    local function ownCard(sender)
        for _, modem in ipairs(modems.all()) do
            if modem.address == sender then return true end
        end
        return false
    end

    local function onMessage(_, localAddress, sender, port, _, messageName, a, b, c, d, e, f)
        if port ~= portNumber then return end
        if messageName == "main_hello" then
            if type(a) == "string" and a ~= hostname.get() and isMain() then
                otherMain = {name = a, at = computer.uptime()}
            end
            return
        end
        if messageName == "uplink_probe" then
            if type(a) == "string" and a ~= hostname.get() then
                local entry = {name = a, at = computer.uptime(), card = tostring(localAddress):sub(1, 4), replied = false}
                local okDisplay, display = pcall(function() return require("lib.utils.displayMode").isDisplay() end)
                if okDisplay and display then
                    --顯示端（平板）會一直移動，不當別台的上層主機
                    entry.reason = "本機是顯示端，不當上層，不回覆"
                elseif not connected() then
                    entry.reason = "本機還沒連上 Main，不回覆"
                else
                    local info = ownInfo()
                    if hasName(info.path, a) then
                        entry.reason = "對方在本機的上層路徑裡，不回覆"
                    else
                        entry.replied = modems.send(localAddress, sender, portNumber, "uplink_offer", serialization.serialize(info), hostname.get()) and true or false
                        if not entry.replied then entry.reason = "回覆送不出去" end
                    end
                end
                table.insert(probeLog, entry)
                while #probeLog > 5 do table.remove(probeLog, 1) end
            elseif type(a) == "string" and not ownCard(sender) then
                table.insert(probeLog, {name = a, at = computer.uptime(), card = tostring(localAddress):sub(1, 4),
                    replied = false, reason = "對方和本機同名，不回覆（請改主機名稱）"})
                while #probeLog > 5 do table.remove(probeLog, 1) end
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
                lastHeard = computer.uptime()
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

    --另一台也當 Main 的名稱（90 秒內聽到過），沒有時 nil。
    function uplink.otherMain()
        if otherMain and isMain() and computer.uptime() - otherMain.at < 90 then return otherMain.name end
        return nil
    end

    return uplink
end

return setUplink
