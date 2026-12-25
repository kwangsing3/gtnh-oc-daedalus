--T5 電漿加熱：100 L 氦電漿加熱到 10,000 K，再 2,000 L 超級冷卻液降回 0 K，算一次循環（最少 30 秒）。
--電漿和冷卻液不能同時在倉裡；超過 12,500 K 這一輪作廢。每次循環 33%，加水 +15，最多 100%。
local common = require("modules.tools.purification.feeders.common")

local plasmaAmount, coolantAmount = 100, 2000
local cycleSeconds = 32

return {tier = 5, poll = 1, new = function(params, _, adopt)
    local goal = params.heatCycles
    local f = common.new(math.min(100, 33 * goal + (params.boost and 15 or 0)), adopt)
    f.plasma, f.coolant = 0, 0

    --把一批送完（可能分幾秒）；送完回傳 true
    local function push(self, c, key, amount, label)
        self.left = self.left or amount
        local moved, stalled, reason = self:give(c, key, self.left)
        self.left = self.left - moved
        self[key] = self[key] + moved
        self.fed = "電漿 " .. self.plasma .. " L、冷卻液 " .. self.coolant .. " L"
        if self.left <= 0 then self.left = nil return true end
        if stalled then self:fault(c, "r", "缺料", label .. "（" .. tostring(reason) .. "）") end
        return false
    end

    function f:step(c)
        local r = c.reading
        if not c.running or c.elapsed < 1 or r == nil or r.temperature == nil then return end
        local temperature, cycles = r.temperature, r.cycles or 0
        if temperature > 12500 then
            self:fault(c, "r", "過熱作廢", common.short(temperature) .. " K，超過 12,500 K")
        elseif temperature > 11000 then
            self:fault(c, "r", "過熱", common.short(temperature) .. " K")
        end

        if self.phase == nil then
            --新一輪，或中途接手：照倉裡有什麼、現在幾度決定從哪一步接
            if c.act.target("coolant") > 0 then
                self.phase = "cooling"
            elseif c.act.target("plasma") > 0 then
                self.phase = "heating"
            elseif temperature > 0 then
                self.phase = "cool" --溫度不上不下時只降溫：再加電漿可能超過 12,500 K
            else
                self.phase = "idle"
            end
        end
        local label = {idle = "等待", heat = "放電漿", heating = "加熱", cool = "放冷卻液", cooling = "冷卻"}
        self.value = "循環 " .. cycles .. "/" .. goal .. " · " .. label[self.phase] .. " " .. common.short(temperature) .. " K"

        if self.phase == "idle" then
            if self.idleAt and c.now - self.idleAt < 2 then return end --剛回 0 K：等循環數更新再判斷
            if cycles >= goal then self.state = "等結算" self:clear() return end
            if c.remaining < cycleSeconds then
                self.state = "等結算"
                self:fault(c, "y", "逾時", "只做了 " .. cycles .. " 次循環")
                return
            end
            self.phase = "heat"
        end
        self.state = "投料"
        if self.phase == "heat" then
            if push(self, c, "plasma", plasmaAmount, "氦電漿") then self.phase = "heating" end
        elseif self.phase == "heating" then
            if temperature >= 10000 then
                --倉裡還有電漿時不放冷卻液：先抽回
                if c.act.target("plasma") > 0 then c.act.drain("plasma", plasmaAmount) return end
                self.phase = "cool"
                if push(self, c, "coolant", coolantAmount, "超級冷卻液") then self.phase = "cooling" end
            elseif c.act.target("plasma") == 0 then
                --電漿吃完卻不到 10,000 K（接手時不是從 0 K 開始）：降回 0 K 重來
                self.coldFor = (self.coldFor or 0) + 1
                if self.coldFor >= 3 then self.coldFor, self.phase = nil, "cool" end
            end
        elseif self.phase == "cool" then
            if push(self, c, "coolant", coolantAmount, "超級冷卻液") then self.phase = "cooling" end
        elseif self.phase == "cooling" then
            if temperature <= 0 then
                self.coolSeconds = nil
                if c.act.target("coolant") > 0 then c.act.drain("coolant", coolantAmount) return end
                self.phase, self.idleAt = "idle", c.now
            elseif c.act.target("coolant") == 0 then
                --冷卻液吃完還沒回 0 K：再補一點
                self.coolSeconds = (self.coolSeconds or 0) + 1
                if self.coolSeconds >= 3 then self.coolSeconds, self.phase = nil, "cool" end
            end
        end
    end

    return f
end}
