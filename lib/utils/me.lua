-- 找出查 ME 網路用的元件。
-- 遊戲內實測（GTNH 2.9.2 的 OC，透過適配器）：
-- - me_controller（適配器貼 ME 控制器）有全部網路方法：getCraftables、getItemInNetwork、
--   getCpus、getFluidsInNetwork、getEssentiaInNetwork 等
-- - me_interface（普通 ME 接口）、fluid_interface（二合一接口）只有介面設定方法，沒有網路方法
-- - 適配器接在 P2P 通道上只會出現 aemultipart
-- 所以優先用 me_controller，沒有才退回 me_interface（其他版本的 me_interface 可能有網路方法）。
local component = require("component")

local me = {}

local sources = {"me_controller", "me_interface"}

-- 回傳第一個有 method 這個網路方法的 ME 元件（proxy）與它的類型；
-- 都沒有時回傳 nil。method 預設 "getCraftables"。
function me.get(method)
    method = method or "getCraftables"
    for _, kind in ipairs(sources) do
        for address in component.list(kind, true) do
            local proxy = component.proxy(address)
            if proxy and proxy[method] ~= nil then
                return proxy, kind
            end
        end
    end
    return nil
end

-- 找不到 ME 時，畫面上第一行之後的接線說明
me.hintLines = {
    "請把適配器（Adapter）貼在 ME 控制器旁，",
    "可用 OC 纜線把適配器接到這台電腦。",
    "ME 接口、二合一接口、P2P 都讀不到網路。"
}

return me
