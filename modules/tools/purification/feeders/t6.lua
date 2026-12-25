--T6 紫外線：鏡片倉照固定順序換 9 片。放對的那片，換片次數 +1、倒數 75～300 tick，倒數中鏡片被拿走
--整輪作廢；倒數完「要求的鏡片」那行才會變。只看那行有沒有變、不比對名稱（不吃伺服器語言）。
--每換一片 10%，9 片 90%，加水 100%。鏡片序列不存檔：伺服器剛重開時沒有那行，這一輪不保證、不判失敗。
local common = require("modules.tools.purification.feeders.common")

local lensCount = 9
local countdownSeconds = 16 --倒數最多 300 tick

return {tier = 6, poll = 1, new = function(params, _, adopt)
    local f = common.new(params.boost and 100 or 90, adopt)

    local function lensInside(c)
        local list = c.act.contents("main")
        if #list == 0 then return nil, 0 end
        for i = 1, lensCount do
            if c.act.isItem("lens" .. i, list[1]) then return i, #list end
        end
        return 0, #list
    end

    function f:step(c)
        local r = c.reading
        if not c.running or r == nil then return end
        for i = 1, lensCount do
            if not c.act.configured("lens" .. i) then
                self.expected = nil
                self:fault(c, "r", "鏡片沒設定", "在這台的設定按「讀取鏡片」")
                return
            end
        end
        if r.lensRequested == nil then
            self.expected = nil
            self.state, self.value = "不保證", "沒有鏡片序列"
            self:fault(c, "y", "不保證", "伺服器重開過，這一輪沒有鏡片序列")
            return
        end
        if r.lensTooEarly then self:fault(c, "r", "鏡片太早拿走", "倒數中鏡片不見了，這一輪作廢") end
        local swaps = r.lensSwaps or 0
        self.value = "鏡片 " .. swaps .. "/" .. lensCount

        if self.index == nil then
            --新一輪從第 1 片開始；接手時照倉裡的鏡片與換片次數判斷
            local inside = lensInside(c)
            if self.adopt and inside and inside > 0 and inside == swaps then
                self.index, self.line, self.placedAt = inside, r.lensRequested, c.now
            else
                if inside then
                    c.act.takeAll("main")
                    if lensInside(c) then
                        self.stalls = self.stalls + 1
                        if self.stalls >= 5 then self:fault(c, "r", "收不回鏡片", "鏡片倉裡的鏡片送不回介面") end
                        return
                    end
                end
                self.index, self.want = swaps, swaps + 1
            end
        end

        if self.want == nil and self.index < lensCount and swaps >= self.index then
            --那行變了就換下一片。接手時可能在開機前就變過了：過了最長倒數還沒變就當作已經變
            local changed = r.lensRequested ~= self.line
            local overdue = self.adopt and c.now - self.placedAt > countdownSeconds
            if changed or overdue then
                c.act.takeAll("main")
                if lensInside(c) then return end
                self.want = self.index + 1
            end
        end
        if self.want ~= nil then
            if self.want > lensCount then self.state = "等結算" return end
            self.state = "換鏡片"
            local line = r.lensRequested
            local moved, stalled, reason = self:give(c, "lens" .. self.want, 1)
            if moved > 0 then
                self.index, self.want, self.line, self.placedAt = self.want, nil, line, c.now
                self.fed = "鏡片第 " .. self.index .. " 片"
            elseif stalled then
                self:fault(c, "r", "缺料", "第 " .. self.want .. " 片鏡片（" .. tostring(reason) .. "）")
            end
            return
        end
        self.state = self.index >= lensCount and swaps >= lensCount and "等結算" or "倒數"
        if swaps < self.index and c.now - self.placedAt > 5 then
            self:fault(c, "r", "鏡片不符", "第 " .. self.index .. " 片不是要求的，檢查鏡片順序")
        end
    end

    --結束後收回最後一片（下一輪有開時，新的狀態機第一步也會收）
    function f:cleanup(c)
        c.act.takeAll("main")
        return #c.act.contents("main") == 0
    end

    return f
end}
