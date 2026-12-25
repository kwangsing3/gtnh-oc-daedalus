--T7 除氣：解碼控制訊號，各送一次精確量（多放、少放都算失敗；倉裡的每秒被吃光並累計）。
--訊號 0：超級冷卻液 10,000 L。值 8 那位是 1：什麼都不放。值 1：惰性氣體，種類 = 值 2、4 兩位（氦氖氪氙）。
--值 2：熔融超導基底 1,440 L。值 4：熔融中子 4,608 L。預期 100%。
local common = require("modules.tools.purification.feeders.common")

local gases = {{"helium", 10000, "氦"}, {"neon", 7500, "氖"}, {"krypton", 5000, "氪"}, {"xenon", 2500, "氙"}}

--純函式：控制訊號 -> 要送的清單 {{key, amount, label}}
local function decode(signal)
    if signal == 0 then return {{"coolant", 10000, "冷卻液"}} end
    if signal >= 8 then return {} end
    local list = {}
    if signal % 2 == 1 then table.insert(list, gases[math.floor(signal / 2) % 4 + 1]) end
    if math.floor(signal / 2) % 2 == 1 then table.insert(list, {"superconductor", 1440, "超導基底"}) end
    if math.floor(signal / 4) % 2 == 1 then table.insert(list, {"neutronium", 4608, "熔融中子"}) end
    return list
end

local function bitsText(signal)
    local text = ""
    for _, bit in ipairs({8, 4, 2, 1}) do text = text .. (math.floor(signal / bit) % 2) end
    return text
end

return {tier = 7, poll = 3, decode = decode, new = function(_, _, adopt)
    local f = common.new(100, adopt)

    --已放過的（接手，或上一輪倉裡有剩）：用流體顯示名稱對，從要送的量扣掉；對不上就不送
    local function start(self, c, r)
        self.queue = {}
        local inserted = {}
        for _, entry in ipairs(r.inserted or {}) do inserted[entry.label] = entry.amount end
        for _, item in ipairs(decode(r.signal)) do
            local left = item[2]
            for _, label in ipairs(c.act.labels(item[1])) do
                if inserted[label] then
                    left = left - inserted[label]
                    inserted[label] = nil
                end
            end
            if left > 0 then table.insert(self.queue, {key = item[1], left = left, amount = item[2], label = item[3]}) end
            if left < 0 then self:fault(c, "r", "放太多", item[3] .. " 已經超過 " .. item[2] .. " L") end
        end
        if next(inserted) ~= nil then
            self:fault(c, "r", "有殘留", "倉裡有不該放的流體，這一輪可能失敗")
            if self.adopt then
                self.queue, self.expected = {}, nil
            end
        end
    end

    function f:step(c)
        local r = c.reading
        if not c.running or c.elapsed < 1 or r == nil or r.signal == nil then return end
        if self.queue == nil then
            if not r.fresh then self.readNow = true return end
            self.readNow = false
            start(self, c, r)
            self.total = #self.queue
        end
        local prefix = "訊號 " .. bitsText(r.signal)
        local item = self.queue[1]
        if item and c.canFeed then
            self.state = "投料"
            self.value = prefix .. " · 送" .. item.label
            local moved, stalled, reason = self:give(c, item.key, item.left)
            item.left = item.left - moved
            if item.left <= 0 then
                table.remove(self.queue, 1)
                self.fed = self.fed .. (self.fed ~= "" and "、" or "") .. item.label .. " " .. item.amount .. " L"
                c.event("w", prefix .. "：" .. item.label .. " " .. item.amount .. " L 已送")
                self.verifyAt = c.now + 2
            elseif stalled then
                self:fault(c, "r", "缺料", item.label .. " 還差 " .. item.left .. " L（" .. tostring(reason) .. "）")
            end
            return
        end
        if item then self:fault(c, "y", "逾時", item.label .. " 還差 " .. item.left .. " L") end
        self.state = "等結算"
        local ok, bad = 0, {}
        for i = 1, 4 do
            if r.bits[i] then ok = ok + 1 elseif r.bits[i] == false then table.insert(bad, i) end
        end
        self.value = prefix .. (ok > 0 and (" · " .. ok .. " 項 OK") or "")
        self.bad = #bad > 0 and ("第 " .. table.concat(bad, "、") .. " 項 NOT OK") or nil
        if not self.verified and not self.queue[1] and (self.verifyAt == nil or c.now >= self.verifyAt) then
            if not r.fresh then self.readNow = true return end
            self.readNow, self.verified = false, true
            if self.bad and not self.problem then self:fault(c, "r", "沒全部 OK", self.bad) end
        end
        --驗收點清倉：殘留的下一輪第一秒會被吃掉變成多放
        if not c.canPrep and not self.cleared then
            self.cleared = true
            for _, key in ipairs({"coolant", "helium", "neon", "krypton", "xenon", "superconductor", "neutronium"}) do
                local left = c.act.target(key)
                if left > 0 then
                    self.cleared = false
                    c.act.drain(key, left)
                    self:fault(c, "y", "清倉", "抽回殘留的流體")
                end
            end
        end
    end

    function f:reason() return self.bad end

    return f
end}
