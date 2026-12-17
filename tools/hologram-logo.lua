-- Daedalus LOGO 全像投影（燒進微控制器的 EEPROM，開機自動跑）
-- 需要：全像投影機 T2（三色、旋轉）貼著微控制器。圖案照 lib/graphics/logo.lua 的迷宮＋翅膀。
-- 大小：S=2 時投影區 6×4×6 格，LOGO 約寬 3.25、高 3 格，底部離投影機頂面 1 格，置中、繞垂直軸轉。
local S, P, Y0, D, SPD = 2, 2, 8, 2, 30 -- 縮放、每像素幾個體素、底部高度（體素）、厚度、轉速（度/秒）
local h = component.proxy(component.list("hologram")() or error("找不到全像投影機"))
local m = {
  "11111111111", "10000000001", "10111111101", "10100000101",
  "10101110101", "10101010101", "10101000101", "10101111101",
  "10100000001", "10111111111", "10000000000"}
h.clear()
h.setScale(S)
h.setPaletteColor(1, 0x00DBFF) -- 外圈
h.setPaletteColor(2, 0x6644FF) -- 內圈（投影機只有三色，藍與紫合成一色）
h.setPaletteColor(3, 0xFF00FF) -- 翅膀
local x0 = (48 - 13 * P) // 2
local z0 = (48 - D) // 2
local function px(x, y, c) -- LOGO 像素 (x, y)，y 往下
  for i = 0, P - 1 do
    for j = 0, P - 1 do
      for k = 0, D - 1 do
        h.set(x0 + x * P + i + 1, Y0 + (11 - y) * P + j + 1, z0 + k + 1, c) -- 座標從 1 起算
      end
    end
  end
end
for y = 0, 10 do
  for x = 0, 10 do
    if m[y + 1]:sub(x + 1, x + 1) == "1" then
      px(x, y, math.min(x, y, 10 - x, 10 - y) == 0 and 1 or 2)
    end
  end
end
px(10, 10, 3) px(11, 11, 3) px(12, 11, 3)
h.setRotationSpeed(SPD, 0, 1, 0)
while true do computer.pullSignal(60) end
