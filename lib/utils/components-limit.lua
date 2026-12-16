--元件數量與上限（給主機狀態回報）。
--上限 Lua 讀不到，只能估：CPU／APU 的階數從 computer.getDeviceInfo() 的 processor 項目算（1/2/3 階 → 8/12/16，
--創造 → 1024），伺服器的元件匯流排讀不到，由主機設定頁「元件匯流排」手填，加到上限上。
--getDeviceInfo 的 product 寫法（"FlexiArch 2 Processor" 這類）照 OC 原始碼，還沒在遊戲內 dump 核對；
--認不出時上限回傳 nil。
local component = require("component")
local computer = require("computer")

local limits = {}

local tierLimit = {8, 12, 16}

function limits.count()
    local n = 0
    for _ in component.list() do n = n + 1 end
    return n
end

--CPU／APU 的元件上限，認不出時 nil。
function limits.processorLimit()
    if computer.getDeviceInfo == nil then return nil end
    local ok, info = pcall(computer.getDeviceInfo)
    if not ok or type(info) ~= "table" then return nil end
    local best = nil
    for _, device in pairs(info) do
        if type(device) == "table" and device.class == "processor" then
            local product = tostring(device.product or "")
            local limit = nil
            if product:find("Creative", 1, true) then
                limit = 1024
            else
                local tier = tonumber(product:match("(%d+)"))
                if tier and tierLimit[tier] then limit = tierLimit[tier] end
            end
            if limit and (best == nil or limit > best) then best = limit end
        end
    end
    return best
end

--{count, limit, bus}：limit = CPU／APU 上限 + 手填的元件匯流排；CPU 認不出時 limit 為 nil。
function limits.get(bus)
    bus = math.max(0, math.floor(tonumber(bus) or 0))
    local processor = limits.processorLimit()
    return {count = limits.count(), limit = processor and (processor + bus) or nil, bus = bus}
end

return limits
