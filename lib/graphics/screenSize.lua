--監控螢幕的解析度依螢幕拼了幾格決定（使用者要求：拼法不同就顯示不同的版面）。
--螢幕的 getAspectRatio() 回傳整面螢幕寬、高各幾格方塊；gpu.getResolution() 只和 GPU／螢幕階數有關、
--不管拼幾格，所以以前每塊監控螢幕都設成最大解析度、畫一樣的版面。
--每格 perBlock 字（寬 48、高 24：OC 的字高是寬的 2 倍，48×24 剛好填滿一格方塊、不留黑邊）；
--超過 maxBlocksHigh（3）格高時整體等比例縮小密度（資訊量停在 3 格高，字跟著放大）；最後不超過 maxResolution()。
--對應面板版面（面板依字寬選版面）：1 格寬 48 字＝窄版、2 格寬 96 字＝兩欄、3 格以上寬（最多 160 字）＝寬版。
--  screenSize.fit(gpu[, screen]) -> width, height, aspectW, aspectH   不改解析度
--  screenSize.apply(gpu[, screen]) -> changed, width, height           設好解析度
--  screenSize.signature(gpu[, screen]) -> 字串                        拼法或 GPU 換了就不同（每 10 秒比對）
--都包 pcall：讀不到比例（舊螢幕、模擬器）時用 maxResolution()。
local component = require("component")

local screenSize = {}

screenSize.perBlock = {48, 24}
screenSize.maxBlocksHigh = 3

local function aspect(gpu, screen)
    local address = screen
    if address == nil then
        local ok, bound = pcall(gpu.getScreen)
        if ok then address = bound end
    end
    if address == nil then return nil end
    local ok, w, h = pcall(component.invoke, address, "getAspectRatio")
    if ok and tonumber(w) and tonumber(h) and w > 0 and h > 0 then return math.floor(w), math.floor(h) end
    return nil
end

function screenSize.fit(gpu, screen)
    local maxW, maxH = gpu.maxResolution()
    --OC 平板的內建螢幕 getAspectRatio 只算 1 格，照拼法算會變 48×24；平板一律用 GPU 的最大解析度（80×25）
    local okTablet, tablet = pcall(function() return require("lib.utils.displayMode").isTablet() end)
    if okTablet and tablet then return maxW, maxH end
    local aw, ah = aspect(gpu, screen)
    if aw == nil then return maxW, maxH end
    local w, h = aw * screenSize.perBlock[1], ah * screenSize.perBlock[2]
    local scale = 1
    if ah > screenSize.maxBlocksHigh then scale = screenSize.maxBlocksHigh / ah end
    scale = math.min(scale, maxW / w, maxH / h)
    w = math.max(1, math.min(maxW, math.floor(w * scale)))
    h = math.max(1, math.min(maxH, math.floor(h * scale)))
    return w, h, aw, ah
end

function screenSize.apply(gpu, screen)
    local w, h = screenSize.fit(gpu, screen)
    local okRes, cw, ch = pcall(gpu.getResolution)
    if okRes and cw == w and ch == h then return false, w, h end
    pcall(gpu.setResolution, w, h)
    return true, w, h
end

function screenSize.signature(gpu, screen)
    local aw, ah = aspect(gpu, screen)
    local okMax, maxW, maxH = pcall(gpu.maxResolution)
    return tostring(aw) .. "x" .. tostring(ah) .. "/" .. tostring(okMax and maxW) .. "x" .. tostring(okMax and maxH)
end

return screenSize
