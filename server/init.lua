-- Import section

local settings = require("core.settings")
local state = require("core.state")
local flags = require("core.flags")
local component = require("component")
if not component.isAvailable("modem") then
    error("找不到網卡：區網連線需要插入網卡或無線網卡才能執行。", 0)
end
local serialization = require("serialization")
local event = require("event")
local computer = require("computer")
local hostname = require("lib.utils.hostname")
local report = require("lib.utils.report")

local states = require("server.entities.states")

local constants = require("configuration.constants")
local portNumber = constants.machineStatusPort
local timeScales = constants.scalesInSeconds

local namespace = {
    serverData = {},
    knownMachines = {},
    statuses = {multiblocks = {}, power = {}},
    --Main server only: reporting computers by source name -> {address = modem address, lastSeen = computer.uptime()}.
    --Not saved: uptime restarts at every boot.
    sources = {},
    --Main server only: power readings by source name (this computer included), see server.usecases.get-power-sources.
    --Not saved, like sources.
    powerSources = {},
    --Main server only: module reports by source name (this computer included), see server.usecases.get-module-reports.
    --Not saved, like sources.
    moduleReports = {},
    powerHistory = {}
}
for _, scale in ipairs(timeScales) do
    namespace.powerHistory[scale] = {}
end

local server = {}

--

function namespace.save()
    settings.save("serverData", namespace.serverData)
    --powerSources/powerTotal are rebuilt every update from live reports, so they are not saved.
    --Machines reported by sub-hosts (with source) are not saved: only what is reported now is shown.
    local own = {}
    for address, status in pairs(namespace.statuses.multiblocks) do
        if type(status) == "table" and status.source == nil then own[address] = status end
    end
    settings.save("machineData", {multiblocks = own, power = namespace.statuses.power})
    settings.save("known-machines", namespace.knownMachines)
    settings.save("power-history", namespace.powerHistory)
end

local function load()
    namespace.serverData = settings.load("serverData", namespace.serverData)
    local statuses = settings.load("machineData", nil)
    if type(statuses) == "table" then
        namespace.statuses = statuses
        namespace.statuses.multiblocks = namespace.statuses.multiblocks or {}
        --Read times are computer.uptime() of the previous boot: drop them so old readings are not taken as new samples.
        for address, status in pairs(namespace.statuses.multiblocks) do
            if type(status) == "table" then status.sampledAt = nil end
            --Saved by older versions: sub-host machines are not kept between boots.
            if type(status) ~= "table" or status.source ~= nil then namespace.statuses.multiblocks[address] = nil end
        end
    end
    namespace.knownMachines = settings.load("known-machines", namespace.knownMachines)
    state.set("knownMachines", namespace.knownMachines)
    local history = settings.load("power-history", nil)
    if type(history) == "table" then
        namespace.powerHistory = history
        for _, scale in ipairs(timeScales) do
            namespace.powerHistory[scale] = namespace.powerHistory[scale] or {}
        end
    end
end
load()

namespace.moduleReportStore = require("server.usecases.get-module-reports")(namespace)

--Sets up the event listeners for the server
require("server.event-listen")(namespace)

--Connection to the main server for non-main servers (direct or relayed), see server/uplink.lua.
local uplink = require("server.uplink")(namespace)

-- Sets up configuration menu for the server
local configure = require("server.configure")(namespace)
function server.configure(x, y, _, _, _, page)
    return configure(x, y, page)
end

--電力緩衝（LSC、電池箱）：設定只有一份（serverData.powerAddress），區網連線與電力控制的設定頁都改這裡。
function server.getPowerAddress() return namespace.serverData.powerAddress end
function server.setPowerAddress(address)
    namespace.serverData.powerAddress = (address ~= nil and address ~= "None") and address or nil
    namespace.save()
end
--適配器上的 GT 元件（gt_machine、gt_batterybuffer）：{address, name}，name 是主伺服器設定的機器名稱（沒有時 nil）。
function server.powerCandidates()
    local list = {}
    for address, kind in component.list() do
        if kind == "gt_machine" or kind == "gt_batterybuffer" then
            local machine = namespace.statuses.multiblocks[address] or namespace.knownMachines[address]
            table.insert(list, {address = address, name = machine and machine.name or nil})
        end
    end
    table.sort(list, function(a, b) return (a.name or a.address) < (b.name or b.address) end)
    return list
end
function server.powerReading() return namespace.statuses.power end

