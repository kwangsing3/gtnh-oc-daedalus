--「開始監控」的面板畫面：主選單那塊螢幕整頁畫一個 lib/graphics/panels.lua 的面板（主機狀態、機器、電力、
--自動補貨、礦物處理……），資料來自 feed。點畫面出現底部「返回選單」與「切換面板」，5 秒後收起。
--  panelMonitor.open(id, feedFn, onExit, onSwitch)   feedFn(keys) -> {[key] = data}
--  panelMonitor.tick()     主選單主迴圈呼叫；每 2 秒檢查，資料（與機器面板的頁碼）沒變不重畫
--  panelMonitor.isOpen()
--每次畫與取資料都包 pcall：錯誤只畫在畫面上，不打壞主流程。
--開啟時先畫外框與「讀取中」（使用者要求：按下就出畫面，資料之後再填），下一圈主迴圈才取資料畫面板。
local graphics = require("lib.graphics.graphics")
local renderer = require("lib.graphics.renderer")
local gui = require("lib.graphics.gui")
local panels = require("lib.graphics.panels")
local frameBuffer = require("lib.graphics.frameBuffer")
local screenSize = require("lib.graphics.screenSize")
local serialization = require("serialization")
local computer = require("computer")
local event = require("event")

local panelMonitor = {}

local windowName = "panelMonitor"
local refreshSeconds = 2
local barSeconds = 5
local sizeCheckSeconds = 10
--監控期間解析度依這塊螢幕拼了幾格（lib/graphics/screenSize.lua），返回選單時恢復主選單的解析度。
local restoreContext = nil --{gpu, width, height}
local sizeSignature, sizeCheckedAt = nil, -math.huge

local function primaryScreen()
    local ok, screen = pcall(renderer.getPrimaryScreen)
    return ok and screen or nil
end

--依螢幕拼法設定畫面大小（graphics 的 context；renderer.update 會照它設解析度）。回傳有沒有變。
local function fitContext()
    local context = graphics.context()
    local ok, w, h = pcall(screenSize.fit, context.gpu, primaryScreen())
    if not ok or w == nil then return false end
    if w == context.width and h == context.height then return false end
    graphics.setContext({gpu = context.gpu, width = w, height = h})
    pcall(context.gpu.setResolution, w, h)
    return true
end
local current = nil --{id, feed, onExit, onSwitch, signature, lastDraw}
local bar, barTimer = nil, nil
local clickArea = nil --整頁的低優先點擊區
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
    if current.signature == nil or current.signature:sub(1, 5) == "error" then force = true end
    current.signature = signature
    if force then fb:invalidate() end
    local id = current.id
    local ok, message = pcall(panels.render, fb, gpu, width, height, id, data or {}, force)
    if not ok then
        current.signature = nil
        drawError(gpu, width, height, message)
    end
end

--開啟時的暫時畫面：外框、面板名稱、讀取中（直接畫在螢幕，下一次一定整頁貼）
local function drawLoading(gpu, width, height, id)
    fb:invalidate()
    pcall(gpu.setActiveBuffer, 0)
    gpu.setBackground(0x000000)
    gpu.fill(1, 1, width, height, " ")
    gpu.setForeground(0x5A5A5A)
    gpu.set(1, 1, "┌" .. string.rep("─", math.max(0, width - 2)) .. "┐")
    for y = 2, height - 1 do
        gpu.set(1, y, "│")
        gpu.set(width, y, "│")
    end
    gpu.set(1, height, "└" .. string.rep("─", math.max(0, width - 2)) .. "┘")
    gpu.setForeground(0xFFFFFF)
    gpu.set(3, 1, " " .. gui.truncate(tostring(panels.name(id)), math.max(1, width - 6)) .. " ")
    gpu.setForeground(0x7A7A7A)
    gpu.set(3, 3, gui.truncate("讀取中……", math.max(1, width - 4)))
    gpu.setForeground(0xFFFFFF)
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
    clickArea = nil
    fb:free()
    if restoreContext then
        graphics.setContext(restoreContext)
        pcall(restoreContext.gpu.setResolution, restoreContext.width, restoreContext.height)
        restoreContext = nil
    end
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

--整個螢幕的低優先點擊區（見 renderer.setClickable），點了出現底部按鈕
local function buildWindow()
    if bar then
        for _, object in ipairs(bar) do pcall(renderer.removeObject, object) end
        bar = nil
    end
    if clickArea then pcall(renderer.removeObject, clickArea) clickArea = nil end
    renderer.switchWindow(windowName)
    local context = graphics.context()
    pcall(context.gpu.setActiveBuffer, 0)
    context.gpu.setBackground(0x000000)
    context.gpu.fill(1, 1, context.width, context.height, " ")
    clickArea = renderer.createObject(1, 1, 1, 1)
    renderer.setClickable(clickArea, showBar, nil, {1, 1}, {context.width + 1, context.height + 1}, true)
    renderer.update()
end

function panelMonitor.open(id, feedFn, onExit, onSwitch)
    local context = graphics.context()
    if restoreContext == nil then
        restoreContext = {gpu = context.gpu, width = context.width, height = context.height}
    end
    current = {id = id, feed = feedFn, onExit = onExit, onSwitch = onSwitch, signature = nil, lastDraw = computer.uptime()}
    pcall(fitContext)
    local okSig, signature = pcall(screenSize.signature, context.gpu, primaryScreen())
    sizeSignature, sizeCheckedAt = okSig and signature or nil, computer.uptime()
    buildWindow()
    local okLoading = pcall(drawLoading, context.gpu, graphics.context().width, graphics.context().height - 1, id)
    if not okLoading then pcall(draw, true) return end
    --下一次 tick 就取資料畫面板
    current.lastDraw = computer.uptime() - refreshSeconds
end

function panelMonitor.tick()
    if current == nil then return end
    local now = computer.uptime()
    --螢幕拼法變了（每 10 秒比對）：重設大小、整頁重畫
    if now - sizeCheckedAt >= sizeCheckSeconds then
        sizeCheckedAt = now
        local okSig, signature = pcall(screenSize.signature, graphics.context().gpu, primaryScreen())
        if okSig and signature ~= sizeSignature then
            sizeSignature = signature
            local okFit, changed = pcall(fitContext)
            if okFit and changed then
                if barTimer then event.cancel(barTimer) barTimer = nil end
                pcall(buildWindow)
                fb:invalidate()
                current.lastDraw = now
                pcall(draw, true)
                return
            end
        end
    end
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
