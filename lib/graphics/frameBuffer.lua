--監控面板的畫面緩衝（照 NIDAS 的做法）：OC 畫在 GPU 緩衝區（setActiveBuffer 非 0）的 set/fill 不扣 GPU 預算，
--只有 bitblt 貼上螢幕才算，而且依貼上的面積計算。所以面板先整頁畫進自己的緩衝區，再只把內容有變的列貼上螢幕：
--框線、標題、標籤那些列每輪畫出來都一樣，就不會再送一次，只有數字變了的列才貼。
--  local fb = frameBuffer.new()
--  fb:draw(gpu, width, height, function(g) panels.draw(g, width, height, id, data) end)
--  fb:invalidate()   下次整頁貼（畫面被別的東西蓋過、出錯之後）
--  fb:free()         放掉緩衝區（離開畫面）
--  fb:canPatch(gpu, width, height)   上一次整頁畫成功、尺寸沒變（可以只改幾格）
--  fb:patch(gpu, drawFn)             只畫幾格（例如主機狀態的元件數字）：畫進緩衝區，只把畫到的範圍貼上螢幕
--畫圖函式拿到的 g 和 gpu 用法一樣：setActiveBuffer(0) 會換成這個緩衝區，set/fill 照畫並記下每列畫了什麼
--（座標、文字、顏色）。同樣的資料畫出同樣的呼叫，所以每列的紀錄一樣就表示那列沒變。
--配置緩衝區失敗（VRAM 不夠、舊版 OC 沒有緩衝區）時直接畫在螢幕上，和以前一樣。
local unicode = require("unicode")

local frameBuffer = {}
frameBuffer.__index = frameBuffer

function frameBuffer.new()
    return setmetatable({buffer = nil, gpu = nil, width = 0, height = 0, rows = nil, failed = false}, frameBuffer)
end

function frameBuffer:free()
    if self.buffer and self.gpu then pcall(self.gpu.freeBuffer, self.buffer) end
    self.buffer, self.rows = nil, nil
end

function frameBuffer:invalidate()
    self.rows = nil
    self.drawn = false
end

function frameBuffer:canPatch(gpu, width, height)
    return self.drawn == true and self.gpu == gpu and self.width == width and self.height == height
end

--確保有一塊 width × height 的緩衝區；失敗回傳 false（之後不再每輪重試配置，尺寸或 GPU 變了才再試）
function frameBuffer:ensure(gpu, width, height)
    if self.buffer and self.gpu == gpu and self.width == width and self.height == height then return true end
    if self.failed and self.gpu == gpu and self.width == width and self.height == height then return false end
    self:free()
    self.gpu, self.width, self.height, self.failed = gpu, width, height, false
    if gpu.allocateBuffer == nil then self.failed = true return false end
    local ok, buffer = pcall(gpu.allocateBuffer, width, height)
    if not ok or type(buffer) ~= "number" or buffer == 0 then
        self.failed = true
        return false
    end
    self.buffer = buffer
    return true
end

