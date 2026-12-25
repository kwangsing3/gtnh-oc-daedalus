--淨水廠的週期追蹤（純邏輯，不碰元件）：一台主控一個，每秒吃一次主控的進度，吐出事件。
--  local cycle = require("modules.tools.purification.cycle").new()
--  cycle:update({active, progress, max}, now, decideAt, checkAt) -> 事件清單（依發生順序）
--      "adopt"   第一次看到時主控已經在跑（中途接手）
--      "start"   新一輪開始：hasWork 由 false 變 true，或進度變小（結束與下一輪開始在同一 tick）
--      "decide"  進度到決定點（每輪一次）    "check"  到驗收點（每輪一次）
--      "finish"  這一輪跑完、主控沒有接著開下一輪
--      "abort"   還沒跑完進度就沒了（斷電、主控被關）
--  cycle.round  第幾輪（從這次開機算起）   cycle.fraction、cycle.progress、cycle.max、cycle.running
--  cycle:elapsed()、cycle:remaining()      這一輪已過、剩下的秒數（20 tick = 1 秒）
local cycle = {}
cycle.__index = cycle

function cycle.new()
    return setmetatable({round = 0, running = false, progress = 0, max = 2400, fraction = 0}, cycle)
end

function cycle:elapsed() return self.progress / 20 end
function cycle:remaining() return math.max(0, (self.max - self.progress) / 20) end

function cycle:update(sample, now, decideAt, checkAt)
    local events = {}
    local first = self.at == nil
    local wasRunning, last, lastAt = self.running, self.progress, self.at
    self.at = now
    local max = tonumber(sample.max) or 0
    if not sample.active or max <= 0 then
        self.running = false
        if wasRunning then
            table.insert(events, last / self.max >= 0.97 and "finish" or "abort")
            self.progress, self.fraction = 0, 0
        end
        return events
    end
    local progress = tonumber(sample.progress) or 0
    self.running = true
    local begun = nil
    if first then
        begun = "adopt"
    elseif not wasRunning then
        begun = progress > 200 and "adopt" or "start"
    elseif progress < last then
        begun = progress > 200 and "adopt" or "start"
    elseif now - lastAt > (self.max - last) / 20 + 2 then
        begun = "adopt" --隔太久沒看（暫停過），中間已經換了一輪
    end
    self.progress, self.max, self.fraction = progress, max, progress / max
    if begun then
        self.round = self.round + 1
        self.decided, self.checked = false, false
        table.insert(events, begun)
    end
    if not self.decided and self.fraction >= decideAt then
        self.decided = true
        table.insert(events, "decide")
    end
    if not self.checked and self.fraction >= checkAt then
        self.checked = true
        table.insert(events, "check")
    end
    return events
end

return cycle
