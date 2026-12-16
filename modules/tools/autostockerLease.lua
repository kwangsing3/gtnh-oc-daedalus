-- 同一個 ME 網路只讓一台主機跑自動補貨（多台都啟用時避免重複下單、互相取消）。
--
-- 做法：負責的主機每 claimInterval 秒在 constants.autostockerLeasePort 廣播
--   "autostocker_claim", 網路代號, 主機名稱
-- 剛啟用的主機先聽 listenSeconds 秒：聽到同一網路有人負責就待命，沒聽到才自己負責。
-- 待命的主機 staleSeconds 秒沒聽到負責主機的廣播，就接手。
-- 兩台同時負責（同時開機、網路斷開後接回）時，主機名稱比較小的留下，另一台改待命。
--
-- 網路代號：設定頁的「ME網路名稱」（autostockerConfig 的 network）；沒填時用 ME 的 CPU 清單
-- （台數與名稱）自動算。CPU 都沒取名時，不同 ME 的 CPU 台數一樣就會被當成同一網路，這時請各自填名稱。
-- 廣播只到得了收得到的網卡（同一條有線網路，或無線網卡的範圍內），不經主伺服器轉送。
local event = require("event")
local computer = require("computer")
local constants = require("configuration.constants")
local modems = require("lib.utils.modems")
local hostname = require("lib.utils.hostname")

local lease = {}

local claimInterval = 10
local listenSeconds = 2 * claimInterval + 1
local staleSeconds = 3 * claimInterval + 5

local port = constants.autostockerLeasePort
local role = "off"          -- off / listening / owner / standby
local startedAt = 0
local network = nil
local lastClaim = -math.huge
local others = {}           -- [主機名稱] = 最後聽到的時間（只記同一網路的）
local listener = nil

local function onMessage(_, _, _, messagePort, _, name, claimNetwork, claimHost)
    if messagePort ~= port or name ~= "autostocker_claim" then return end
    if type(claimHost) ~= "string" or claimHost == hostname.get() then return end
    if network == nil or claimNetwork ~= network then return end
    others[claimHost] = computer.uptime()
end

local function start(now)
    modems.openAll(port)
    listener = onMessage
    event.listen("modem_message", listener)
    role = "listening"
    startedAt = now
    others = {}
end

function lease.stop()
    if listener then event.ignore("modem_message", listener) end
    listener = nil
    role = "off"
    others = {}
end

--最近聽到、還沒過時的其他負責主機中，名稱最小的；沒有時回傳 nil。
local function currentOther(now)
    local best = nil
    for name, seenAt in pairs(others) do
        if now - seenAt > staleSeconds then
            others[name] = nil
        elseif best == nil or name < best then
            best = name
        end
    end
    return best
end

--每次自動補貨 update 呼叫：networkId 是這次算出的網路代號（nil 表示讀不到 ME，暫不判斷）。
--回傳這台現在能不能下單。
function lease.update(networkId)
    local now = computer.uptime()
    if role == "off" then start(now) end
    if networkId == nil then return false end
    if networkId ~= network then
        --換了網路（或第一次讀到）：重新聽一輪
        network = networkId
        others = {}
        role = "listening"
        startedAt = now
    end
    local other = currentOther(now)
    if role == "listening" then
        if other ~= nil then
            role = "standby"
        elseif now - startedAt >= listenSeconds then
            role = "owner"
        end
    elseif role == "standby" then
        if other == nil then role = "owner" end
    elseif role == "owner" then
        if other ~= nil and other < hostname.get() then role = "standby" end
    end
    if role == "owner" and now - lastClaim >= claimInterval then
        modems.broadcast(port, "autostocker_claim", network, hostname.get())
        lastClaim = now
    end
    return role == "owner"
end

--給主選單：狀態文字（nil 表示照常顯示「執行中」）與說明。
function lease.status()
    if role == "listening" then
        return "確認中", "正在確認同一個 ME 網路有沒有其他主機在負責自動補貨，約 " .. listenSeconds .. " 秒。"
    elseif role == "standby" then
        local other = currentOther(computer.uptime()) or "其他主機"
        return "待命", "已由 " .. other .. " 負責（同一個 ME 網路只有一台主機下單）。那台停止回報 "
            .. staleSeconds .. " 秒後由這台接手。"
    end
    return nil
end

function lease.role()
    return role
end

function lease.owner()
    if role == "owner" then return hostname.get() end
    if role == "standby" then return currentOther(computer.uptime()) end
    return nil
end

--由 CPU 清單算網路代號：台數加排序後的名稱。
function lease.networkFromCpus(list)
    local names = {}
    for i = 1, #list do
        local name = list[i].name
        if name ~= nil and name ~= "" then table.insert(names, tostring(name)) end
    end
    table.sort(names)
    return "cpu" .. #list .. ":" .. table.concat(names, ",")
end

return lease