--包一層 gpu：導向緩衝區，記錄每列畫了什麼
local function recorder(gpu, buffer, height)
    local rows = {}
    for y = 1, height do rows[y] = {} end
    local fg, bg = 0xFFFFFF, 0x000000
    local function note(y, text)
        local row = rows[y]
        if row then row[#row + 1] = text end
    end
    local proxy = setmetatable({}, {__index = gpu})
    function proxy.setActiveBuffer(index)
        if index == 0 then index = buffer end
        return gpu.setActiveBuffer(index)
    end
    function proxy.getActiveBuffer() return 0 end
    function proxy.setForeground(color, palette)
        fg = tostring(color) .. (palette and "p" or "")
        return gpu.setForeground(color, palette)
    end
    function proxy.setBackground(color, palette)
        bg = tostring(color) .. (palette and "p" or "")
        return gpu.setBackground(color, palette)
    end
    function proxy.set(x, y, text, vertical)
        if vertical then
            for i = 0, #tostring(text) - 1 do note(y + i, "v" .. x .. "," .. fg .. "," .. bg .. "," .. tostring(text)) end
        else
            note(y, x .. "," .. fg .. "," .. bg .. "," .. tostring(text))
        end
        return gpu.set(x, y, text, vertical)
    end
    function proxy.fill(x, y, w, h, char)
        for row = y, y + h - 1 do note(row, "f" .. x .. "," .. w .. "," .. fg .. "," .. bg .. "," .. tostring(char)) end
        return gpu.fill(x, y, w, h, char)
    end
    function proxy.copy(x, y, w, h, tx, ty)
        --複製的內容記不下來，影響到的列一律當成有變
        for row = y + ty, y + ty + h - 1 do note(row, "c" .. tostring({})) end
        return gpu.copy(x, y, w, h, tx, ty)
    end
    return proxy, rows
end

--畫一頁：drawFn(g) 用 g 畫（和 gpu 用法相同）。畫圖出錯時照樣往外丟（呼叫端原本就包 pcall），
--但先切回螢幕、下次整頁貼。回傳貼上螢幕的列數。
function frameBuffer:draw(gpu, width, height, drawFn)
    self.drawn = false
    if not self:ensure(gpu, width, height) then
        drawFn(gpu)
        self.drawn = true
        return height
    end
    local proxy, rows = recorder(gpu, self.buffer, height)
    gpu.setActiveBuffer(self.buffer)
    local ok, message = pcall(drawFn, proxy)
    pcall(gpu.setActiveBuffer, 0)
    if not ok then
        self.rows = nil
        error(message, 0)
    end
    local signatures = {}
    for y = 1, height do signatures[y] = table.concat(rows[y], "\n") end
    local previous = self.rows
    local copied, y = 0, 1
    while y <= height do
        if previous == nil or previous[y] ~= signatures[y] then
            local first = y
            while y + 1 <= height and (previous == nil or previous[y + 1] ~= signatures[y + 1]) do y = y + 1 end
            gpu.bitblt(0, 1, first, width, y - first + 1, self.buffer, 1, first)
            copied = copied + (y - first + 1)
        end
        y = y + 1
    end
    self.rows = signatures
    self.drawn = true
    return copied
end

--只畫幾格：drawFn(g) 只能畫在上一次整頁畫過的位置上。每列只貼畫到的那一段；那幾列的紀錄清掉，
--下次整頁畫時一定重貼（緩衝區那時是整頁重畫的內容）。沒有緩衝區時直接畫在螢幕上。回傳貼了幾段。
function frameBuffer:patch(gpu, drawFn)
    if not self.buffer then
        drawFn(gpu)
        return 0
    end
    local spans = {}
    local height, width = self.height, self.width
    local function touch(x, y, w)
        if y < 1 or y > height or w < 1 then return end
        local span = spans[y]
        if span then
            span[1], span[2] = math.min(span[1], x), math.max(span[2], x + w - 1)
        else
            spans[y] = {x, x + w - 1}
        end
    end
    local buffer = self.buffer
    local proxy = setmetatable({}, {__index = gpu})
    function proxy.setActiveBuffer(index)
        if index == 0 then index = buffer end
        return gpu.setActiveBuffer(index)
    end
    function proxy.getActiveBuffer() return 0 end
    function proxy.set(x, y, text, vertical)
        text = tostring(text)
        if vertical then
            for i = 0, unicode.len(text) - 1 do touch(x, y + i, 1) end
        else
            touch(x, y, unicode.wlen(text))
        end
        return gpu.set(x, y, text, vertical)
    end
    function proxy.fill(x, y, w, h, char)
        for row = y, y + h - 1 do touch(x, row, w) end
        return gpu.fill(x, y, w, h, char)
    end
    gpu.setActiveBuffer(buffer)
    local ok, message = pcall(drawFn, proxy)
    pcall(gpu.setActiveBuffer, 0)
    if not ok then
        self:invalidate()
        error(message, 0)
    end
    local copied = 0
    for y, span in pairs(spans) do
        local x1, x2 = math.max(1, span[1]), math.min(width, span[2])
        if x2 >= x1 then
            gpu.bitblt(0, x1, y, x2 - x1 + 1, 1, buffer, x1, y)
            copied = copied + 1
        end
        if self.rows then self.rows[y] = false end
    end
    return copied
end

return frameBuffer
