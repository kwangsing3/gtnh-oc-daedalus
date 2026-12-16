-- 一台電腦可能同時有有線網卡和無線網卡；component.modem 只是「主要」那張，不一定是無線的。
-- 回報與轉送用這裡的函式：所有網卡都開 port、廣播時每張都送，回覆時用收到訊息的那張網卡
-- （modem_message 事件的第 2 個參數）。T1 無線網卡範圍只有 16 格，轉送距離要注意。
--
-- OC 的網路封包上限：8 個參數、8192 位元組（每個參數另計約 2 位元組）。送出前用 modems.fits() 檢查，
-- 超過時 modem 會丟錯，被 pcall 吞掉就變成訊息默默消失。

local component = require("component")

local modems = {}

modems.maxParts = 8
modems.maxPacketSize = 8192

function modems.all()
    local list = {}
    for address in component.list("modem", true) do
        local proxy = component.proxy(address)
        if proxy then table.insert(list, proxy) end
    end
    return list
end

function modems.openAll(port)
    for _, modem in ipairs(modems.all()) do pcall(modem.open, port) end
end

--診斷用：每張網卡的位址前 4 碼、是否無線、目前強度（無線才有）。
function modems.describe()
    local list = {}
    for _, modem in ipairs(modems.all()) do
        local okWireless, wireless = pcall(modem.isWireless)
        local entry = {short = tostring(modem.address):sub(1, 4), wireless = okWireless and wireless == true}
        if entry.wireless then
            local okStrength, strength = pcall(modem.getStrength)
            if okStrength then entry.strength = tonumber(strength) end
        end
        table.insert(list, entry)
    end
    return list
end

--modems.describe() 寫成一行，例如「網卡 1a2b 無線 400 格、3c4d 有線」。
function modems.describeText()
    local parts = {}
    for _, entry in ipairs(modems.describe()) do
        if entry.wireless then
            table.insert(parts, entry.short .. " 無線 " .. (entry.strength and (math.floor(entry.strength) .. " 格") or "強度?"))
        else
            table.insert(parts, entry.short .. " 有線")
        end
    end
    if #parts == 0 then return "沒有網卡" end
    return "網卡 " .. table.concat(parts, "、")
end

--收到訊息的那張網卡；找不到時用主要網卡。
function modems.get(localAddress)
    if localAddress ~= nil then
        local ok, proxy = pcall(component.proxy, localAddress)
        if ok and proxy and proxy.type == "modem" then return proxy end
    end
    return component.modem
end

--估算封包大小：字串長度、數字 8、布林 4，每個參數加 2。
function modems.size(...)
    local total = 0
    for i = 1, select("#", ...) do
        local value = select(i, ...)
        local kind = type(value)
        if kind == "string" then
            total = total + #value + 2
        elseif kind == "number" then
            total = total + 10
        else
            total = total + 6
        end
    end
    return total
end

--訊息名稱加參數是否放得進一個封包。
function modems.fits(...)
    return select("#", ...) <= modems.maxParts and modems.size(...) <= modems.maxPacketSize
end

--每張網卡都廣播；回傳是否至少一張送出。
function modems.broadcast(port, ...)
    if not modems.fits(...) then return false end
    local sent = false
    for _, modem in ipairs(modems.all()) do
        if pcall(modem.broadcast, port, ...) then sent = true end
    end
    return sent
end

--用指定網卡（localAddress，nil 時用主要網卡）送給 address；放不進一個封包時不送，回傳 false。
function modems.send(localAddress, address, port, ...)
    if not modems.fits(...) then return false end
    return (pcall(modems.get(localAddress).send, address, port, ...))
end

return modems
