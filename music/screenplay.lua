-- screenplay.lua：在螢幕上播放 .scr 動畫（第 3 階顯卡＋第 3 階螢幕，160x50 格）
-- 每格用「▀」上下兩個像素，等於 160x100 畫面、240 色
-- 用法：screenplay <檔案或網址> [fps] [tape]
--   網址會先下載存到 /home（約 1 MB），之後可以直接用本機檔案播
--   加 tape 會同時從頭放磁帶機的歌並循環
-- 按 Ctrl+C 停止
local component = require("component")
local computer = require("computer")
local event = require("event")
local term = require("term")

local src, fps, withTape = ...
fps = tonumber(fps) or 10
if not src then print("用法：screenplay <檔案或網址> [fps] [tape]") return end
local gpu = component.gpu
if gpu.maxDepth() < 8 then print("需要第 3 階顯卡和第 3 階螢幕") return end

-- 網址：邊下載邊寫進 /home，不佔記憶體
local path = src
if src:match("^https?://") then
  if not component.isAvailable("internet") then print("找不到網際網路卡") return end
  path = "/home/" .. src:match("([^/]+)$")
  print("下載到 " .. path .. " …")
  local h = component.internet.request(src)
  repeat
    local ok, err = h.finishConnect()
    if ok == nil then print("連線失敗：" .. tostring(err)) return end
    if not ok then os.sleep(0.1) end
  until ok
  local out = io.open(path, "wb")
  local total = 0
  while true do
    local chunk = h.read(8192)
    if chunk == nil then break end
    if #chunk > 0 then out:write(chunk); total = total + #chunk else os.sleep(0.05) end
  end
  h.close(); out:close()
  print(("下載完成 %d bytes"):format(total))
end

local f = io.open(path, "rb")
if not f then print("讀不到檔案：" .. path) return end
local function u8() return f:read(1):byte() end
local function u16() local a, b = f:read(2):byte(1, 2) return a + b * 256 end
if f:read(2) ~= "S1" then print("這不是 .scr 檔") f:close() return end
local CW, CH, N = u8(), u8(), u16()
local b1, b2, b3, b4 = f:read(4):byte(1, 4)
local loopOffset = b1 + b2 * 256 + b3 * 65536 + b4 * 16777216
local firstOffset = f:seek()

-- 240 色調色盤（OC 固定色）
local R = {0x00, 0x33, 0x66, 0x99, 0xCC, 0xFF}
local G = {0x00, 0x24, 0x49, 0x6D, 0x92, 0xB6, 0xDB, 0xFF}
local B = {0x00, 0x40, 0x80, 0xC0, 0xFF}
local RGB = {}
for i = 0, 239 do
  RGB[i] = R[math.floor(i / 40) + 1] * 65536 + G[math.floor(i / 5) % 8 + 1] * 256 + B[i % 5 + 1]
end

local oldW, oldH = gpu.getResolution()
gpu.setResolution(CW, CH)
gpu.setBackground(0x000000); gpu.setForeground(0xFFFFFF)
gpu.fill(1, 1, CW, CH, " ")

local tape = withTape == "tape" and component.isAvailable("tape_drive") and component.tape_drive
local SONG = 1045499  -- 歌曲長度（bytes），播到這裡就倒帶重播
if tape then tape.stop(); tape.seek(-tape.getSize()); tape.play() end

local HALF = "▀"
local curFg, curBg = -1, -1
local frame, interval = 0, 1 / fps
local stop = false
while not stop do
  local t0 = computer.uptime()
  local n = u16()
  for _ = 1, n do
    local cl, ch = f:read(2):byte(1, 2)
    local cell = cl + ch * 256
    local len, fg, bg = f:read(3):byte(1, 3)
    if fg ~= curFg then gpu.setForeground(RGB[fg]); curFg = fg end
    if bg ~= curBg then gpu.setBackground(RGB[bg]); curBg = bg end
    gpu.set(cell % CW + 1, math.floor(cell / CW) + 1, HALF:rep(len))
  end
  frame = frame + 1
  if frame >= N then frame = 1; f:seek("set", loopOffset) end
  if tape and (tape.getPosition() >= SONG or tape.getState() ~= "PLAYING") then
    tape.stop(); tape.seek(-tape.getSize()); tape.play()
  end
  local wait = interval - (computer.uptime() - t0)
  if event.pull(wait > 0 and wait or 0, "interrupted") then stop = true end
end

f:close()
if tape then tape.stop() end
gpu.setBackground(0x000000); gpu.setForeground(0xFFFFFF)
gpu.setResolution(oldW, oldH)
term.clear()
print("已停止")
