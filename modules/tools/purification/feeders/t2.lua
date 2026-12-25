--T2 臭氧：新一輪開始時扣掉倉裡的臭氧，所以在開始後到驗收點之前補到設定的檔位，給下一輪用。
--預期依檔位 20／40／60／80%，加水 +15。倉裡超過 1,024,000 L 時開始配方會爆炸：任何時候讀到超過就停用、抽回。
local common = require("modules.tools.purification.feeders.common")

local limit = 1024000
local levels = {{1024000, 80}, {512000, 60}, {256000, 40}, {128000, 20}}

local function levelFor(amount)
    for _, level in ipairs(levels) do
        if amount >= level[1] then return level[1], level[2] end
    end
    return nil, 0
end

return {tier = 2, poll = 10, prep = true, new = function(params, previous, adopt)
    --這一輪吃掉的是上一輪備好的量；接手或沒讀過就不判
    local loaded = not adopt and previous and previous.amount or nil
    local expected = nil
    if loaded then
        local level, chance = levelFor(loaded)
        expected = level and chance + (params.boost and 15 or 0) or nil
    end
    local f = common.new(expected, adopt)
    local goal = math.min(params.ozone, limit)

    function f:step(c)
        if c.running and c.elapsed < 1 then return end
        if self.lookAt and c.now < self.lookAt and c.canPrep then return end
        local amount = c.act.target("ozone")
        self.amount = amount
        self.value = "臭氧 " .. common.short(amount)
        if amount > limit then
            self.blocked = "臭氧超量"
            c.act.disable("臭氧 " .. common.short(amount) .. " 超過上限")
            self:fault(c, "r", "臭氧超量", "倉裡超過 1,024,000 L，已停用並抽回")
            c.act.drain("ozone", amount - limit)
            return
        end
        self.blocked = nil
        if not c.canPrep then
            self.state = "等結算"
            self.lookAt = c.now + 3
            return
        end
        if amount >= goal then
            self.state, self.lookAt = "已補好", c.now + 5
            self.value = self.value .. " 已補好"
            self:clear()
            return
        end
        self.state = "補臭氧"
        local want = goal
        local stock = c.available("ozone")
        if stock ~= nil and amount + stock < goal then
            --補不到設定的檔位：補到能達到的最高檔
            want = levelFor(amount + stock)
            if want == nil then
                self:fault(c, "r", "缺料", "臭氧不到最低檔 128k")
                self.lookAt = c.now + 5
                return
            end
            self:fault(c, "y", "臭氧不足", "只夠補到 " .. common.short(want))
            if amount >= want then
                self.state, self.lookAt = "已補好", c.now + 5
                return
            end
        end
        local moved, stalled, reason = self:give(c, "ozone", want - amount)
        if moved > 0 then
            self.sent = (self.sent or 0) + moved
            self.fed = "臭氧 " .. common.short(self.sent)
        elseif stalled then
            self:fault(c, "r", "缺料", "臭氧送不進去（" .. tostring(reason) .. "）")
        end
    end

    return f
end}
