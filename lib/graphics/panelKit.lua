--監控面板共用的畫筆（機器、電力、主機狀態、礦物處理、自動補貨面板共用）。
--  local pen = panelKit.pen({text = 預設字色, empty = 長條空格色, frame = 框線色, title = 標題色})
--  pen.bind(gpu)                        每次畫之前綁上這次拿到的 gpu（畫面緩衝包過的那個，見 frameBuffer.lua）
--  pen.put(x, y, 文字[, 色])            寫字
--  pen.putRight(x, y, 寬, 文字[, 色])   靠右（先截到寬度內）
--  pen.line(x, y, 寬, 左[, 色, 右, 色]) 左右各一段，左邊截到不蓋右邊
--  pen.bar(x, y, 寬, 比例 0～1[, 色])   █ 填滿、░ 空格
--  pen.box(x, y, 寬, 高, 標題)          ┌─ 標題 ─┐ 外框
--  pen.frame(寬, 高, 標題)              整個面板的外框（box(1, 1, ...)）
--右上角的更新時間（自動補貨、合成計時；資料沒變時 panels.render 只重畫這一格）：
--  panelKit.clockWidth(前後空白)        「更新 HH:MM:SS」加前後空白的寬度（固定）
--  panelKit.drawClock(gpu, cell)        cell = {x, y, pad = 前後空白}；nil 時不畫
--函式是閉包，可以直接拿成 local（local put = pen.put），不用冒號呼叫。
--只用綁上的 gpu 畫：不要改用 graphics.text 或 graphics.context().gpu，畫面緩衝才比對得到。
--中文字佔 2 格：寬度一律用 gui.textWidth／gui.truncate。
local gui = require("lib.graphics.gui")

local panelKit = {}

panelKit.colors = {
    frame = 0x5A5A5A, white = 0xFFFFFF, label = 0x7A7A7A, green = 0x4EE07A, red = 0xFF5A5A,
    yellow = 0xFFC940, cyan = 0x40D8FF, magenta = 0xFF40FF, dim = 0x2A2A2A
}

function panelKit.clockWidth(pad)
    return gui.textWidth("更新 00:00:00") + 2 * #(pad or "")
end

function panelKit.drawClock(target, cell)
    if type(cell) ~= "table" then return end
    local ok, clock = pcall(os.date, "%H:%M:%S")
    if not ok or clock == nil then return end
    local pad = cell.pad or ""
    pcall(target.setActiveBuffer, 0)
    target.setBackground(0x000000)
    target.setForeground(panelKit.colors.label)
    target.set(cell.x, cell.y, pad .. "更新 " .. tostring(clock) .. pad)
    target.setForeground(panelKit.colors.white)
end

function panelKit.pen(options)
    options = options or {}
    local c = panelKit.colors
    local textColor = options.text or c.white
    local emptyColor = options.empty or c.dim
    local frameColor = options.frame or c.frame
    local titleColor = options.title or c.white
    local gpu
    local pen = {}

    function pen.bind(target) gpu = target end
    function pen.gpu() return gpu end

    function pen.put(x, y, text, color)
        gpu.setForeground(color or textColor)
        gpu.set(x, y, text)
    end
    local put = pen.put

    function pen.putRight(x, y, w, text, color)
        text = gui.truncate(text, w)
        put(x + w - gui.textWidth(text), y, text, color)
    end

    function pen.line(x, y, w, left, leftColor, right, rightColor)
        local rw = right and gui.textWidth(right) or 0
        if left then put(x, y, gui.truncate(left, math.max(1, w - rw - 1)), leftColor) end
        if right then pen.putRight(x, y, w, right, rightColor) end
    end

    function pen.bar(x, y, w, ratio, color)
        if w < 1 then return end
        local filled = math.max(0, math.min(w, math.floor(w * (tonumber(ratio) or 0) + 0.5)))
        put(x, y, string.rep("█", filled), color)
        put(x + filled, y, string.rep("░", w - filled), emptyColor)
    end

    function pen.box(x, y, w, h, title)
        put(x, y, "┌─", frameColor)
        put(x + 2, y, " " .. title .. " ", titleColor)
        local used = 2 + gui.textWidth(title) + 2
        put(x + used, y, string.rep("─", math.max(0, w - used - 1)) .. "┐", frameColor)
        for row = y + 1, y + h - 2 do
            put(x, row, "│", frameColor)
            put(x + w - 1, row, "│", frameColor)
        end
        put(x, y + h - 1, "└" .. string.rep("─", w - 2) .. "┘", frameColor)
    end

    function pen.frame(w, h, title) pen.box(1, 1, w, h, title) end

    return pen
end

return panelKit
