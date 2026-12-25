--淨水廠設定畫面（本機、Main、平板共用）：內容由跑模組的那台產生（form.lua），這裡只畫列、收輸入、送請求（remote.lua）。
--  editor.open(onExit[, 主機[, 頁]])   onExit 省略時回主選單；主機省略 = 本機，本機沒跑就選第一台
--  editor.tick()                       主選單主迴圈呼叫：等遠端的回應
--  editor.isOpen()
--每一步都包 pcall，錯誤寫在底部；含 interrupted 的照樣往外丟。
local computer = require("computer")
local graphics = require("lib.graphics.graphics")
local renderer = require("lib.graphics.renderer")
local gui = require("lib.graphics.gui")
local remote = require("modules.tools.purification.remote")

local editor = {}

local windowName = "purificationEditor"
local white, gray = 0xFFFFFF, 0x7A7A7A
local colors = {r = 0xFF5A5A, y = 0xFFC940, g = gray, w = white}
local replySeconds = 5

local open, onExit, host = false, nil, nil
local view = nil          --目前的頁（form 的結果）
local picking = nil       --選項清單 {id, title, choices}
local pageNumber = 1
local waiting = nil       --{at, request}
local notice, noticeColor = nil, white
local confirm = nil       --要按兩次的動作 id
local objects = {}
local redraw

local function rethrow(message)
    if tostring(message):find("interrupted", 1, true) then error(message, 0) end
end

local function put(x, y, text, color)
    local gpu = graphics.context().gpu
    gpu.setForeground(color or white)
    gpu.set(x, y, text)
end

local function say(text, color) notice, noticeColor = text, color or white end

local function receive(result)
    waiting = nil
    if result.choices then
        picking, pageNumber = result, 1
    elseif result.rows then
        if view == nil or view.page ~= result.page then pageNumber = 1 end
        view, picking = result, nil
    end
    say(result.message, result.bad and colors.r or colors.w)
end

local function send(request)
    confirm = nil
    local ok, result, problem = pcall(remote.call, host, request)
    if not ok then
        rethrow(result)
        say("錯誤：" .. tostring(result), colors.r)
    elseif result then
        receive(result)
    elseif problem then
        say(problem, colors.r)
    else
        waiting = {at = computer.uptime(), request = request}
        say("等 " .. tostring(host) .. " 回應……", gray)
    end
    redraw()
end

local function button(x, y, text, fn, width, color, left)
    table.insert(objects, gui.smallButton(x, y, text, function()
        if waiting then return end
        local ok, message = pcall(fn)
        if not ok then
            rethrow(message)
            say("錯誤：" .. tostring(message), colors.r)
            redraw()
        end
    end, nil, width, color, left))
end

local function close()
    open = false
    objects, view, picking, waiting, confirm = {}, nil, nil, nil, nil
    renderer.switchWindow("main")
    renderer.clearWindow(windowName)
    local callback = onExit
    onExit = nil
    if callback then callback() end
end

local function askString(x, y, width, row)
    renderer.setFocus()
    local ok, value = pcall(gui.textInput, x, y, width, tostring(row.v or ""))
    renderer.leaveFocus()
    if not ok then error(value, 0) end
    return value
end

--一列右邊的按鈕
local function drawRow(row, y, valueX, valueWidth)
    local text = row.s
    if row.k == "text" then
        put(3, y, gui.truncate(row.l, graphics.context().width - 4), colors[row.c] or gray)
        return
    end
    put(3, y, gui.truncate(row.l, valueX - 4), white)
    local function set(value) send({op = "set", page = view.page, id = row.id, value = value}) end
    local color = row.c and colors[row.c] or nil
    if row.k == "toggle" then
        button(valueX, y, row.v and "開" or "關", function() set(not row.v) end, 8, row.v and gui.accentColor() or nil)
    elseif row.k == "number" then
        local width = math.min(16, valueWidth)
        button(valueX, y, tostring(row.v), function()
            local value = gui.numberInput(valueX, y, width - 1, tonumber(row.v) or 0, true, ",", row.min, row.max)
            if value ~= nil and value ~= row.v then set(value) else redraw() end
        end, width, nil, true)
        if text then put(valueX + width + 1, y, gui.truncate(text, math.max(1, valueWidth - width - 1)), gray) end
    elseif row.k == "string" then
        button(valueX, y, tostring(row.v), function()
            local value = askString(valueX, y, math.min(24, valueWidth) - 1, row)
            if value ~= row.v then set(value) else redraw() end
        end, math.min(24, valueWidth), nil, true)
    elseif row.k == "choice" then
        button(valueX, y, text or "選擇", function() send({op = "choices", page = view.page, id = row.id}) end, valueWidth, color, true)
    elseif row.k == "page" then
        button(valueX, y, (text and text ~= "") and (text .. " ›") or "設定 ›", function() send({op = "page", page = row.id}) end,
            math.min(24, valueWidth), color, true)
    elseif row.k == "action" then
        local sure = confirm == row.id
        button(valueX, y, sure and "再按一次確認" or text, function()
            if row.c == "r" and not sure then
                confirm = row.id
                redraw()
                return
            end
            set(true)
        end, math.min(16, valueWidth), color)
    end