server.getPowerHistory = require("server.usecases.get-power-history")(namespace)

--Reporting computers seen by the main server, for the overview (and tablets later).
--Returns a list sorted by name: {name, address, secondsAgo, stale}.
function namespace.getSources()
    local list = {}
    local now = computer.uptime()
    for name, source in pairs(namespace.sources) do
        local secondsAgo = now - source.lastSeen
        table.insert(
            list,
            {name = name, address = source.address, secondsAgo = secondsAgo, stale = secondsAgo > constants.sourceStaleTime}
        )
    end
    table.sort(list, function(a, b) return a.name < b.name end)
    return list
end
server.getSources = namespace.getSources

--The update is split in three parts (stage 3 of the architecture review); "server" stays one module, so saved
--settings and message names are unchanged:
--  core/net.lua        uplink, heartbeats, machine statuses and module reports to the main server
--  server/machines.lua machine reading in turns
--  server/power.lua    power buffer, report, history, per-source list and total
local net = require("core.net")(namespace, uplink)
local machines = require("server.machines")(namespace)
local power = require("server.power")(namespace, uplink, net)
local remoteMachines = require("server.remote-machines")(namespace)
local componentsLimitLib = require("lib.utils.components-limit")
--主機狀態畫面（「開始監控」與說明分頁的「開啟畫面」），見 server/topology-view.lua
--TPS 卡（可選）：每 tpsSeconds（30）秒讀一次（使用者定案：TPS 變化慢），存起來給主機狀態回報（5 秒）與 Main 的
--本機節點共用，不在畫面重畫時讀卡。
--  {dimMs, dimTps, serverMs, serverTps}；沒插卡 {missing = true}；讀失敗 {error = 訊息}（只顯示在面板的 TPS 欄，
--  不算模組錯誤、不影響其他回報）。見 lib/components/tpsCard.lua。
local tpsCard = require("lib.components.tpsCard")
local lastTps = nil
local tpsSeconds = 30
local lastTpsRead = -math.huge
local function readTps()
    if lastTps ~= nil and computer.uptime() - lastTpsRead < tpsSeconds then return lastTps end
    lastTpsRead = computer.uptime()
    local proxy = tpsCard.find()
    if proxy == nil then
        lastTps = {missing = true}
        return lastTps
    end
    local ok, reading, reason = pcall(tpsCard.read, proxy)
    if ok and type(reading) == "table" then
        lastTps = reading
    else
        local message = tostring(ok and reason or reading):gsub("[\r\n]+", " ")
        lastTps = {error = message:sub(1, 80)}
    end
    return lastTps
end
local topologyDeps = {
    getReports = function() return namespace.moduleReportStore.getModuleReports() end,
    components = function() return componentsLimitLib.get(state.get("componentBus")) end,
    tps = function() return lastTps end
}
local topology = require("server.topology-view")(namespace, topologyDeps)

--Module report "server" (every 5 seconds; only changes are sent): this computer's machines [address] = name,
--plus "_host" with what the main server's host status needs (addresses never start with "_"):
--  parent      name of the uplink this computer reports through (nil on the main server or while searching)
--  mode, depth uplink mode ("main", "direct", "relay", "searching") and hops to the main server
--  errors      [module path] = {message, kind = "load"|"run", secondsAgo} (core/runtime.lua runtime.errors)
--  components  {count, limit, bus}: limit = CPU/APU limit + the 元件匯流排 setting, nil when the CPU is unknown
--  tps         TPS 卡讀值（見上面 readTps）；舊版沒有這個欄位
local componentsLimit = require("lib.utils.components-limit")
local lastServerReport = -math.huge
local function publishServerReport()
    local now = computer.uptime()
    if now - lastServerReport < 5 then return end
    lastServerReport = now
    local data = machines.list()
    local host = {}
    local okUplink, status = pcall(uplink.status)
    if okUplink and type(status) == "table" then
        host.parent, host.mode, host.depth = status.parent, status.mode, status.depth
    end
    local okErrors, errors = pcall(function() return require("core.runtime").errors() end)
    if okErrors and type(errors) == "table" then
        for _, entry in pairs(errors) do
            if #entry.message > 200 then entry.message = entry.message:sub(1, 200) end
        end
        host.errors = errors
    end
    --區網連線自己的步驟錯誤（server.update 的 step）也放進去，Main 的主機狀態畫面看得到。
    for name, entry in pairs(namespace.stepErrors or {}) do
        host.errors = host.errors or {}
        host.errors["server:" .. name] = {kind = "run", message = entry.message:sub(1, 200)}
    end
    local okComponents, components = pcall(componentsLimit.get, state.get("componentBus"))
    if okComponents then host.components = components end
    local okTps, tps = pcall(readTps)
    if okTps then host.tps = tps end
    --顯示端（平板）：Main 的主機狀態標成「顯示端」，拿走或離開範圍不算沒回報
    local okDisplay, display = pcall(function() return require("lib.utils.displayMode").isDisplay() end)
    if okDisplay and display then host.display = true end
    data._host = host
    report.publish("server", data)
