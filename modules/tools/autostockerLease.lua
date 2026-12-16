-- 同一個 ME 網路只讓一台主機跑自動補貨（多台都啟用時避免重複下單、互相取消）。
--
-- 做法：負責的主機每 claimInterval 秒在 constants.autostockerLeasePort 廣播
--   "autostocker_claim", 網路代號, 主機名稱
-- 剛啟用的主機先聽 listenSeconds 秒：聽到同一網路有人負責就待命，沒聽到才自己負責。
-- 待命的主機 staleSeconds 秒沒聽到負責主機的廣播，就接手。
-- 兩台同時負責（同時開機、網路斷開後接回）時，主機名稱比較小的留下，另一台改待命。
--
-- 網路代號：OC 讀不到 ME 網路 ID，元件位址每台主機也不同，所以用 getCpus() 的 CPU 清單當指紋
-- （每台的名稱、容量、並行處理器數，排序後串起來），指紋相同就當成同一個 ME 網路（使用者選定的做法）。
-- CPU 都沒取名、規格又相同時，兩個不同的 ME 可能撞到同一個指紋。
-- 容量（storage）與並行處理器數（coprocessors）的欄位名稱還沒在遊戲內 dump 核對；讀不到時當空字串。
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

--由 CPU 清單算網路指紋：每台「名稱/容量/並行處理器數」，排序後串起來。
function lease.networkFromCpus(list)
    local parts = {}
    for i = 1, #list do
        local cpu = list[i]
        local function field(key)
            local ok, value = pcall(function() return cpu[key] end)
            if ok and value ~= nil then return tostring(value) end
            return ""
        end
        table.insert(parts, field("name") .. "/" .. field("storage") .. "/" .. field("coprocessors"))
    end
    table.sort(parts)
    return table.concat(parts, ",")
end

return lease
