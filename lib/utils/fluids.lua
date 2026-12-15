-- 讀 ME 網路裡的流體。
-- GTNH 的普通 ME 介面（me_interface）讀流體會失敗，要從 AE2 Fluid Crafting 的
-- 二合一接口（轉接器上顯示成 fluid_interface）讀；沒有的話才退回 me_interface。
local component = require("component")

local fluids = {}

local sources = {"fluid_interface", "me_interface"}

-- 回傳流體清單（table）；兩種介面都沒接或都讀失敗時回傳 nil
function fluids.inNetwork()
    for _, kind in ipairs(sources) do
        for address in component.list(kind, true) do
            local proxy = component.proxy(address)
            if proxy and proxy.getFluidsInNetwork then
                local ok, result = pcall(proxy.getFluidsInNetwork)
                if ok and type(result) == "table" then
                    return result
                end
            end
        end
    end
    return nil
end

-- 有沒有接任何可能讀得到流體的介面
function fluids.available()
    for _, kind in ipairs(sources) do
        if component.list(kind, true)() then return true end
    end
    return false
end

return fluids
