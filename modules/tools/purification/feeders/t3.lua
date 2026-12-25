--T3 絮凝：本輪總共要吃到 PAC 目標量（100,000 L 的整數倍），不是整數倍會扣成功率。
--第 1 秒讀已吃量（倉裡殘留的先被吃掉）再補差額；3 秒後重讀核對。
--預期 10% ＋ 每 10 萬 10%（90 萬 = 100%），加水 +15。
local common = require("modules.tools.purification.feeders.common")

local unit = 100000

return {tier = 3, poll = 3, new = function(params, _, adopt)
    local boost = params.boost and 15 or 0
    local function chanceFor(total) return math.min(100, 10 + 10 * total / unit + boost) end
    local f = common.new(chanceFor(params.pac), adopt)
    f.sent = 0

    local function show(self)
        local total = (self.eaten or 0) + self.sent
        self.value = "PAC " .. common.short(total) .. " / " .. common.short(self.goal or params.pac)
        self.fed = self.sent > 0 and ("PAC " .. common.short(self.sent)) or ""
    end

    local function lowerGoal(self, goal)
        self.goal = goal
        self.expected = chanceFor(goal)
    end

    function f:step(c)
        if not c.running or c.elapsed < 1 then return end
        if self.goal == nil then
            --倉裡殘留的先吃完，讀到的「已吃」才是起點
            local left = c.act.target("pac")
            if left > 0 and c.elapsed < 10 and not self.adopt then self.state = "等殘留吃完" return end
            if not c.reading or not c.reading.fresh then self.readNow = true return end
            self.readNow = false
            self.eaten = (c.reading.consumed or 0) + left
            self.goal = math.max(params.pac, math.ceil(self.eaten / unit) * unit)
            if self.eaten % unit ~= 0 then
                self:fault(c, "y", "有殘留", "開始前倉裡有剩，已吃 " .. common.short(self.eaten) .. "，補到整數倍")
            end
            local stock = c.available("pac")
            if stock ~= nil and self.eaten + stock < self.goal then
                --只夠一部分：送到 10 萬的整數倍，連眼前那一個整數倍都湊不到就不送
                local reachable = math.floor((self.eaten + stock) / unit) * unit
                lowerGoal(self, math.max(reachable, 0))
                self:fault(c, "r", "缺料", "PAC 只夠到 " .. common.short(reachable) .. "，預期 " .. math.floor(self.expected) .. "%")
            end
        end
        show(self)
        local total = self.eaten + self.sent
        if total < self.goal then
            self.state = "投料"
            if c.fraction >= 0.8 then
                --時間快到了：補完眼前這個整數倍就停
                local near = math.ceil(total / unit) * unit
                if near < self.goal then
                    lowerGoal(self, near)
                    self:fault(c, "y", "逾時", "送得太慢，停在 " .. common.short(near))
                    if total >= near then return end
                end
            end
            if not c.canFeed then
                self.state = "等結算"
                self:fault(c, "y", "逾時", "PAC 只送到 " .. common.short(total))
                return
            end
            local moved, stalled, reason = self:give(c, "pac", self.goal - total)
            self.sent = self.sent + moved
            if stalled then
                self:fault(c, "r", "缺料", "PAC 停在 " .. common.short(self.eaten + self.sent) .. "（" .. tostring(reason) .. "）")
            end
            show(self)
            self.verifyAt = c.now + 3
            return
        end
        self.state = "等結算"
        if self.verified or (self.verifyAt and c.now < self.verifyAt) then return end
        if not c.reading or not c.reading.fresh then self.readNow = true return end
        self.readNow = false
        local consumed = c.reading.consumed or 0
        if consumed >= self.goal then
            self.verified = true
        elseif c.canFeed and c.act.target("pac") == 0 then
            --倉裡已經空了、吃的量還不到：照實際吃的補
            self.eaten, self.sent = consumed, 0
        end
    end

    return f
end}