end

--Power per source on the main server, for the HUD power display, tablets and the web later.
--server.getPowerSources(): list sorted by name {name, address, isLocal, secondsAgo, stale, status}
--server.getPowerTotal([list]): sum of the sources that are not stale (see get-power-sources.lua)
server.getPowerSources = power.getPowerSources
server.getPowerTotal = power.getPowerTotal

--Module reports per source on the main server: list sorted by name {name, modules, data, secondsAgo, stale, isLocal, via}.
server.getModuleReports = namespace.moduleReportStore.getModuleReports
--Uplink of this computer: {mode = "main"|"direct"|"relay"|"searching", parent, depth, path}.
server.getUplinkStatus = uplink.status
server.getProbeLog = uplink.probeLog
--Last wiring problem seen in the past 30 seconds (message) or nil, for the menu (see server.update).
function server.getProblem()
    local problem = namespace.problem
    if problem and computer.uptime() - problem.at < 30 then return problem.message end
    local other = uplink.otherMain and uplink.otherMain()
    if other then
        return "網路上還有另一台 Main：" .. tostring(other) .. "。只能有一台勾「宣告自己是 Main」，請到那台取消勾選"
    end
    for name, entry in pairs(namespace.stepErrors or {}) do
        if computer.uptime() - entry.at < 30 then return "區網連線「" .. name .. "」出錯：" .. entry.message end
    end
    return nil
end

--主機狀態畫面：monitorView(onExit) 給「開始監控」，windowButton 給說明分頁的「開啟畫面」。
function server.monitorView(onExit) topology.monitor(onExit) end
--其他螢幕的監控畫面資料（lib/graphics/screens.lua、lib/graphics/panels.lua），見 server/feed.lua。
local feed = require("server.feed")(namespace, {topology = topology})
--Main 往下送資料（顯示端、遠端設定），見 server/downlink.lua。
local downlink = require("server.downlink")(namespace, uplink, feed)
server.downlink = downlink
namespace.downlink = downlink
--Main：全部自己算。其他主機（顯示端）：自己的模組回報用本機的，其他向 Main 要（每 5 秒，只要畫面要的）。
local mergeOwnPower
--非 Main 的電力面板：Main 送來的清單裡，本機那一筆換成本機最新讀值（沒有就加上），加總重算；
--Main 的資料還沒到時只用本機的。本機沒接電力緩衝時照用 Main 的。
mergeOwnPower = function(own, remote, me)
    local ownSource = nil
    for _, source in ipairs(type(own) == "table" and own.sources or {}) do
        if source.isLocal and type(source.status) == "table" and source.status.storedEU then ownSource = source end
    end
    if ownSource == nil then return remote end
    if type(remote) ~= "table" or type(remote.sources) ~= "table" then return own end
    local list, replaced = {}, false
    for _, source in ipairs(remote.sources) do
        if tostring(source.name) == me then
            local entry = {}
            for k, v in pairs(source) do entry[k] = v end
            entry.status, entry.stale, entry.secondsAgo, entry.isLocal = ownSource.status, false, 0, true
            table.insert(list, entry)
            replaced = true
        else
            table.insert(list, source)
        end
    end
    if not replaced then table.insert(list, ownSource) end
    local merged = {}
    for k, v in pairs(remote) do merged[k] = v end
    merged.sources = list
    merged.total = power.getPowerTotal(list)
    return merged
end

