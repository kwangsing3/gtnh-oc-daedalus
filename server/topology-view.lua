--主機狀態畫面（主伺服器的監控畫面）：Main 與各子主機畫成樹，父子用子主機回報的上層主機名稱接起來。
--資料：Main 自己讀本機（主機名稱、runtime 的模組與錯誤、元件數量／上限）；子主機讀模組回報
--server._host（parent、errors、components，見 server/init.lua）與模組清單、最後收到的時間。
--狀態與顏色：正常綠；逾時（超過 timeoutSeconds 沒收到）黃；離線（超過 constants.sourceStaleTime）或有模組錯誤紅。
--節點邊框與元件長條用同一色；連到離線節點的線畫紅色加 ✕。
--版面：放得下時每台畫成 4 列的框（縮排表示層級，左側連線）；放不下或螢幕太窄時改成精簡樹
--（每台兩列：名稱，底下「元件 n/m」），多欄排列。
--畫面直接畫在螢幕（緩衝區 0），內容沒變就不重畫；所有讀取包 pcall，失敗只顯示在畫面上，不往外丟。
--  local view = require("server.topology-view")(namespace, {getReports, uplinkStatus, components})
--  view.monitor(onExit)  「開始監控」：唯讀，點畫面才出現「返回選單」
--  view.window()         模組畫面（主選單說明分頁的「開啟畫面」），左下角有「返回」
--  view.update()         server.update() 每次呼叫；畫面開著時每 refreshSeconds 秒重畫
local computer = require("computer")
local event = require("event")
local graphics = require("lib.graphics.graphics")
local renderer = require("lib.graphics.renderer")
local gui = require("lib.graphics.gui")
local hostname = require("lib.utils.hostname")
local constants = require("configuration.constants")

local refreshSeconds = 2
local timeoutSeconds = 45
local exitButtonSeconds = 10
local windowName = "topology"

local green, yellow, red, gray = 0x33DB40, 0xFFDB00, 0xFF3333, 0x808080
local barEmpty = 0x333333

local moduleNames = {
    server = "區網連線",
    hud = "HUD",
    ["modules.displays.machineDisplay"] = "機器顯示",
    ["modules.tools.OreProcessing"] = "礦物處理",
    ["modules.tools.autostocker"] = "自動補貨",
    ["modules.tools.powerControl"] = "電力控制",
    ["modules.displays.fluidSelector"] = "流體選擇",
    ["modules.infusion"] = "注魔"
}
local function moduleName(path)
    path = tostring(path)
    return moduleNames[path] or path:match("([^%.]+)$") or path
end

