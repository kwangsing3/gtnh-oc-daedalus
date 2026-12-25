--T1 澄清：輸入匯流排隨時備著 1 張活性碳濾網，新一輪開始時被扣掉。預期 70%，加水 85%。
local common = require("modules.tools.purification.feeders.common")

return {tier = 1, poll = 10, prep = true, new = function(params, _, adopt)
    local f = common.new(params.boost and 85 or 70, adopt)

    function f:step(c)
        if not c.canPrep then self.state = "等結算" return end
        if c.running and c.elapsed < 1 then return end
        if self.lookAt and c.now < self.lookAt then return end
        self.state = "備料"
        if c.act.target("filter") >= 1 then
            self.lookAt = c.now + 10
            self.value = "濾網已備"
            self:clear()
            return
        end
        local moved, stalled, reason = self:give(c, "filter", 1)
        if moved > 0 then
            self.fed, self.value = "濾網 1 張", "濾網已備"
            self:clear()
        else
            self.value = "缺濾網"
            if stalled then self:fault(c, "r", "缺料", "活性碳濾網（" .. tostring(reason) .. "）") end
        end
    end

    return f
end}
