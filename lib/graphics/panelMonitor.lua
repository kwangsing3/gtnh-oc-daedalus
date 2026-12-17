--「開始監控」的面板畫面：主選單那塊螢幕整頁畫一個 lib/graphics/panels.lua 的面板（主機狀態、機器、電力、
--自動補貨、礦物處理……），資料來自 feed。點畫面出現底部「返回選單」與「切換面板」，5 秒後收起。
--  panelMonitor.open(id, feedFn, onExit, onSwitch)   feedFn(keys) -> {[key] = data}
--  panelMonitor.tick()     主選單主迴圈呼叫；每 2 秒檢查，資料（與機器面板的頁碼）沒變不重畫
--  panelMonitor.isOpen()
--每次畫與取資料都包 pcall：錯誤只畫在畫面上，不打壞主流程。
local graphics = require("lib.graphics.graphics")
local renderer = require("lib.graphics.renderer")
local gui = require("lib.graphics.gui")
local panels = require("lib.graphics.panels")
local frameBuffer = require("lib.graphics.frameBuffer")
local serialization = require("serialization")
local computer = require("computer")
local event = require("event")

local panelMonitor = {}

local windowName = "panelMonitor"
local refreshSeconds = 2
local barSeconds = 5
local current = nil --{id, feed, onExit, onSwitch, signature, lastDraw}
local bar, barTimer = nil, nil
--畫面緩衝：先畫進緩衝區，只把有變的列貼上螢幕（lib/graphics/frameBuffer.lua）
local fb = frameBuffer.new()

local function drawError(gpu, width, height, message)
    fb:invalidate()
    pcall(gpu.setActiveBuffer, 0)
    gpu.setBackground(0x000000)
    gpu.fill(1, 1, width, height, " ")
    gpu.setForeground(0xFF5A5A)
    gpu.set(2, 2, gui.truncate("監控畫面錯誤：" .. tostring(message), width - 3))
    gpu.setForeground(0x7A7A7A)
    gpu.set(2, 4, gui.truncate("點畫面可返回選單或切換面板", width - 3))
    gpu.setForeground(0xFFFFFF)
end

local function draw(force)
    if current == nil then return end
    local context = graphics.context()
    local gpu, width, height = context.gpu, context.width, context.height - 1
    local okFeed, data = pcall(current.feed, panels.keys(current.id))
    if not okFeed then
        local signature = "error" .. tostring(data)
        if force or signature ~= current.signature then
            current.signature = signature
            drawError(gpu, width, height, data)
        end
        return
    end
    local okSig, text = pcall(serialization.serialize, data)
    local signature = width .. "x" .. height .. current.id .. panels.signatureExtra(current.id) ..
        (okSig and text or tostring(computer.uptime()))
    if not force and signature == current.signature then return end
    current.signature = signature
    if force then fb:invalidate() end
    local id = current.id
    local ok, message = pcall(fb.draw, fb, gpu, width, height, function(g)
        panels.draw(g, width, height, id, data or {})
    end)
    if not ok then
        current.signature = nil
        drawError(gpu, width, height, message)
    end
end

local function hideBar()
    barTimer = nil
    if bar == nil or current == nil then return end
    for _, object in ipairs(bar) do renderer.removeObject(object) end
    bar = nil
    local context = graphics.context()
    pcall(context.gpu.setActiveBuffer, 0)
    context.gpu.setBackground(0x000000)
    context.gpu.fill(1, context.height, context.width, 1, " ")
    renderer.update()
end

local function close(callback)
    if barTimer then event.cancel(barTimer) end
    barTimer, bar = nil, nil
    current = nil
    fb:free()
    renderer.switchWindow("main")
    renderer.clearWindow(windowName)
    if callback then callback() end
end

local function showBar()
    if current == nil then return end
    if bar == nil then
        local height = graphics.context().height
        local onExit, onSwitch = current.onExit, current.onSwitch
        bar = {gui.smallButton(1, height, "< < < 返回選單", function() close(onExit) end, {}, nil, gui.primaryColor())}
        if onSwitch then
            table.insert(bar, gui.smallButton(20, height, "切換面板", function() close(onSwitch) end, {}, nil, gui.primaryColor()))
        end
        renderer.update()
    end
    if barTimer ~= nil then event.cancel(barTimer) end
    barTimer = event.timer(barSeconds, hideBar, 1)
end

function panelMonitor.open(id, feedFn, onExit, onSwitch)
    current = {id = id, feed = feedFn, onExit = onExit, onSwitch = onSwitch, signature = nil, lastDraw = computer.uptime()}
    renderer.switchWindow(windowName)
    local context = graphics.context()
    --整個螢幕的低優先點擊區（見 renderer.setClickable），點了出現底部按鈕
    local clickArea = renderer.createObject(1, 1, 1, 1)
    renderer.setClickable(clickArea, showBar, nil, {1, 1}, {context.width + 1, context.height + 1}, true)
    renderer.update()
    draw(true)
end

function panelMonitor.tick()
    if current == nil then return end
    local now = computer.uptime()
    if now - current.lastDraw < refreshSeconds then return end
    current.lastDraw = now
    local ok, message = pcall(draw, false)
    if not ok then
        if tostring(message):find("interrupted") then error(message, 0) end
        local context = graphics.context()
        pcall(drawError, context.gpu, context.width, context.height - 1, message)
    end
end

function panelMonitor.isOpen()
    return current ~= nil
end

return panelMonitor
