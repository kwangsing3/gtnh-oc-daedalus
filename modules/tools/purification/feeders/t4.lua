--T4 中和：讀 pH 一次補足，每 0.01 用 1 個氫氧化鈉粉或 10 L 鹽酸（不是 10 的倍數的零頭會被吃掉但不算）。
--2 秒後重讀，差超過 0.05 就再補，最多 3 次。預期 100%。
local common = require("modules.tools.purification.feeders.common")

return {tier = 4, poll = 5, new = function(_, _, adopt)
    local f = common.new(100, adopt)
    f.tries, f.base, f.acid = 0, 0, 0

    local function fedText(self)
        local parts = {}
        if self.base > 0 then table.insert(parts, "氫氧化鈉 " .. self.base .. " 個") end
        if self.acid > 0 then table.insert(parts, "鹽酸 " .. self.acid .. " L") end
        self.fed = table.concat(parts, "、")
    end

    function f:step(c)
        if not c.running or c.elapsed < 1 then return end
        if c.reading and c.reading.ph then self.value = string.format("pH %.2f", c.reading.ph) end
        if self.done then self.state = "等結算" return end
        if self.left == nil then
            if self.waitUntil and c.now < self.waitUntil then return end
            if not c.reading or not c.reading.fresh or c.reading.ph == nil then self.readNow = true return end
            self.readNow = false
            local ph = c.reading.ph
            if math.abs(ph - 7) <= 0.05 then
                self.done, self.state = true, "等結算"
                self:clear()
                return
            end
            if self.tries >= 3 then
                self.done = true
                self:fault(c, "r", "補不準", string.format("補了 3 次還是 pH %.2f", ph))
                return
            end
            self.tries = self.tries + 1
            local steps = math.floor(math.abs(ph - 7) / 0.01 + 0.5)
            self.key = ph < 7 and "base" or "acid"
            self.left = ph < 7 and steps or steps * 10
            c.event("w", string.format("pH %.2f，補", ph) ..
                (ph < 7 and ("氫氧化鈉 " .. self.left .. " 個") or ("鹽酸 " .. self.left .. " L")))
        end
        if not c.canFeed then
            self.done = true
            self:fault(c, "y", "逾時", "還差 " .. self.left .. (self.key == "base" and " 個氫氧化鈉" or " L 鹽酸"))
            return
        end
        self.state = "投料"
        local moved, stalled, reason = self:give(c, self.key, self.left, self.key == "acid" and 10 or 1)
        self.left = self.left - moved
        self[self.key] = self[self.key] + moved
        fedText(self)
        if self.left <= 0 then
            self.left, self.waitUntil = nil, c.now + 2
        elseif stalled then
            self:fault(c, "r", "缺料", (self.key == "base" and "氫氧化鈉粉" or "鹽酸") .. "（" .. tostring(reason) .. "）")
        end
    end

    return f
end}