end

local function drawAll()
    local context = graphics.context()
    local gpu, width, height = context.gpu, context.width, context.height
    renderer.removeObject(objects)
    objects = {}
    pcall(gpu.setActiveBuffer, 0)
    gpu.setBackground(0x000000)
    gpu.fill(1, 1, width, height, " ")
    local title = picking and picking.title or (view and view.title) or "淨水廠設定"
    put(3, 1, gui.truncate(title, width - 24), gui.primaryColor())
    if host then
        local name = gui.truncate("主機 " .. host, 20)
        put(width - gui.textWidth(name), 1, name, gray)
    end
    local list = picking and picking.choices or (view and view.rows) or {}
    local perPage = math.max(1, height - 5)
    local pages = math.max(1, math.ceil(#list / perPage))
    pageNumber = math.max(1, math.min(pages, pageNumber))
    local valueX = math.max(24, math.floor(width * 0.5))
    for i = 1, perPage do
        local entry = list[(pageNumber - 1) * perPage + i]
        if entry == nil then break end
        if picking then
            button(3, 2 + i, entry.l, function()
                send({op = "set", page = picking.page, id = picking.id, value = entry.v})
            end, width - 4, nil, true)
        else
            drawRow(entry, 2 + i, valueX, width - valueX - 1)
        end
    end
    if picking and #list == 0 then put(3, 3, "沒有可選的東西：先選好轉運器與來源面", gray) end
    if notice then put(3, height - 1, gui.truncate(notice, width - 4), noticeColor) end

    button(1, height, "‹ 返回", function()
        if picking then
            picking, pageNumber = nil, 1
            redraw()
        elseif view and view.page ~= "main" then
            send({op = "page", page = "main"})
        else
            close()
        end
    end, nil, gui.accentColor())
    button(11, height, "重新整理", function()
        picking = nil
        send({op = "page", page = view and view.page or "main"})
    end)
    if pages > 1 then
        button(23, height, "‹", function() pageNumber = pageNumber - 1 redraw() end)
        put(27, height, pageNumber .. "/" .. pages, gray)
        button(33, height, "›", function() pageNumber = pageNumber + 1 redraw() end)
    end
    gpu.setForeground(white)
    --只貼按鈕：直接寫在螢幕上的文字不經緩衝區
    renderer.update(objects)
end

function redraw()
    if not open then return end
    local ok, message = pcall(drawAll)
    if not ok then
        rethrow(message)
        pcall(graphics.context().gpu.setActiveBuffer, 0)
        put(2, 2, gui.truncate("淨水廠設定畫面錯誤：" .. tostring(message), graphics.context().width - 3), colors.r)
    end
end

function editor.open(exitCallback, target, page)
    onExit, host = exitCallback, target
    view, picking, waiting, confirm, notice, pageNumber = nil, nil, nil, nil, nil, 1
    open = true
    renderer.switchWindow(windowName)
    local problem = nil
    if host == nil then
        local hosts
        hosts, problem = remote.hosts()
        host = hosts[1]
    end
    if host == nil then
        say(problem, colors.r)
        redraw()
    else
        send({op = "page", page = page or "main"})
    end
end

function editor.isOpen() return open end

function editor.tick()
    if not open or waiting == nil or renderer.focused() then return end
    local result = remote.result()
    if result then
        receive(result)
        redraw()
    elseif computer.uptime() - waiting.at > replySeconds then
        waiting = nil
        say(tostring(host) .. " 沒有回應，按「重新整理」再試", colors.r)
        redraw()
    end
end

return editor
