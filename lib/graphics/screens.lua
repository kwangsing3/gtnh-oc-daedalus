--Extra screens: every GPU besides the main one, bound to a screen of its own, is a monitor screen that shows
--one panel (lib/graphics/panels.lua). Touching it opens a list to pick the panel, or to move the menu there
--(the two GPUs swap screens). The pick is saved per screen (settings/screenPanels) and kept after reboot.
--Module settings stay single: the menu (on the main GPU's screen) changes them, every screen reads the same.
--With one GPU nothing changes. A GPU without a free screen is ignored. Every screen draws in pcall: an error
--shows on that screen only. Panels draw into a GPU buffer per screen and only changed rows are copied to the
--screen (lib/graphics/frameBuffer.lua), and only when their data changed. The list always has the five fixed
--panels; panels without data are grey and open with a note (lib/graphics/panels.lua).
--  screens.init(feedFn)   feedFn(keys) -> {[key] = data} (menu.lua 的 monitorFeed：區網連線的 server.feed 或本機回報)
--  screens.tick()         from the menu's main loop; redraws every refreshSeconds
--  screens.count()        number of extra screens
local component = require("component")
local computer = require("computer")
local event = require("event")
local serialization = require("serialization")
local settings = require("core.settings")
local renderer = require("lib.graphics.renderer")
local gui = require("lib.graphics.gui")
local panels = require("lib.graphics.panels")
local frameBuffer = require("lib.graphics.frameBuffer")
local screenSize = require("lib.graphics.screenSize")

local screens = {}

local refreshSeconds = 2
local sizeCheckSeconds = 10 --每 10 秒比對螢幕拼法（getAspectRatio），變了就重設解析度、整頁重畫
local pickerSeconds = 20
local settingsName = "screenPanels"
local list = {}        --{gpu (proxy), screen, panel, picker, signature, lastDraw, error, fb（畫面緩衝，lib/graphics/frameBuffer.lua）}
local feedFn = nil
local saved = {}

local function save()
    local map = {}
    for _, s in ipairs(list) do map[s.screen] = s.panel end
    for screen, panel in pairs(saved) do
        if map[screen] == nil then map[screen] = panel end
    end
    saved = map
    settings.save(settingsName, map)
end

local function ownSet()
    local set = {}
    for _, s in ipairs(list) do set[s.screen] = true end
    return set
end

local function feed(keys)
    if feedFn == nil then return nil, "還沒有資料來源" end
    local ok, data = pcall(feedFn, keys)
    if not ok then return nil, tostring(data) end
    return data or {}
end

local function showError(s, message)
    if s.fb then s.fb:invalidate() end
    pcall(function()
        local width, height = s.gpu.getResolution()
        s.gpu.setBackground(0x000000)
        s.gpu.fill(1, 1, width, height, " ")
        s.gpu.setForeground(0xFF3333)
        s.gpu.set(2, 1, gui.truncate("這塊螢幕出錯：" .. tostring(message), width - 3))
        s.gpu.setForeground(0x808080)
        s.gpu.set(2, 3, "點一下螢幕可以換別的畫面。")
    end)
end

--Picker: one button row per panel, then 「把主選單移到這裡」 and 「取消」.
local function drawPicker(s)
    if s.fb then s.fb:invalidate() end
    local gpu = s.gpu
    local width, height = gpu.getResolution()
    gpu.setBackground(0x000000)
    gpu.fill(1, 1, width, height, " ")
    gpu.setForeground(gui.primaryColor())
    gpu.set(2, 1, "這塊螢幕要顯示什麼？")
    local data = feed({"index"}) or {}
    local entries = panels.list(data.index)
    --固定五個面板一律列出，沒資料的用灰字（使用者要求）
    local keys = {}
    for _, entry in ipairs(entries) do
        for _, key in ipairs(panels.keys(entry.id)) do table.insert(keys, key) end
    end
    local current = feed(keys) or {}
    for _, entry in ipairs(entries) do
        if not panels.hasData(entry.id, current) then
            entry.name, entry.empty = entry.name .. "（沒有資料）", true
        end
    end
    table.insert(entries, {id = "@menu", name = "把主選單移到這塊螢幕"})
    table.insert(entries, {id = "@cancel", name = "取消"})
    s.picker = {rows = {}, until_ = computer.uptime() + pickerSeconds}
    local columnWidth = 34
    local perColumn = math.max(1, math.floor((height - 2) / 2))
    for i, entry in ipairs(entries) do
        local column = math.floor((i - 1) / perColumn)
        local x = 2 + column * columnWidth
        local y = 3 + ((i - 1) % perColumn) * 2
        if x + columnWidth - 2 <= width then
            local label = gui.truncate(entry.name, columnWidth - 4)
            gpu.setBackground(gui.buttonBackground)
            gpu.fill(x, y, columnWidth - 2, 1, " ")
            gpu.setForeground(entry.id == s.panel and gui.accentColor() or (entry.empty and 0x808080 or 0xFFFFFF))
            gpu.set(x + 1, y, label)
            gpu.setBackground(0x000000)
            table.insert(s.picker.rows, {x = x, y = y, width = columnWidth - 2, id = entry.id})
        end
    end
end

local function drawPanel(s, force)
    if s.picker then return end
    local width, height = s.gpu.getResolution()
    local data, err = feed(panels.keys(s.panel))
    if data == nil then
        if s.error ~= err then s.error = err showError(s, err) end
        return
    end
    local okSig, signature = pcall(serialization.serialize, data)
    --key 不含右上的更新時間：key 沒變、只有時間走時，panels.render 只重畫那一格
    local key = width .. "x" .. height .. s.panel .. panels.signatureExtra(s.panel) .. (okSig and signature or tostring(computer.uptime()))
    signature = key .. "|" .. panels.clockTick(s.panel)
    if not force and signature == s.signature then return end
    --上一次不是畫好的面板（選單、錯誤畫面蓋過）就整頁畫，不只改數字
    if s.signature == nil or s.error ~= nil then force = true end
    s.signature, s.error = signature, nil
    --先畫進這塊螢幕自己的緩衝區，只把有變的列貼上螢幕（強制重畫時整頁貼）
    s.fb = s.fb or frameBuffer.new()
    if force then s.fb:invalidate() end
    local ok, message = pcall(panels.render, s.fb, s.gpu, width, height, s.panel, data, force, key)
    if not ok then s.signature = nil showError(s, message) end
end

--Moves the menu to screen s: the main GPU takes s's screen, s's GPU takes the menu's old screen.
local function moveMenu(s)
    local mainGpu = component.gpu
    local old = renderer.getPrimaryScreen()
    local target = s.screen
    local okBind = pcall(function()
        s.gpu.bind(old, false)
        mainGpu.bind(target, false)
    end)
    if not okBind then return showError(s, "換螢幕失敗") end
    s.screen = old
    renderer.setOwnScreens(ownSet())
    renderer.setPrimaryScreen(target)
    s.picker, s.signature = nil, nil
    pcall(screenSize.apply, s.gpu, s.screen)
    s.sizeSignature = nil
    save()
    --Redraw the menu (its objects) on the screen it now has.
    pcall(renderer.switchWindow, renderer.activeWindow())
    drawPanel(s, true)
end

local function onTouch(_, screen, x, y)
    for _, s in ipairs(list) do
        if s.screen == screen then
            local ok, message = pcall(function()
                if s.picker == nil then
                    drawPicker(s)
                    return
                end
                for _, row in ipairs(s.picker.rows) do
                    if y == row.y and x >= row.x and x < row.x + row.width then
                        s.picker = nil
                        if row.id == "@menu" then
                            moveMenu(s)
                        elseif row.id ~= "@cancel" then
                            s.panel = row.id
                            save()
                        end
                        s.signature = nil
                        drawPanel(s, true)
                        return
                    end
                end
            end)
            if not ok then showError(s, message) end
            return
        end
    end
end

function screens.init(fn)
    feedFn = fn
    local okSaved, map = pcall(settings.load, settingsName, {})
    saved = okSaved and type(map) == "table" and map or {}
    local main = component.gpu.address
    local used = {[renderer.getPrimaryScreen()] = true}
    local freeScreens = {}
    for address in component.list("screen") do
        if not used[address] then table.insert(freeScreens, address) end
    end
    table.sort(freeScreens)
    local gpus = {}
    for address in component.list("gpu") do
        if address ~= main then table.insert(gpus, address) end
    end
    table.sort(gpus)
    for _, address in ipairs(gpus) do
        local gpu = component.proxy(address)
        --Keep the screen the GPU is already bound to when it is free.
        local okScreen, current = pcall(gpu.getScreen)
        local screen = nil
        for i, free in ipairs(freeScreens) do
            if okScreen and free == current then screen = table.remove(freeScreens, i) break end
        end
        screen = screen or table.remove(freeScreens, 1)
        if screen == nil then break end
        local ok = pcall(function()
            gpu.bind(screen, false)
            screenSize.apply(gpu, screen) --解析度依這塊螢幕拼了幾格（lib/graphics/screenSize.lua）
        end)
        if ok then
            table.insert(list, {gpu = gpu, screen = screen, panel = saved[screen] or "hosts", lastDraw = -math.huge})
        end
    end
    renderer.setOwnScreens(ownSet())
    if #list > 0 then event.listen("touch", onTouch) end
    for _, s in ipairs(list) do drawPanel(s, true) end
end

function screens.setFeed(fn)
    feedFn = fn
end

function screens.count()
    return #list
end

function screens.tick()
    local now = computer.uptime()
    for _, s in ipairs(list) do
        if s.picker and now > s.picker.until_ then
            s.picker, s.signature = nil, nil
        end
        if now - (s.sizeCheckedAt or -math.huge) >= sizeCheckSeconds then
            s.sizeCheckedAt = now
            local okSig, signature = pcall(screenSize.signature, s.gpu, s.screen)
            if okSig and signature ~= s.sizeSignature then
                local first = s.sizeSignature == nil
                s.sizeSignature = signature
                local okApply, changed = pcall(screenSize.apply, s.gpu, s.screen)
                if okApply and changed and not first and s.picker == nil then
                    s.signature = nil
                    if s.fb then s.fb:invalidate() end
                    s.lastDraw = -math.huge
                end
            end
        end
        local okRefresh, wait = pcall(panels.refreshSeconds, s.panel)
        if now - s.lastDraw >= ((okRefresh and wait) or refreshSeconds) then
            s.lastDraw = now
            local ok, message = pcall(drawPanel, s, false)
            if not ok then showError(s, message) end
        end
    end
end

function screens.stop()
    event.ignore("touch", onTouch)
end

return screens
