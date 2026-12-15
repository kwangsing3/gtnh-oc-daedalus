-- 讀 ME 網路裡的流體。
-- 從 ME 控制器（me_controller）讀，沒有才退回 me_interface，見 lib/utils/me.lua。
local me = require("lib.utils.me")

local fluids = {}

-- 回傳流體清單（table）；找不到 ME 或讀取失敗時回傳 nil
function fluids.inNetwork()
    local net = me.get("getFluidsInNetwork")
    if net == nil then return nil end
    local ok, result = pcall(net.getFluidsInNetwork)
    if ok and type(result) == "table" then
        return result
    end
    return nil
end

-- 有沒有接讀得到流體的 ME 元件
function fluids.available()
    return me.get("getFluidsInNetwork") ~= nil
end

return fluids