return function(namespace, deps)
    local view = {}
    local open = false       --"monitor" or "window" while shown
    local onExit = nil
    local lastDraw = -math.huge
    local lastSignature = nil
    local exitButton, exitTimer = nil, nil

    --Nodes: {name, parent, status, color, label, count, limit, modules = {names}, error, secondsAgo}
    local function localNode()
        local node = {name = hostname.get(), modules = {}, isMain = true}
        local okRuntime, runtime = pcall(require, "core.runtime")
        if okRuntime then
            local okList, list = pcall(runtime.list)
            if okList and type(list) == "table" then
                for _, id in ipairs(list) do table.insert(node.modules, moduleName(id)) end
            end
            local okErrors, errors = pcall(runtime.errors)
            if okErrors and type(errors) == "table" then node.errors = errors end
        end
        local okComponents, components = pcall(deps.components)
        if okComponents and type(components) == "table" then
            node.count, node.limit = components.count, components.limit
        end
        return node
    end

    local function remoteNode(entry)
        local node = {name = tostring(entry.name), modules = {}, secondsAgo = tonumber(entry.secondsAgo) or 0}
        for _, path in ipairs(type(entry.modules) == "table" and entry.modules or {}) do
            table.insert(node.modules, moduleName(path))
        end
        local data = type(entry.data) == "table" and entry.data or {}
        local server = type(data.server) == "table" and data.server or {}
        local host = type(server._host) == "table" and server._host or {}
        if type(host.parent) == "string" then node.parent = host.parent end
        if type(host.errors) == "table" then node.errors = host.errors end
        if type(host.components) == "table" then
            node.count, node.limit = tonumber(host.components.count), tonumber(host.components.limit)
        end
        return node
    end

    local function firstError(errors)
        if type(errors) ~= "table" then return nil end
        local keys = {}
        for path in pairs(errors) do table.insert(keys, path) end
        table.sort(keys)
        local path = keys[1]
        if path == nil then return nil end
        local entry = errors[path]
        local message = type(entry) == "table" and entry.message or entry
        return moduleName(path) .. "：" .. tostring(message):gsub("[\r\n]+", " ")
    end

    local function classify(node)
        node.error = firstError(node.errors)
        local function ago(seconds)
            seconds = math.floor(seconds or 0)
            if seconds >= 120 then return math.floor(seconds / 60) .. "分前" end
            return math.floor(seconds / 10) * 10 .. "秒前" --10 秒一格，畫面才不會每次都重畫
        end
        if not node.isMain and node.secondsAgo > constants.sourceStaleTime then
            node.color, node.label, node.offline = red, "離線 " .. ago(node.secondsAgo), true
        elseif node.error then
            node.color, node.label = red, "錯誤"
        elseif not node.isMain and node.secondsAgo > timeoutSeconds then
            node.color, node.label = yellow, "逾時 " .. ago(node.secondsAgo)
        else
            node.color, node.label = green, node.isMain and "Main" or (node.heartbeatOnly and "只收過心跳" or "正常")
        end
    end

    --Depth-first order {node, depth}, Main first; unknown or missing parents hang under Main.
    local function collect()
        local main = localNode()
        local nodes = {[main.name] = main}
        local list = {main}
        local okReports, reports = pcall(deps.getReports)
        if okReports and type(reports) == "table" then
            for _, entry in ipairs(reports) do
                if type(entry) == "table" and not entry.isLocal and entry.name ~= nil and nodes[tostring(entry.name)] == nil then
                    local node = remoteNode(entry)
                    nodes[node.name] = node
                    table.insert(list, node)
                end
            end
        end
        --Hosts that only send heartbeats (older versions) still show up.
        for name, source in pairs(namespace.sources or {}) do
            if nodes[name] == nil and type(source) == "table" then
                local node = {name = name, modules = {}, secondsAgo = computer.uptime() - (source.lastSeen or 0), heartbeatOnly = true}
                nodes[name] = node
                table.insert(list, node)
            end
        end
        local children = {}
        for _, node in ipairs(list) do
            classify(node)
            if not node.isMain then
                local parent = node.parent
                if parent == nil or nodes[parent] == nil or parent == node.name then parent = main.name end
                children[parent] = children[parent] or {}
                table.insert(children[parent], node)
            end
        end
        for _, group in pairs(children) do
            table.sort(group, function(a, b) return a.name < b.name end)
        end
        local ordered, seen = {}, {}
        local function visit(node, depth)
            if seen[node.name] then return end
            seen[node.name] = true
            table.insert(ordered, {node = node, depth = depth})
            for _, child in ipairs(children[node.name] or {}) do visit(child, depth + 1) end
        end
        visit(main, 0)
        --A parent loop leaves nodes unvisited: put them under Main.
        for _, node in ipairs(list) do
            if not seen[node.name] then visit(node, 1) end
        end
        return ordered
    end

    local function componentsText(node)
        if node.count == nil then return "元件 ?" end
        return "元件 " .. math.floor(node.count) .. "/" .. (node.limit and math.floor(node.limit) or "?")
    end

    local function bar(gpu, x, y, width, node)
        if width < 1 then return end
        local filled = 0
        if node.count and node.limit and node.limit > 0 then
            filled = math.max(0, math.min(width, math.floor(width * node.count / node.limit + 0.5)))
        end
        local color = node.color
        if node.count and node.limit and node.count > node.limit then color = red end
        gpu.setForeground(color)
        gpu.set(x, y, string.rep("█", filled))
        gpu.setForeground(barEmpty)
        gpu.set(x + filled, y, string.rep("█", width - filled))
    end

    local function put(gpu, x, y, text, color)
        gpu.setForeground(color or 0xFFFFFF)
        gpu.set(x, y, text)
    end

    --Full layout: a 4-row box per host, indented 6 per level, joined on the left.
    local function drawBoxes(gpu, ordered, width, top)
        local boxWidth = math.min(50, width - 2 - 6 * 4)
        local positions = {}
        local stack = {} --[depth] = position of the last node at that depth
        local joints = {} --["x,y"] = true where a connector turns right (a later sibling turns it into ├)
        for i, item in ipairs(ordered) do
            local node, depth = item.node, item.depth
            local x = 2 + depth * 6
            local y = top + (i - 1) * 5
            local w = math.max(24, math.min(boxWidth, width - x))
            positions[i] = {x = x, y = y}
            --Connector from the parent: down its left column, then right into the middle row.
            local parent = stack[depth - 1]
            if depth > 0 and parent then
                local cx = parent.x + 2
                local lineColor = node.offline and red or gray
                gpu.setForeground(lineColor)
                for row = parent.y + 4, y do gpu.set(cx, row, joints[cx .. "," .. row] and "├" or "│") end
                gpu.set(cx, y + 1, "╰")
                joints[cx .. "," .. (y + 1)] = true
                gpu.set(cx + 1, y + 1, string.rep("─", x - cx - 1))
                if node.offline then put(gpu, cx + math.floor((x - cx) / 2), y + 1, "✕", red) end
            end
            stack[depth] = positions[i]
            for d = depth + 1, depth + 32 do stack[d] = nil end
            --Box
            local title = " " .. gui.truncate(node.name, w - 14) .. " "
            local label = " " .. node.label .. " "
            local topLine = "╭─" .. title .. string.rep("─", math.max(0, w - 4 - gui.textWidth(title) - gui.textWidth(label))) .. label .. "─╮"
            put(gpu, x, y, topLine, node.color)
            put(gpu, x, y + 1, "│", node.color)
            put(gpu, x + w - 1, y + 1, "│", node.color)
            put(gpu, x, y + 2, "│", node.color)
            put(gpu, x + w - 1, y + 2, "│", node.color)
            put(gpu, x, y + 3, "╰" .. string.rep("─", w - 2) .. "╯", node.color)
            local count = componentsText(node)
            put(gpu, x + 2, y + 1, count, 0xFFFFFF)
            bar(gpu, x + 3 + gui.textWidth(count), y + 1, w - 5 - gui.textWidth(count), node)
            local line
            if node.error then
                line = "錯誤 " .. node.error
            elseif #node.modules > 0 then
                line = table.concat(node.modules, "、")
            else
                line = node.isMain and "沒有啟用模組" or "沒有模組資料"
            end
            put(gpu, x + 2, y + 2, gui.truncate(line, w - 4), node.error and red or gray)
        end
    end

    --Compact layout: two rows per host (name, then 元件 n/m), in columns.
    local function drawCompact(gpu, ordered, width, height, top)
        local columnWidth = 30
        local rows = math.max(2, height - top)
        local perColumn = math.max(1, math.floor(rows / 2))
        local columns = math.max(1, math.floor((width - 1) / columnWidth))
        for i, item in ipairs(ordered) do
            local column = math.floor((i - 1) / perColumn)
            if column >= columns then
                put(gpu, 2 + (columns - 1) * columnWidth, height - 1, "……還有 " .. (#ordered - i + 1) .. " 台", gray)
                break
            end
            local node, depth = item.node, item.depth
            local x = 2 + column * columnWidth
            local y = top + ((i - 1) % perColumn) * 2
            local indent = math.min(depth, 4) * 2
            local prefix = depth > 0 and (node.offline and "✕ " or "└ ") or "● "
            put(gpu, x + indent, y, prefix, node.offline and red or node.color)
            put(gpu, x + indent + 2, y, gui.truncate(node.name, columnWidth - indent - 8), node.color)
            put(gpu, x + indent + 2, y + 1, gui.truncate(componentsText(node) .. "  " .. node.label, columnWidth - indent - 3), node.color)
        end
    end

    local function signatureOf(ordered)
        local lines = {}
        for _, item in ipairs(ordered) do
            local n = item.node
            table.insert(lines, table.concat({item.depth, n.name, n.label, tostring(n.count), tostring(n.limit),
                table.concat(n.modules or {}, ","), tostring(n.error)}, "|"))
        end
        return table.concat(lines, "\n")
    end

    --Draws the whole view on gpu (buffer 0): rows 1 .. height - 1 (the last row is left for buttons).
    --ordered: collect()'s list, also what the main server sends to display hosts. note: text after the title.
    local function render(gpu, width, height, ordered, note)
        pcall(gpu.setActiveBuffer, 0)
        gpu.setBackground(0x000000)
        gpu.fill(1, 1, width, height - 1, " ")
        local counts = {ok = 0, warn = 0, bad = 0}
        for _, item in ipairs(ordered) do
            local color = item.node.color
            if color == green then counts.ok = counts.ok + 1 elseif color == yellow then counts.warn = counts.warn + 1 else counts.bad = counts.bad + 1 end
        end
        put(gpu, 2, 1, "主機狀態", gui.primaryColor())
        put(gpu, 12, 1, "共 " .. #ordered .. " 台", 0xFFFFFF)
        put(gpu, 22, 1, "正常 " .. counts.ok, green)
        put(gpu, 31, 1, "逾時 " .. counts.warn, yellow)
        put(gpu, 40, 1, "離線／錯誤 " .. counts.bad, red)
        if note then put(gpu, 56, 1, gui.truncate(note, math.max(1, width - 57)), gray) end
        local top = 3
        local full = width >= 60 and #ordered * 5 - 1 <= height - top - 1
        local okDraw, drawError
        if full then
            okDraw, drawError = pcall(drawBoxes, gpu, ordered, width, top)
        else
            okDraw, drawError = pcall(drawCompact, gpu, ordered, width, height, top)
        end
        if not okDraw then put(gpu, 2, height - 1, gui.truncate("畫面錯誤：" .. tostring(drawError), width - 3), red) end
        gpu.setForeground(0xFFFFFF)
    end

    local function draw(force)
        local context = graphics.context()
        local gpu = context.gpu
        local width, height = context.width, context.height
        local okCollect, ordered = pcall(deps.ordered or collect)
        local signature = width .. "x" .. height .. ":" .. (okCollect and signatureOf(ordered) or ("error" .. tostring(ordered)))
        if not force and signature == lastSignature then return end
        lastSignature = signature
        if not okCollect then
            pcall(gpu.setActiveBuffer, 0)
            gpu.fill(1, 1, width, height - 1, " ")
            put(gpu, 2, 2, gui.truncate("讀取主機狀態失敗：" .. tostring(ordered), width - 3), red)
            return
        end
        local okMain, isMain = pcall(function() return namespace.serverData.isMain == true end)
        local note = nil
        if not (okMain and isMain) then
            note = #ordered > 1 and "資料來自 Main" or "本機不是 Main：只看得到自己（還沒收到 Main 的資料）"
        end
        render(gpu, width, height, ordered, note)
    end

    --For other screens and display hosts (lib/graphics/panels.lua): the node list, its signature, drawing.
    view.collect = collect
    view.signature = signatureOf
    view.render = render

    local function close()
        if exitTimer then event.cancel(exitTimer) end
        exitTimer, exitButton = nil, nil
        open = false
        lastSignature = nil
        renderer.switchWindow("main")
        renderer.clearWindow(windowName)
        local callback = onExit
        onExit = nil
        if callback then callback() else renderer.update() end
    end

    local function hideExitButton()
        exitTimer = nil
        if open ~= "monitor" or exitButton == nil then return end
        renderer.removeObject(exitButton)
        exitButton = nil
        local context = graphics.context()
        context.gpu.setActiveBuffer(0)
        context.gpu.fill(1, context.height, context.width, 1, " ")
        renderer.update()
    end

    local function showExitButton()
        if open ~= "monitor" then return end
        if exitButton == nil then
            exitButton = gui.smallButton(1, graphics.context().height, "< < < 返回選單", close, {}, nil, gui.primaryColor())
            renderer.update()
        end
        if exitTimer ~= nil then event.cancel(exitTimer) end
        exitTimer = event.timer(exitButtonSeconds, hideExitButton, 1)
    end

    local function show(mode, callback)
        open = mode
        onExit = callback
        lastSignature = nil
        renderer.switchWindow(windowName)
        local context = graphics.context()
        if mode == "monitor" then
            --1x1 object whose click area is the whole screen, low priority (see renderer.setClickable).
            local clickArea = renderer.createObject(1, 1, 1, 1)
            renderer.setClickable(clickArea, showExitButton, nil, {1, 1}, {context.width + 1, context.height + 1}, true)
        else
            gui.smallButton(1, context.height, "< < < 返回", close, {}, nil, gui.primaryColor())
        end
        renderer.update()
        draw(true)
        lastDraw = computer.uptime()
    end

    function view.monitor(callback) show("monitor", callback) end
    function view.window() show("window", nil) end
    function view.isOpen() return open ~= false end

    function view.update()
        if not open then return end
        local now = computer.uptime()
        if now - lastDraw < refreshSeconds then return end
        lastDraw = now
        local ok = pcall(draw, false)
        if not ok then lastSignature = nil end
    end

    return view
end
