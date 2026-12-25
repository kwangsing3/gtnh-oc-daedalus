--八級投料狀態機的共同部分（純邏輯，不碰元件）。每個 t<N>.lua 回傳
--  {tier = N, poll = 平常幾秒讀一次感測資訊, prep = 這台沒在跑也要備下一輪的料（T1、T2）,
--   new = function(params, previous, adopt) -> 狀態機}
--params：{boost, ozone, pac, heatCycles, catalystWait}（boost = 這一級接了加水）；previous = 上一輪的狀態機；
--adopt = 中途接手。狀態機的欄位（面板與驗收用）：
--  state 階段文字、value 關鍵值、fed 本輪投了什麼、expected 預期成功率（nil = 不判）、
--  problem = {level = "r"／"y", short, detail} 或 nil、blocked = 下一輪不能開的原因
--  f:step(c)  每秒一次。c = {
--    now, elapsed, remaining, fraction（這一輪過了幾成）, running（這台這一輪在跑）,
--    canFeed 還沒到決定點, canPrep 還沒到驗收點, reading 最近一次感測讀值（剛讀的 fresh = true）,
--    available(原料) ME 加介面裡有多少（讀不到 nil）, event(顏色, 文字),
--    act = {give(原料, 量[, 倍數]) -> 搬了多少, 原因；target(原料) 機器那一面有多少；
--           drain(原料, 量) 抽回；takeAll(路徑) 收回那一面的物品；contents(路徑) 那一面的物品；
--           isItem(原料, 物品)；labels(原料) 來源那一面這種流體的顯示名稱；configured(原料)；disable(原因)}}
--  f:cleanup(c)（可省略）這台結束一輪後收東西，回傳 true = 收完了
local common = {}

local stallLimit = 5

function common.new(expected, adopt)
    local f = {state = "等開始", value = "", fed = "", expected = expected, adopt = adopt, stalls = 0}

    --同一個問題只記一次事件
    function f:fault(c, level, short, detail)
        if self.problem and self.problem.short == short and self.problem.detail == detail then return end
        self.problem = {level = level, short = short, detail = detail}
        c.event(level, short .. "：" .. detail)
    end

    function f:clear() self.problem = nil end

    --送一批，回傳實際搬的量；連續 stallLimit 次搬不動時第二個回傳值是 true
    function f:give(c, key, amount, step)
        local moved, reason = c.act.give(key, amount, step)
        if moved > 0 then
            --搬不動之後又搬得動（ME 補貨了）：把「缺料」拿掉
            if self.stalls >= stallLimit and self.problem and self.problem.short == "缺料" then self:clear() end
            self.stalls = 0
        else
            self.stalls = self.stalls + 1
        end
        return moved, self.stalls >= stallLimit, reason
    end

    return f
end

--1,024k、300k、4.2M 這種短數字
function common.short(value)
    value = tonumber(value) or 0
    if value >= 1e6 and value ~= 1024000 then return string.format("%.1fM", value / 1e6) end
    if value >= 1e4 then return string.format("%dk", math.floor(value / 1000 + 0.5)) end
    return tostring(math.floor(value + 0.5))
end

return common
