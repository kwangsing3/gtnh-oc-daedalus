--T8 重子完美：一次放一顆觸媒，照固定 18 顆的序列（相鄰兩顆涵蓋全部 15 種配對，每種剛好 3 顆），
--「組合已找到」是 Yes 或成功率 100% 就停。每顆用熔融無盡 144 L × 2^本輪同種已放次數，扣不到會停機，所以先補夠。
--接手時從感測資訊的已放清單接著放。結算後把輸出匯流排的觸媒搬回介面。預期 100%。
local common = require("modules.tools.purification.feeders.common")

local sequence = {"charm", "down", "strange", "top", "up", "bottom", "charm", "up", "down",
    "top", "bottom", "strange", "charm", "top", "up", "strange", "down", "bottom"}

return {tier = 8, poll = 1, sequence = sequence, new = function(params, _, adopt)
    local f = common.new(100, adopt)
    f.infinity = 0

    function f:step(c)
        local r = c.reading
        if not c.running or c.elapsed < 1 or r == nil or r.history == nil then return end
        local count = #r.history
        if r.found or (r.chance or 0) >= 100 then
            self.state = "等結算"
            self.value = "第 " .. count .. " 顆找到" .. (self.infinity > 0 and (" · 無盡 " .. common.short(self.infinity) .. " L") or "")
            if not self.told then
                self.told = true
                c.event("w", self.value)
                self:clear()
            end
            return
        end
        self.value = "已放 " .. count .. "/18 顆"
        if self.placed then
            if c.now < self.waitUntil then return end
            if count < self.placed then
                if c.now > self.waitUntil + 10 then self:fault(c, "r", "觸媒沒被吃", "第 " .. self.placed .. " 顆還在匯流排裡") end
                return
            end
            self.placed = nil
        end
        local index = count + 1
        if index > #sequence then
            self.state = "等結算"
            self:fault(c, "r", "找不到組合", "18 顆都放完了")
            return
        end
        if not c.canFeed then
            self.state = "等結算"
            self:fault(c, "y", "逾時", "放到第 " .. count .. " 顆還沒找到")
            return
        end
        self.state = "投料"
        local key, same = sequence[index], 0
        for _, used in ipairs(r.history) do
            if used == key then same = same + 1 end
        end
        local cost = 144 * 2 ^ same
        local stored = c.act.target("infinity")
        if stored < cost then
            local moved, stalled, reason = self:give(c, "infinity", math.floor(cost - stored))
            if stored + moved < cost then
                if stalled then self:fault(c, "r", "缺料", "熔融無盡（" .. tostring(reason) .. "）") end
                return
            end
        end
        local moved, stalled, reason = self:give(c, key, 1)
        if moved > 0 then
            self.placed, self.waitUntil = index, c.now + params.catalystWait
            self.infinity = self.infinity + cost
            self.fed = "觸媒 " .. index .. " 顆"
        elseif stalled then
            self:fault(c, "r", "缺料", "第 " .. index .. " 顆觸媒（" .. tostring(reason) .. "）")
        end
    end

    function f:cleanup(c)
        c.act.takeAll("output")
        return #c.act.contents("output") == 0
    end

    return f
end}
