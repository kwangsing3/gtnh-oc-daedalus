-- holomulti.lua：多台全息投影機（第 2 階）拼成一個大畫面播放 .holo 動畫
-- 每台負責畫面的一塊（48x32），各自有 3 色，台數越多顏色越接近原片
--
-- 用法：
--   holomulti setup          幫每台投影機編號，並設定它負責第幾欄、第幾列
--   holomulti test           每台畫外框和編號，用來對齊位置
--   holomulti <檔案或網址> [fps] [tape]   播放；加 tape 會同時從頭放磁帶機的歌
--
-- 設定檔 /home/holomulti.cfg，每行一台：
--   <投影機地址> <欄> <列> [位移x 位移y 位移z]
--   欄、列從 1 開始，左上角是 1 1。位移可省略，用來對齊畫面（setTranslation）
local component = require("component")
local computer = require("computer")
local event = require("event")

local CFG = "/home/holomulti.cfg"
local arg1, arg2, arg3 = ...

-- 3x5 數字字型，用來在投影機上顯示編號
local FONT = {
  ["0"] = {"###", "#.#", "#.#", "#.#", "###"},
  ["1"] = {".#.", "##.", ".#.", ".#.", "###"},
  ["2"] = {"###", "..#", "###", "#..", "###"},
  ["3"] = {"###", "..#", "###", "..#", "###"},
  ["4"] = {"#.#", "#.#", "###", "..#", "..#"},
  ["5"] = {"###", "#..", "###", "..#", "###"},
  ["6"] = {"###", "#..", "###", "#.#", "###"},
  ["7"] = {"###", "..#", "..#", "..#", "..#"},
  ["8"] = {"###", "#.#", "###", "#.#", "###"},
  ["9"] = {"###", "#.#", "###", "..#", "###"},
}
-- 畫面平面設定（設定檔第一行 set <深度> <方向 x/z> <翻轉 0/1>）
-- 嵌牆排法：畫面在牆前 1 格 = 深度 40 或 8（看牆朝哪邊）
local SET = {depth = 40, axis = "x", flip = 0}
local function fillcol(h, a, y1, y2, v)
  if SET.flip == 1 then a = 49 - a end
  if SET.axis == "x" then h.fill(a, SET.depth, y1, y2, v) else h.fill(SET.depth, a, y1, y2, v) end
end
local function vox(h, a, y, v)
  if SET.flip == 1 then a = 49 - a end
  if SET.axis == "x" then h.set(a, y, SET.depth, v) else h.set(SET.depth, y, a, v) end
end