function server.feed(keys)
    local result = feed.build(keys)
    if namespace.serverData.isMain then return result end
    downlink.want(keys)
    local own = "report|" .. hostname.get() .. "|"
    local me = hostname.get()
    for _, key in ipairs(keys or {}) do
        --本機自己的回報（report|本機|…、本機有啟用的 module|…）用本機的，其他只從 Main 拿（使用者定案）
        local local_ = result[key] ~= nil and (key:sub(1, #own) == own
            or (key:sub(1, 7) == "module|" and type(result[key]) == "table" and result[key].host == me))
        if not local_ then
            local own_ = result[key]
            result[key] = nil
            local remote = downlink.get(key)
            if key == "power" then
                --電力：本機自己的那一筆用本機最新讀值（使用者回報：藍波頓接在子主機，子主機的電力不會更新；
                --以前連自己的讀值也只用 Main 轉回來的那份），其他主機的照 Main 的，加總重算
                local okMerge, merged = pcall(mergeOwnPower, own_, remote, me)
                if okMerge and merged ~= nil then remote = merged end
            end
            if remote ~= nil then result[key] = remote end
        end
    end
    return result
end
--「開始監控」的主機狀態：非 Main 有 Main 送來的資料就用它。
topologyDeps.ordered = function()
    if not namespace.serverData.isMain then
        downlink.want({"hosts"})
        local remote = downlink.get("hosts")
        if remote ~= nil then return remote end
    end
    return topology.collect()
end
function server.windowButton() return {name = "主機狀態", func = topology.window} end

--主選單清單與說明分頁的狀態（core/runtime.lua 的 getStatus）：文字、說明、顏色。
--清單上原本只看得出「執行中」，看不出有沒有連上 Main。找超過 searchFailSeconds 秒還沒連上標「連不上」。
local searchFailSeconds = 60
function server.getStatus()
    local colors = require("lib.graphics.colors")
    if namespace.serverData.isMain == true then return "Main", "本機是 Main，收集其他主機的回報。", nil end
    local status = uplink.status()
    if status.mode == "direct" then
        return "已連上", "直接連上 Main " .. tostring(status.parent) .. "。", nil
    elseif status.mode == "relay" then
        return "經" .. tostring(status.depth) .. "跳", "經由 " .. tostring(status.parent) .. " 連到 Main（" .. tostring(status.depth) .. " 跳）。", nil
    end
    local okModems, modemText = pcall(function() return require("lib.utils.modems").describeText() end)
    local detail = "還沒連上 Main，每 " .. constants.uplinkRetryInterval .. " 秒自動搜尋一次。"
    if status.lastProbeAgo then
        detail = detail .. "最近一次搜尋：" .. math.floor(status.lastProbeAgo) .. " 秒前，收到 " .. tostring(status.lastProbeResponses) .. " 個回應。"
    end
    if okModems and modemText then detail = detail .. modemText end
    if (status.searchingFor or 0) >= searchFailSeconds then
        return "連不上", detail .. "請確認 Main 已勾「宣告自己是 Main」、在網卡範圍內（T1 無線網卡 16 格），並看 Main 設定頁的「最近收到的搜尋」。", colors.red
    end
    return "找Main", detail, colors.yellow
end

--For the menu's status bar and 回報來源 tab.
function server.isMain()
    return namespace.serverData.isMain == true
end
namespace.getUplinkStatus = uplink.status
--主伺服器設定頁的「搜尋 Main」按鈕
namespace.searchMain = uplink.search
namespace.searchMainStatus = uplink.searchStatus

local savingInterval = 500
local savingCounter = savingInterval

--每一步各自 pcall：任何一步出錯，其他步驟（尤其心跳與回報）照跑；錯誤記在 namespace.stepErrors，
--由 server.getProblem() 給主選單顯示（標「錯誤」、說明分頁寫訊息），也會進主機狀態回報的 errors。
namespace.stepErrors = {}
namespace.stepTimes = {} --[步驟] = 上次耗時（秒），給說明分頁找最慢的一步
local function step(name, fn, ...)
    local started = computer.uptime()
    local results = table.pack(pcall(fn, ...))
    namespace.stepTimes[name] = computer.uptime() - started
    if results[1] then
        namespace.stepErrors[name] = nil
        return table.unpack(results, 2, results.n)
    end
    local message = tostring(results[2])
    if message:find("interrupted") then error(results[2], 0) end
    namespace.stepErrors[name] = {message = message, at = computer.uptime()}
    if flags.debug then print("區網連線 " .. name .. " 失敗：" .. message) end
    return nil
end

--暫停時（主選單按了「暫停」）只跑連線的部分：找上層、心跳與回報、主機狀態、往下傳送，
--不讀機器、不讀電力（使用者決定：暫停只停各模組的動作，區網連線一直在背景跑）。
--說明分頁：各步驟上次耗時，慢的在前，例如「讀機器 0.40、讀電力 0.05」（0.05 秒以下不列）。
function server.getTimings()
    local list = {}
    for name, took in pairs(namespace.stepTimes) do
        if took >= 0.05 then table.insert(list, {name = name, took = took}) end
    end
    table.sort(list, function(a, b) return a.took > b.took end)
    local parts = {}
    for _, item in ipairs(list) do table.insert(parts, string.format("%s %.2f", item.name, item.took)) end
    if #parts == 0 then return nil end
    return "各步驟（秒）：" .. table.concat(parts, "、")
end

--Main：每逢偶數整點（00:00、02:00……，和畫面「更新」同一個時鐘 os.date）把沒回報的主機從紀錄拿掉
--（使用者定案：拆掉的主機不必另外記時間，最晚兩小時就消失）。沒回報＝超過 sourceStaleTime（90 秒）
--沒收到任何訊息；拿掉後它再回報就照新主機重新出現。本機、顯示端照同樣規則（顯示端離線也會被拿掉）。
local lastSweepKey = nil
local function sweepStaleHosts()
    local okDate, date = pcall(os.date, "*t")
    if not okDate or type(date) ~= "table" or type(date.hour) ~= "number" then return end
    local key = tostring(date.year) .. "-" .. tostring(date.yday) .. "-" .. tostring(date.hour)
    if lastSweepKey == nil then lastSweepKey = key return end --剛開機的那個小時不清（主機都還沒回報）
    if key == lastSweepKey or date.hour % 2 ~= 0 then return end
    lastSweepKey = key
    local now = computer.uptime()
    local stale = {}
    local function check(name, lastSeen, isLocal)
        if isLocal or type(lastSeen) ~= "number" then return end
        if now - lastSeen > constants.sourceStaleTime then
            if stale[name] == nil then stale[name] = true end
        else
            stale[name] = false
        end
    end
    for name, source in pairs(namespace.sources or {}) do check(name, source.lastSeen) end
    for name, host in pairs(namespace.moduleReports or {}) do check(name, host.lastSeen, host.isLocal) end
    for name, source in pairs(namespace.powerSources or {}) do check(name, source.lastSeen, source.isLocal) end
    for name, gone in pairs(stale) do
        if gone then
            if namespace.sources then namespace.sources[name] = nil end
            if namespace.moduleReports then namespace.moduleReports[name] = nil end
            if namespace.powerSources then namespace.powerSources[name] = nil end
        end
    end
end

function server.networkUpdate()
    local isMain = namespace.serverData.isMain and true or false
    if isMain then pcall(sweepStaleHosts) end
    step("找上層", uplink.update)
    step("回報", net.update, isMain)
    step("主機狀態", publishServerReport)
    if isMain then namespace.statuses.moduleReports = namespace.moduleReportStore.getModuleReports() end
    pcall(downlink.update)
end

function server.update()
    local isMain = namespace.serverData.isMain and true or false
    if isMain then pcall(sweepStaleHosts) end

    step("找上層", uplink.update)
    --心跳與模組回報先送，後面讀機器、讀電力出錯也不會讓 Main 把這台判成離線。
    step("回報", net.update, isMain)
    step("主機狀態", publishServerReport)
    --顯示端（平板）只看面板，不讀機器與電力
    local okDisplay, display = pcall(function() return require("lib.utils.displayMode").isDisplay() end)
    display = okDisplay and display
    local changed = nil
    if not display then changed = step("讀機器", machines.update) end
    if changed then
        if isMain then
            event.push("notification", serialization.serialize(changed))
        else
            step("送機器狀態", net.sendStatuses, changed)
        end
    end
    if not display then step("讀電力", power.update, isMain) end
    if isMain then
        namespace.statuses.moduleReports = namespace.moduleReportStore.getModuleReports()
        local okRemote, remoteError = pcall(remoteMachines.update)
        if not okRemote and flags.debug then print("子主機機器清單更新失敗：" .. tostring(remoteError)) end
    else
        namespace.statuses.moduleReports = nil
    end
    local okDown, downError = pcall(downlink.update)
    if not okDown and flags.debug then print("往下傳送更新失敗：" .. tostring(downError)) end
    local okView, viewError = pcall(topology.update)
    if not okView and flags.debug then print("主機狀態畫面更新失敗：" .. tostring(viewError)) end
    if savingCounter == savingInterval then
        namespace.save()
        savingCounter = 0
    end
    savingCounter = savingCounter + 1
    return namespace.statuses
end

return server