-- 在投影機上畫外框 + 數字
local function drawLabel(h, text)
  h.clear()
  h.setPaletteColor(1, 0x00FFFF)
  h.setPaletteColor(2, 0xFFFF00)
  for x = 1, 48 do vox(h, x, 1, 1); vox(h, x, 32, 1) end
  for y = 1, 32 do vox(h, 1, y, 1); vox(h, 48, y, 1) end
  local s = 4
  local startX = math.floor((48 - #text * 4 * s) / 2) + 1
  for n = 1, #text do
    local g = FONT[text:sub(n, n)]
    if g then
      for row = 1, 5 do
        for col = 1, 3 do
          if g[row]:sub(col, col) == "#" then
            for dx = 0, s - 1 do
              for dy = 0, s - 1 do
                local x = startX + (n - 1) * 4 * s + (col - 1) * s + dx
                local y = 26 - (row - 1) * s - dy
                vox(h, x, y, 2)
              end
            end
          end
        end
      end
    end
  end
end

-- setup 用：從投影機正上方往上畫一根亮黃色的柱子，一眼看出是哪一台
local function drawPillar(h)
  h.clear()
  h.setPaletteColor(1, 0xFFFF00)
  for y = 1, 32 do
    for x = 23, 26 do
      for z = 23, 26 do h.set(x, y, z, 1) end
    end
  end
end

local function listHolos()
  local list = {}
  for addr in component.list("hologram") do list[#list + 1] = addr end
  table.sort(list)
  return list
end

local function readCfg()
  local f = io.open(CFG, "r")
  if not f then return nil end
  local cfg = {}
  for line in f:lines() do
    local d, ax, fl = line:match("^set%s+(%d+)%s+([xz])%s+([01])")
    if d then SET.depth, SET.axis, SET.flip = tonumber(d), ax, tonumber(fl) end
    local a, c, r, tx, ty, tz = line:match("^(%S+)%s+(%d+)%s+(%d+)%s*(%S*)%s*(%S*)%s*(%S*)")
    if a then
      cfg[#cfg + 1] = {addr = a, col = tonumber(c), row = tonumber(r),
        tx = tonumber(tx), ty = tonumber(ty), tz = tonumber(tz)}
    end
  end
  f:close()
  return cfg
end

local function openHolos(cfg)
  local out = {}
  for _, e in ipairs(cfg) do
    local full = component.get(e.addr)
    if not full then
      print("找不到投影機 " .. e.addr .. "，請重新跑 holomulti setup")
      return nil
    end
    local h = component.proxy(full)
    if e.tx then h.setTranslation(e.tx, e.ty or 0, e.tz or 0) end
    out[#out + 1] = {h = h, col = e.col, row = e.row}
  end
  return out
end

---------------------------------------------------------------- setup
if arg1 == "setup" then
  local list = listHolos()
  if #list == 0 then print("找不到任何全息投影機") return end
  local old = readCfg()  -- 讀出舊的 set 行（畫面位置），沒有就用預設
  for _, addr in ipairs(list) do component.proxy(addr).clear() end
  print(("找到 %d 台，會一台一台從投影機往上亮一根黃柱子"):format(#list))
  print("輸入「欄 列」：欄＝橫的、左到右；列＝直的、上到下；左上角是 1 1")
  local lines = {("set %d %s %d"):format(SET.depth, SET.axis, SET.flip)}
  for i, addr in ipairs(list) do
    local h = component.proxy(addr)
    drawPillar(h)
    io.write(("第 %d/%d 台：亮柱子的那台在第幾欄 第幾列："):format(i, #list))
    local c, r = (io.read() or ""):match("(%d+)%s+(%d+)")
    h.clear()
    if not c then print("格式不對，設定中止") return end
    lines[#lines + 1] = addr:sub(1, 8) .. " " .. c .. " " .. r
  end
  local f = io.open(CFG, "w")
  f:write(table.concat(lines, "\n") .. "\n")
  f:close()
  print("已存到 " .. CFG .. "，接著用 holomulti test 對齊位置")
  return
end

---------------------------------------------------------------- test
if arg1 == "test" then
  local cfg = readCfg()
  if not cfg then print("還沒有設定檔，請先跑 holomulti setup") return end
  local hs = openHolos(cfg)
  if not hs then return end
  for _, e in ipairs(hs) do drawLabel(e.h, e.col .. e.row) end
  print("每台顯示「欄列」編號和外框，應拼成整齊的格子")
  print("畫面跑進牆裡：設定檔第一行深度 40 改 8；方向不對：x 改 z；左右顛倒：最後改 1")
  print("按 Enter 清除")
  io.read()
  for _, e in ipairs(hs) do e.h.clear() end
  return
end

---------------------------------------------------------------- play
local src, fps, withTape = arg1, tonumber(arg2) or 10, arg3
if not src then
  print("用法：holomulti setup | test | <檔案或網址> [fps] [tape]")
  return
end
local cfg = readCfg()
if not cfg then print("還沒有設定檔，請先跑 holomulti setup") return end
local hs = openHolos(cfg)
if not hs then return end

local data
if src:match("^https?://") then
  if not component.isAvailable("internet") then print("找不到網際網路卡") return end
  print("下載中…")
  local h = component.internet.request(src)
  repeat
    local ok, err = h.finishConnect()
    if ok == nil then print("連線失敗：" .. tostring(err)) return end
    if not ok then os.sleep(0.1) end
  until ok
  local parts = {}
  while true do
    local chunk = h.read(8192)
    if chunk == nil then break end
    if #chunk > 0 then parts[#parts + 1] = chunk else os.sleep(0.05) end
  end
  h.close()
  data = table.concat(parts)
else
  local f = io.open(src, "rb")
  if not f then print("讀不到檔案：" .. src) return end
  data = f:read("*a")
  f:close()
end

if data:sub(1, 2) ~= "H3" then print("這不是新版 .hol3 檔，請用 ricardo-3x3.hol3") return end
local COLS, ROWS, W, H, N = string.unpack("<BBBBH", data, 3)
local loopPos = string.unpack("<I4", data, #data - 3) + 1
for _, e in ipairs(hs) do
  if e.col < 1 or e.col > COLS or e.row < 1 or e.row > ROWS then
    print(("這個檔案是 %d 欄 x %d 列，設定裡有超出範圍的位置"):format(COLS, ROWS))
    return
  end
end
-- 依「列、欄」順序找到每塊對應的投影機（沒有接的那塊就略過）
local byTile = {}
for _, e in ipairs(hs) do e.h.clear(); byTile[(e.row - 1) * COLS + e.col] = e.h end
print(("載入 %d 格，%d 欄 x %d 列，%d fps，按 Ctrl+C 停止"):format(N - 1, COLS, ROWS, fps))

local tape = withTape == "tape" and component.isAvailable("tape_drive") and component.tape_drive
if tape then tape.stop(); tape.seek(-tape.getSize()); tape.play() end
local SONG = 1045499  -- 歌曲長度（bytes），播到這裡就倒帶重播

-- 檔案裡每格已經預先算好「每台要畫哪幾段」，這裡只照著呼叫，不做解碼
-- 調色盤只在換場景時才改（setPaletteColor 每次呼叫都要等一個 tick，是最慢的部分）
local pos, frame, interval = 9, 0, 1 / fps
while true do
  local t0 = computer.uptime()
  for tile = 1, COLS * ROWS do
    local h = byTile[tile]
    local flag = data:byte(pos); pos = pos + 1
    if flag == 1 then
      if h then
        for c = 0, 2 do
          local r, g, b = data:byte(pos + c * 3, pos + c * 3 + 2)
          h.setPaletteColor(c + 1, r * 65536 + g * 256 + b)
        end
      end
      pos = pos + 9
    end
    local n = string.unpack("<H", data, pos); pos = pos + 2
    if h then
      for k = 0, n - 1 do
        local col, y1, y2, v = data:byte(pos + k * 4, pos + k * 4 + 3)
        fillcol(h, col, y1, y2, v)
      end
    end
    pos = pos + n * 4
  end
  frame = frame + 1
  if frame >= N then frame = 1; pos = loopPos end
  if tape and (tape.getPosition() >= SONG or tape.getState() ~= "PLAYING") then
    tape.stop(); tape.seek(-tape.getSize()); tape.play()
  end
  local wait = interval - (computer.uptime() - t0)
  if event.pull(wait > 0 and wait or 0, "interrupted") then break end
end

for _, e in ipairs(hs) do e.h.clear() end
if tape then tape.stop() end
print("已停止")
