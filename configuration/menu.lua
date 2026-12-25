local settings = require("core.settings")
local gui = require("lib.graphics.gui")
local graphics = require("lib.graphics.graphics")
local renderer = require("lib.graphics.renderer")
local serialization = require("serialization")
local colors = require("lib.graphics.colors")
local descriptions = require("configuration.descriptions")
local hostname = require("lib.utils.hostname")
local report = require("lib.utils.report")
local logo = require("lib.graphics.logo")
local event = require("event")
local runtime = require("core.runtime")
local flags = require("core.flags")
local sharedState = require("core.state")

local component = require("component")
local computer = require("computer")

--Main menu layout (rows are screen rows, W x H is the configured resolution):
--  row 1        status bar: DAEDALUS, host name, installed tag, uplink, running/paused; 開始監控 on the right
--  row 2        divider
--  rows 3..H-2  left: module list grouped by category (lamp = enable/disable, name = details)
--               right: detail panel with tabs 說明／設定 (+ 回報來源 on the main server)
--  row H-1      divider (developer mode prints GPU memory here)
--  row H        bottom bar: small buttons, memory use on the right
local listWidth = 26
local listStatusWidth = 8 --status button of a list row: up to 3 Chinese characters plus padding
local statusRefreshSeconds = 1
local sourcesRefreshSeconds = 5
local errorShownSeconds = 30 --A module stays "錯誤" this long after its last failed update

local configurationData = {}

--Module catalog by category. taskboard and microcontrollers/ are not listed on purpose.
local groups = {
    {name = "核心", modules = {
        {name = "區網連線", module = "server", desc = descriptions.server} --模組代號仍是 server，舊存檔照用
    }},
    {name = "監控", modules = {
        {name = "機器顯示", module = "modules.displays.machineDisplay", desc = descriptions.machineDisplay},
        {name = "礦物處理", module = "modules.tools.OreProcessing", desc = descriptions.OreProcessing},
        {name = "淨水廠", module = "modules.tools.purification", desc = descriptions.purification}
    }},
    {name = "自動化", modules = {
        {name = "自動補貨", module = "modules.tools.autostocker", desc = descriptions.autostocker},
        {name = "電力控制", module = "modules.tools.powerControl", desc = descriptions.powerControl}
    }},
    {name = "顯示", modules = {
        {name = "HUD", module = "hud", desc = descriptions.hud},
        {name = "流體選擇", module = "modules.displays.fluidSelector", desc = descriptions.fluidDisplay}
    }},
    {name = "規劃中", modules = {
        {name = "巡檢", module = "planned.inspection", desc = descriptions.inspection, planned = true},
        --注魔目前用 ME 直接接紅石鐘控制，不需要 OC：程式碼留在 modules/infusion/，列在這裡但不能啟用、不載入。
        --舊存檔裡啟用過的注魔在載入時略過（activate 對 planned 直接返回），下次存檔就不再列入。
        {name = "注魔", module = "modules.infusion", desc = descriptions.infusion, planned = true}
    }}
}

--已併入別的模組的舊模組：[舊模組] = 併入的模組。舊存檔裡啟用過的載入時略過，下次存檔就不再列入。
local mergedModules = {
    ["modules.tools.craftTiming"] = {into = "modules.tools.autostocker", name = "合成計時"}
}

local function catalogEntry(module)
    for _, group in ipairs(groups) do
        for _, entry in ipairs(group.modules) do
            if entry.module == module then return entry end
        end
    end
    return nil
end

--Enabled modules live in core/runtime.lua (loading, scheduling, errors); a record is
--{id, module, name, desc, func (the module table), error, errorAt}.
local findProcess = runtime.get

--Enabled modules, sent to the main server with every heartbeat (see lib/utils/report.lua).
local function updateEnabledModules()
    report.setEnabledModules(runtime.list())
end

local running = false
local monitoring = false
local interrupted = false

local function save()
    hostname.set(configurationData.hostname)
    report.setPreferredParent(configurationData.uplinkParent)
    sharedState.set("componentBus", tonumber(configurationData.componentBus) or 0)
    configurationData.modules = {}
    configurationData.processes = {}
    for _, group in ipairs(groups) do
        for _, entry in ipairs(group.modules) do
            if not entry.planned and findProcess(entry.module) == nil then
                table.insert(configurationData.modules, {name = entry.name, module = entry.module, desc = entry.desc})
            end
        end
    end
    for _, id in ipairs(runtime.list()) do
        local record = runtime.get(id)
        table.insert(configurationData.processes, {name = record.name, module = record.module, desc = record.desc})
    end
    settings.save("enabledModules", configurationData)
end

--A module's own status (getStatus, e.g. autostocker "待命"): short text, explanation and color (optional), or nil.
local function moduleStatusText(process)
    if process == nil or process.func == nil or process.func.getStatus == nil then return nil end
    local ok, text, detail, color = pcall(process.func.getStatus)
    if ok and type(text) == "string" then return text, detail, (type(color) == "number" and color or nil) end
    return nil
end

--Status shown in the list and on the 說明 tab: text, color.
local function moduleStatus(entry)
    if entry.planned then return "規劃中", gui.borderColor() end
    local process = findProcess(entry.module)
    if runtime.loadError(entry.module) then return "錯誤", colors.red end
    if process == nil then return "停用", gui.borderColor() end
    if process.errorAt and computer.uptime() - process.errorAt < errorShownSeconds then return "錯誤", colors.red end
    --區網連線暫停時也照樣連線（networkUpdate），所以暫停時也顯示它的連線狀態。
    if running or entry.module == "server" then
        local text, _, color = moduleStatusText(process)
        if text then return text, color or gui.accentColor() end
        if running then return "執行中", gui.primaryColor() end
    end
    return "暫停", gui.accentColor()
end

--Drawing helpers: rows are 1-based rows of the buffer (graphics.text works in half rows).
local function bufferText(x, row, text, color)
    graphics.text(x, 2 * row - 1, text, color)
end

local function clearBuffer(page)
    local gpu = graphics.context().gpu
    gpu.setActiveBuffer(page)
    local width, height = gpu.getBufferSize(page)
    gpu.fill(1, 1, width, height, " ")
end

local function pad(text, width)
    text = gui.truncate(text, width)
    return text .. string.rep(" ", width - gui.textWidth(text))
end

--Pages of the whole menu, rebuilt by buildMenu().
local rows = {}          --{entry, lamp, label, signature}
local statusPage = nil
local statusSignature = nil
local runButton = nil
local memoryPage = nil
local memorySignature = nil

local detail = {
    entry = nil,         --catalog entry, or the settings pseudo entry
    tab = "info",        --"info", "config" or "sources"
    pages = {},          --frame, tabs, content and the pages a module's configure() returned
    scroll = 0,          --settings tab: rows scrolled down
    maxScroll = 0,       --settings tab: measured on the unscrolled page
    content = nil,
    signature = nil,
    notice = nil,        --one-off hint on the 說明 tab, e.g. why 開始監控 did nothing
    sourcesDrawnAt = 0
}

local menu = {}
local settingsEntry = {name = "Daedalus 設定", settings = true}

local selectModule = nil --defined below (used by the list rows)
local buildSettingsContent, scrollSettings = nil, nil --settings tab with scrolling, defined above selectModule
local refreshMenu = nil
local rebuildMenu = nil --buildMenu（定義在後面）：整頁重建主選單

--Shows text on entry's 說明 tab until another module is opened.
local function showNotice(entry, text)
    detail.notice = text
    detail.noticeFor = entry
    selectModule(entry, "info")
end

--------------------------------------------------------------------------------------------------
--Enable / disable
--------------------------------------------------------------------------------------------------

local function activate(entry, skipRendering)
    if entry.planned then return end
    if runtime.enable(entry.module, {name = entry.name, desc = entry.desc}) then updateEnabledModules() end
    if not skipRendering then refreshMenu(true) end
end

local function deactivate(entry)
    runtime.disable(entry.module)
    updateEnabledModules()
    refreshMenu(true)
end

local function toggle(entry)
    if entry.planned then
        showNotice(entry, "「" .. entry.name .. "」還在規劃中，目前不能啟用。")
    elseif findProcess(entry.module) ~= nil then
        deactivate(entry)
    else
        activate(entry)
    end
end

--------------------------------------------------------------------------------------------------
--Status bar
--------------------------------------------------------------------------------------------------

local availableTag = nil

--Version ids, compared with the installed one: a tag ("v1.95", "dev-1.96") or a master build
--("master-1.95@abc1234": nidas_version of that commit, then the commit; CI-dev overwrites auto-release-master
--on every push to master). Numbers first; on equal numbers a master build is newer than a tag, two master
--builds with different commits count the first as newer, and a normal tag is newer than a dev- tag.
local function idNumbers(id)
    local text = id:sub(1, 7) == "master-" and (id:match("^master%-([%d%.]+)") or "") or id
    local list = {}
    for number in text:gmatch("%d+") do table.insert(list, tonumber(number)) end
    return list
end
local function newerId(a, b)
    local pa, pb = idNumbers(a), idNumbers(b)
    for i = 1, math.max(#pa, #pb) do
        local x, y = pa[i] or 0, pb[i] or 0
        if x ~= y then return x > y end
    end
    local ma, mb = a:sub(1, 7) == "master-", b:sub(1, 7) == "master-"
    if ma or mb then
        if ma and mb then return a ~= b end
        return ma
    end
    return b:sub(1, 4) == "dev-" and a:sub(1, 4) ~= "dev-"
end

--Tag of this installation: written by setup.lua; older installs fall back to "v" .. nidas_version.
--The record can be stale: v1.66's setup.lua does not write it, so updating from v1.66 keeps an older
--record (for example "v1.66" written by a newer setup.lua earlier). nidas_version.lua comes with every
--package, so when its number is higher than the record's, it wins. dev- packages keep the last release's
--nidas_version (lower than their tag), so a dev- record stays; a master build's record has its own version.
local function installedTag()
    local fromVersion = "v" .. tostring(require("nidas_version"))
    local tag = (settings.loadText("installedTag") or ""):match("^[^\r\n]*")
    if tag == nil or tag == "" then return fromVersion end
    local a, b = idNumbers(fromVersion), idNumbers(tag)
    for i = 1, math.max(#a, #b) do
        local x, y = a[i] or 0, b[i] or 0
        if x ~= y then
            if x > y then return fromVersion end
            return tag
        end
    end
    return tag
end

--Update check and install use the same lookup, in setup.lua ("setup query [dev]"), so the version found
--is the version installed. Developer mode (configurationData.debug) only looks at the newest master build
--(auto-release-master); otherwise only the newest normal tag (the latest release) counts.
local function updateAvailable()
    availableTag = nil
    local script = loadfile("/home/NIDAS/setup.lua") or loadfile("/home/setup.lua")
    if script == nil then return false end
    local ok, tag = pcall(script, "query", configurationData.debug and "dev" or nil)
    if not ok or type(tag) ~= "string" then return false end
    local current = installedTag()
    if tag == current then return false end
    if newerId(tag, current) then
        availableTag = tag
        return true
    end
    return false
end

local function installUpdate()
    require("shell").execute("cd /home")
    if availableTag ~= nil then
        require("shell").execute("setup " .. availableTag)
    else
        require("shell").execute("setup" .. (configurationData.debug and " dev" or ""))
    end
end

--How this computer reaches the main server: text, color.
local function uplinkText()
    local server = findProcess("server")
    if server == nil or type(server.func) ~= "table" then return "上層：未啟用區網連線", gui.borderColor() end
    if server.func.isMain and server.func.isMain() then return "本機是 Main", gui.primaryColor() end
    if not server.func.getUplinkStatus then return "上層：未知", gui.borderColor() end
    local status = server.func.getUplinkStatus()
    if status.mode == "direct" then
        return "直連 Main", gui.primaryColor()
    elseif status.mode == "relay" then
        return "經 " .. tostring(status.parent) .. "（" .. tostring(status.depth) .. " 跳）", gui.primaryColor()
    end
    return "斷線（尋找上層中）", colors.red
end

local function drawStatusBar(force)
    if statusPage == nil then return false end
    local uplink, uplinkColor = uplinkText()
    local segments = {
        {hostname.get(), 0xFFFFFF},
        {installedTag(), gui.accentColor()},
        {uplink, uplinkColor},
        running and {#runtime.list() == 0 and "● 執行中（沒有啟用的模組）" or "● 執行中", gui.primaryColor()}
            or {"‖ 暫停", gui.accentColor()}
    }
    local signature = ""
    for _, segment in ipairs(segments) do signature = signature .. segment[1] .. "|" .. segment[2] .. ";" end
    if not force and signature == statusSignature then return false end
    statusSignature = signature
    clearBuffer(statusPage)
    local width = graphics.context().gpu.getBufferSize(statusPage)
    local x = 2
    for i, segment in ipairs(segments) do
        if i > 1 then
            if x + 3 > width then break end
            bufferText(x, 1, " │ ", gui.borderColor())
            x = x + 3
        end
        local text = gui.truncate(segment[1], width - x)
        bufferText(x, 1, text, segment[2])
        x = x + gui.textWidth(text)
        if x >= width then break end
    end
    graphics.context().gpu.setActiveBuffer(0)
    return true
end

--The only solid button on the menu. Filled with the accent color, which needs a background color;
--the rest of the graphics library draws on black only (see lib/graphics/graphics.lua).
local function solidButton(x, y, label, onClick)
    local gpu = graphics.context().gpu
    local width = gui.textWidth(label) + 4
    local page = renderer.createObject(x, y, width, 1, true)
    gpu.setActiveBuffer(page)
    local background = gpu.getBackground()
    gpu.setBackground(gui.accentColor())
    gpu.setForeground(0x000000)
    gpu.fill(1, 1, width, 1, " ")
    gpu.set(3, 1, label)
    gpu.setBackground(background)
    gpu.setActiveBuffer(0)
    renderer.setClickable(page, onClick, nil, {x, y}, {x + width, y + 1})
    return page, width
end

--------------------------------------------------------------------------------------------------
--Logo (bottom-right corner) and the breathing wing
--------------------------------------------------------------------------------------------------

--The wing's 3 cells are redrawn every breathSeconds by an event.timer, foreground color only; nothing
--else is redrawn. The timer runs only while the menu is in front: entering the monitor, opening a module
--screen, 命令列, 重新開機 and 全域設定's 儲存設定 stop it, and refreshMenu() (once a second, menu in
--front only) starts it again. As a fallback the timer stops itself when the menu is not in front or the
--main loop has not run for 3 seconds (program stopped by an error).
local breathSeconds = 0.25
--Corner layout (see buildCornerLogo): the project name in big pixel letters with the credit under it on
--the left, then the maze.
local cornerTextWidth = logo.lettersWidth
local cornerWidth = cornerTextWidth + 2 + logo.mazeWidth
local logoPage = nil          --corner logo object, nil when it does not fit
local logoX, logoY = nil, nil --screen cell of the maze's top-left cell
local breathTimer = nil
local breathFrame = 0
local breathColors = nil
local lastLoopAt = 0          --set by every round of the main loop
local lastNetworkTick = 0     --paused: last networkUpdate of 區網連線

--One 1.5 s period at 0.25 s per step: magenta to dark magenta and back. GPUs below 8-bit color
--(tier 1 and 2) cannot show the shades, so they get a bright half and a dark half.
local function breathPattern()
    if graphics.context().gpu.getDepth() >= 8 then
        return {0xFF00FF, 0xC000C0, 0x900090, 0x660066, 0x900090, 0xC000C0}
    end
    return {0xFF00FF, 0xFF00FF, 0xFF00FF, 0x660066, 0x660066, 0x660066}
end

local function stopBreathing()
    if breathTimer ~= nil then event.cancel(breathTimer) end
    breathTimer = nil
end

local function breathe()
    if logoPage == nil or monitoring or interrupted or renderer.activeWindow() ~= "main"
        or computer.uptime() - lastLoopAt > 3 then
        stopBreathing()
        return
    end
    if renderer.focused() then return end --a pop-up menu may be covering the logo
    breathFrame = breathFrame % #breathColors + 1
    local color = breathColors[breathFrame]
    local gpu = graphics.context().gpu
    local previous = gpu.getActiveBuffer()
    --The logo's own buffer too, so a full redraw shows the current shade
    gpu.setActiveBuffer(logoPage)
    logo.drawWing(gpu, cornerTextWidth + 3, 1, color)
    gpu.setActiveBuffer(0)
    logo.drawWing(gpu, logoX, logoY, color)
    gpu.setActiveBuffer(previous)
end

local function startBreathing()
    if breathTimer ~= nil or logoPage == nil then return end
    breathColors = breathPattern()
    breathTimer = event.timer(breathSeconds, breathe, math.huge)
end

--------------------------------------------------------------------------------------------------
--Monitor (開始監控)
--------------------------------------------------------------------------------------------------

--Until the monitor wall exists, the monitor is the machine display's screen in read-only mode.
--The screen the button was pressed on shows it; the other screens keep the menu as it was
--(multicasting is paused while monitoring).
local monitorRestore = nil
local buildRunButton = nil --defined with the bottom bar

local function stopMonitor()
    monitoring = false
    if monitorRestore then
        renderer.setPrimaryScreen(monitorRestore.primary)
        renderer.setMulticasting(monitorRestore.multicasting)
        monitorRestore = nil
    end
    --監控期間換過解析度、整頁畫過面板：回到主選單整頁重建（使用者回報：只刷新的話框線、格子不會重畫）
    if rebuildMenu and renderer.activeWindow() == "main" then
        local ok = pcall(rebuildMenu)
        if ok then return end
    end
    refreshMenu(true)
end

--「開始監控」：依啟用的模組列出可選的監控面板（lib/graphics/panels.lua），選了就整頁畫在這塊螢幕
--（lib/graphics/panelMonitor.lua）；點畫面出現「返回選單」與「切換面板」。各模組自己的「開啟畫面」不變。
--有區網連線時資料用 server.feed（Main 另外列出其他主機的自動補貨與礦物處理）；沒有時只列本機的
--自動補貨／礦物處理（用本機回報），以及機器顯示、電力控制自己的監控畫面。選擇與每個面板都包 pcall。
local panelMonitor = require("lib.graphics.panelMonitor")
local panels = require("lib.graphics.panels")

local function serverModule()
    local record = findProcess("server")
    if record and type(record.func) == "table" and record.func.feed then return record.func end
    return nil
end

--面板資料：有區網連線用它的 feed（本機有的用本機、其他只從 Main 拿），否則只有本機回報
local function monitorFeed(keys)
    local server = serverModule()
    if server then return server.feed(keys) end
    local result, own, snapshot = {}, hostname.get(), report.snapshot() or {}
    for _, key in ipairs(keys) do
        local host, module = tostring(key):match("^report|(.-)|(.+)$")
        local wanted = tostring(key):match("^module|(.+)$")
        if host == own and snapshot[module] ~= nil then result[key] = snapshot[module] end
        if wanted and snapshot[wanted] ~= nil then result[key] = {host = own, data = snapshot[wanted]} end
    end
    return result
end

--可選的面板：{displayName, value = {id 或 legacy 模組}, color}。使用者要求：固定五個一律列出（不看本機啟用了什麼），
--沒資料的用灰字；Main 另列其他主機各自的自動補貨／礦物處理。沒有區網連線時，機器顯示與電力控制有啟用的
--改用它們自己的監控畫面（本機資料）。
--只看「已經有的」資料（選單灰字用）：子主機不經 server.feed，否則每次都會向 Main 要全部面板的資料
local function peekFeed(keys)
    local server = serverModule()
    if server and server.isMain and not server.isMain() and server.downlink and server.downlink.get then
        local result = {}
        local okLocal, own = pcall(function()
            local list, me, snapshot = {}, hostname.get(), report.snapshot() or {}
            for _, key in ipairs(keys) do
                local wanted = tostring(key):match("^module|(.+)$")
                if wanted and snapshot[wanted] ~= nil then list[key] = {host = me, data = snapshot[wanted]} end
            end
            return list
        end)
        for _, key in ipairs(keys) do
            local remote = server.downlink.get(key)
            if remote ~= nil then result[key] = remote end
            if okLocal and own[key] ~= nil then result[key] = own[key] end
        end
        return result
    end
    return monitorFeed(keys)
end

local function buildChoices()
    local server = serverModule()
    local index = nil
    if server then
        local okIndex, data = pcall(server.feed, {"index"})
        index = okIndex and type(data) == "table" and data.index or nil
    end
    local entries = panels.list(index)
    local keys = {}
    for _, entry in ipairs(entries) do
        for _, key in ipairs(panels.keys(entry.id)) do table.insert(keys, key) end
    end
    local okData, data = pcall(peekFeed, keys)
    data = okData and type(data) == "table" and data or {}
    local legacy = {}
    if not server then
        local machine = findProcess("modules.displays.machineDisplay")
        if machine and type(machine.func) == "table" and machine.func.monitorView then legacy.machines = "modules.displays.machineDisplay" end
        local power = findProcess("modules.tools.powerControl")
        if power and type(power.func) == "table" and power.func.monitorView then legacy.power = "modules.tools.powerControl" end
    end
    local choices = {}
    for _, entry in ipairs(entries) do
        if legacy[entry.id] then
            table.insert(choices, {displayName = entry.name, value = {legacy = legacy[entry.id]}})
        else
            local has = panels.hasData(entry.id, data)
            table.insert(choices, {displayName = entry.name .. (has and "" or "（沒有資料）"), value = {id = entry.id},
                color = (not has) and 0x808080 or nil})
        end
    end
    return choices
end

--面板清單快取（使用者要求：按下開始監控立刻出選單，不要每次展開都讀資料）：
--清單只在「模組啟用狀態」或「資料來源」（區網連線有沒有、是不是 Main、index 裡各主機有哪些模組）改變時重建；
--灰字「（沒有資料）」在主選單空閒時每 30 秒背景更新（choicesTick），展開選單時只用快取。
local choiceCache = {signature = nil, choices = nil, builtAt = -math.huge}
local choiceDataSeconds = 30
local function choiceSignature()
    local parts = {}
    for _, id in ipairs(runtime.list()) do table.insert(parts, id) end
    table.sort(parts)
    local server = serverModule()
    table.insert(parts, server and "server" or "local")
    if server then
        local okIndex, data = pcall(server.feed, {"index"})
        local index = okIndex and type(data) == "table" and data.index or nil
        for _, entry in ipairs(type(index) == "table" and index or {}) do
            table.insert(parts, tostring(entry.host) .. "=" .. table.concat(type(entry.modules) == "table" and entry.modules or {}, ","))
        end
    end
    return table.concat(parts, "|")
end
local function refreshChoices(force)
    local okSig, signature = pcall(choiceSignature)
    if not okSig then signature = nil end
    local stale = computer.uptime() - choiceCache.builtAt >= choiceDataSeconds
    if not force and choiceCache.choices and signature ~= nil and signature == choiceCache.signature and not stale then return end
    local ok, choices = pcall(buildChoices)
    if ok and type(choices) == "table" then
        choiceCache.signature, choiceCache.choices, choiceCache.builtAt = signature, choices, computer.uptime()
    elseif tostring(choices):find("interrupted") then
        error(choices, 0)
    end
end
local function monitorChoices()
    if choiceCache.choices == nil then refreshChoices(true) end
    return choiceCache.choices or {}
end
--主迴圈每 5 秒檢查：簽章變了立刻重建，否則 30 秒更新一次有沒有資料（監控中不做）
local lastChoicesTick = -math.huge
local function choicesTick()
    if monitoring or computer.uptime() - lastChoicesTick < 5 then return end
    lastChoicesTick = computer.uptime()
    refreshChoices(false)
end

local enterMonitor --defined below: open a chosen panel

--Asks which panel; nil = canceled. With one choice there is nothing to ask.
local function pickPanel(choices, x, y)
    if #choices == 1 then return choices[1].value end
    local ok, value = pcall(gui.selectionBox, x, y, choices)
    if not ok then
        if tostring(value):find("interrupted") then error(value, 0) end
        return nil
    end
    return value
end

local function switchPanel()
    local choices = monitorChoices()
    local value = (#choices > 0) and pickPanel(choices, graphics.context().width - 30, 2) or nil
    if value == nil then
        stopMonitor()
        return
    end
    enterMonitor(value)
end

enterMonitor = function(value)
    --顯示端（平板）記住上次的面板，下次開機直接打開
    if value.id then
        pcall(function()
            local displayMode = require("lib.utils.displayMode")
            if displayMode.isDisplay() then displayMode.setLastPanel(value.id) end
        end)
    end
    if value.legacy then
        local record = findProcess(value.legacy)
        local ok, message = pcall(record.func.monitorView, stopMonitor)
        if not ok then
            monitoring = false
            renderer.switchWindow("main")
            stopMonitor()
            showNotice(catalogEntry(value.legacy), "無法進入監控畫面：" .. tostring(message))
        end
        return
    end
    local ok, message = pcall(panelMonitor.open, value.id, monitorFeed, stopMonitor, switchPanel)
    if not ok then
        if tostring(message):find("interrupted") then error(message, 0) end
        monitoring = false
        renderer.switchWindow("main")
        stopMonitor()
        showNotice(catalogEntry("server"), "無法進入監控畫面：" .. tostring(message))
    end
end

local function startMonitor(preset)
    local value = preset
    if value == nil then
        local choices = monitorChoices()
        value = pickPanel(choices, graphics.context().width - 30, 2)
    end
    if value == nil then return end
    stopBreathing()
    running = true
    buildRunButton()
    monitorRestore = {primary = renderer.getPrimaryScreen(), multicasting = renderer.getMulticasting()}
    local screen = renderer.getScreen()
    renderer.setMulticasting(false)
    if screen and component.type(screen) == "screen" then renderer.setPrimaryScreen(screen) end
    monitoring = true
    enterMonitor(value)
end

--------------------------------------------------------------------------------------------------
--Module list
--------------------------------------------------------------------------------------------------

local function drawRow(row, force)
    local status, statusColor = moduleStatus(row.entry)
    local enabled = findProcess(row.entry.module) ~= nil
    local selected = detail.entry == row.entry
    local signature = status .. tostring(enabled) .. tostring(selected)
    if not force and signature == row.signature then return false end
    row.signature = signature
    local gpu = graphics.context().gpu
    --Lamp
    clearBuffer(row.lamp)
    local lamp, lampColor = "○", gui.borderColor()
    if row.entry.planned then
        lamp, lampColor = "·", gui.borderColor()
    elseif status == "錯誤" then
        lamp, lampColor = "●", colors.red
    elseif enabled then
        lamp, lampColor = "●", gui.primaryColor()
    end
    bufferText(2, 1, lamp, lampColor)
    --Name (click: 說明 tab)
    clearBuffer(row.label)
    local width = gpu.getBufferSize(row.label)
    local nameColor = 0xFFFFFF
    if row.entry.planned then nameColor = gui.borderColor() elseif selected then nameColor = gui.accentColor() end
    bufferText(1, 1, selected and "▸" or " ", gui.accentColor())
    bufferText(2, 1, gui.truncate(row.entry.name, width - 2), nameColor)
    --Status as a button (click: enable / disable), in the shared button style
    gpu.setActiveBuffer(row.status)
    local statusWidth = gpu.getBufferSize(row.status)
    gpu.setBackground(gui.buttonBackground)
    gpu.fill(1, 1, statusWidth, 1, " ")
    local shown = gui.truncate(status, statusWidth - 2)
    bufferText(math.ceil(statusWidth / 2 - gui.textWidth(shown) / 2 + 1), 1, shown, statusColor)
    gpu.setBackground(0x000000)
    gpu.setActiveBuffer(0)
    return true
end

local function buildList(context)
    local listHeight = context.height - 4
    local frame = gui.listFrame(1, 3, listWidth, listHeight, "模組")
    local firstRow, lastRow = 5, context.height - 3
    --Spacing: the roomiest layout that fits the list's height.
    --  headerGap  blank line under each group name
    --  rowGap     blank line after each module (the last one also separates the groups)
    --  groupGap   blank line after each group (only when rowGap is off)
    local layouts = {
        {headerGap = true, rowGap = true},
        {rowGap = true},
        {groupGap = true},
        {}
    }
    local layout = layouts[#layouts]
    for _, candidate in ipairs(layouts) do
        local lines = 0
        for _, group in ipairs(groups) do
            local n = #group.modules
            if n > 0 then
                lines = lines + 1 + (candidate.headerGap and 1 or 0) + n * (candidate.rowGap and 2 or 1)
                    + (candidate.groupGap and 1 or 0)
            end
        end
        if lines <= lastRow - firstRow + 1 then layout = candidate break end
    end
    local entries = {}
    for _, group in ipairs(groups) do
        if #group.modules > 0 then
            table.insert(entries, {header = group.name})
            if layout.headerGap then table.insert(entries, {blank = true}) end
            for _, entry in ipairs(group.modules) do
                table.insert(entries, {entry = entry})
                if layout.rowGap then table.insert(entries, {blank = true}) end
            end
            if layout.groupGap then table.insert(entries, {blank = true}) end
        end
    end
    local useBlanks = true
    local y = firstRow
    rows = {}
    for _, item in ipairs(entries) do
        if y > lastRow then break end
        if item.header then
            context.gpu.setActiveBuffer(frame)
            bufferText(3, y - 2, item.header, gui.borderColor())
            y = y + 1
        elseif item.entry then
            local row = {entry = item.entry}
            --lamp (3) | name (click: 說明) | status button (8, click: 啟用／停用) | frame
            local statusX = listWidth - 1 - listStatusWidth
            row.lamp = renderer.createObject(2, y, 3, 1)
            row.label = renderer.createObject(5, y, statusX - 6, 1)
            row.status = renderer.createObject(statusX, y, listStatusWidth, 1)
            renderer.setClickable(row.lamp, toggle, {item.entry}, {2, y}, {5, y + 1})
            renderer.setClickable(row.label, function() selectModule(item.entry, "info") end, nil, {5, y}, {statusX - 1, y + 1})
            renderer.setClickable(row.status, toggle, {item.entry}, {statusX, y}, {statusX + listStatusWidth, y + 1})
            drawRow(row, true)
            table.insert(rows, row)
            y = y + 1
        elseif useBlanks then
            y = y + 1
        end
    end
    context.gpu.setActiveBuffer(0)
end

--Project name and logo in the bottom-right corner, on the 6 rows above the bottom bar (the right panel is
--6 rows shorter for it). The name is the main thing: DAEDALUS in the logo's 4x7 pixel letters (39 x 4,
--brass) with the credit in grey under it, bottom-aligned with the maze (13 x 6) on its right. Too small a
--screen (e.g. 80x20) gets only the word DAEDALUS there, no maze.

local function cornerLogoFits(context)
    return context.width >= listWidth + 1 + cornerWidth + 40 and context.height >= 30
end

local function buildCornerLogo(context)
    logoPage = nil
    local gpu = context.gpu
    if cornerLogoFits(context) then
        local x, y = context.width - cornerWidth + 1, context.height - 1 - logo.mazeHeight
        logoPage = renderer.createObject(x, y, cornerWidth, logo.mazeHeight)
        logoX, logoY = x + cornerTextWidth + 2, y
        gpu.setActiveBuffer(logoPage)
        logo.drawMaze(gpu, cornerTextWidth + 3, 1)
        logo.drawLetters(gpu, 1, logo.mazeHeight - logo.lettersHeight)
        gpu.setForeground(logo.colors.credit)
        gpu.set(1, logo.mazeHeight, logo.credit)
    else
        local word = "DAEDALUS"
        local page = renderer.createObject(context.width - #word, context.height - 1, #word, 1)
        gpu.setActiveBuffer(page)
        gpu.setForeground(logo.colors.brass)
        gpu.set(1, 1, word)
    end
    gpu.setActiveBuffer(0)
end

--------------------------------------------------------------------------------------------------
--Detail panel
--------------------------------------------------------------------------------------------------

local function panelBox(context)
    local x = listWidth + 2
    local height = context.height - 4
    if cornerLogoFits(context) then height = height - logo.mazeHeight end
    return x, 3, context.width - x + 1, height
end

local function clearDetail()
    if #detail.pages > 0 then renderer.removeObject(detail.pages) end
    detail.pages = {}
    detail.content = nil
    detail.signature = nil
end

local function moduleName(module)
    local entry = catalogEntry(module)
    return entry and entry.name or panels.moduleName(module)
end

--Content of the 說明 tab, drawn into detail.content (buffer row 1 = screen row 5).
local function drawInfo(force)
    local entry = detail.entry
    if detail.content == nil or entry == nil or entry.settings then return false end
    local status, statusColor = moduleStatus(entry)
    local process = findProcess(entry.module)
    local errorText = runtime.loadError(entry.module) or (process and process.error)
    local _, statusDetail = moduleStatusText(process)
    --每輪耗時（找畫面變慢的原因）：0.1 秒一格，免得說明分頁一直重畫
    local timingText = nil
    local timing = process and runtime.timing(process.id)
    if timing then
        timingText = string.format("每輪耗時：上次 %.1f 秒，60 秒內最長 %.1f 秒", math.floor(timing.last * 10) / 10, math.floor(timing.max * 10) / 10)
        if process.func and process.func.getTimings then
            local okTimings, extra = pcall(process.func.getTimings)
            if okTimings and extra then timingText = timingText .. "；" .. tostring(extra):gsub("(%d+%.%d)%d", "%1") end
        end
    end
    local signature = status .. tostring(errorText) .. tostring(detail.notice) .. tostring(statusDetail) .. tostring(timingText)
    if not force and signature == detail.signature then return false end
    detail.signature = signature
    clearBuffer(detail.content)
    local width = graphics.context().gpu.getBufferSize(detail.content)
    local row = 2
    if detail.notice then
        for _, line in ipairs(gui.wrapText(detail.notice, width - 2)) do
            bufferText(2, row, line, gui.accentColor())
            row = row + 1
        end
        row = row + 1
    end
    for _, line in ipairs(gui.wrapText(entry.desc or "", width - 2)) do
        bufferText(2, row, line)
        row = row + 1
    end
    row = row + 1
    bufferText(3, row, "狀態：", gui.borderColor())
    bufferText(9, row, status, statusColor)
    row = row + 1
    if statusDetail then
        for _, line in ipairs(gui.wrapText(statusDetail, width - 4)) do
            bufferText(3, row, line, gui.accentColor())
            row = row + 1
        end
    end
    if timingText then
        for _, line in ipairs(gui.wrapText(timingText, width - 4)) do
            bufferText(3, row, line, gui.borderColor())
            row = row + 1
        end
    end
    if errorText then
        local label = runtime.loadError(entry.module) and "啟用失敗：" or "最後一次錯誤："
        if process and process.errorAt then
            label = label .. math.floor(computer.uptime() - process.errorAt) .. " 秒前"
        end
        bufferText(3, row, label, colors.red)
        row = row + 1
        for _, line in ipairs(gui.wrapText(errorText, width - 4)) do
            bufferText(3, row, line, colors.red)
            row = row + 1
        end
    end
    row = row + 1
    if entry.planned then
        bufferText(3, row, "規劃中的模組不能啟用。", gui.borderColor())
    else
        bufferText(3, row, "按上方「啟用」或清單上的燈號、狀態按鈕啟用或停用；切換後按下方「儲存」才會記住。", gui.borderColor())
        row = row + 1
        bufferText(3, row, "左下角「執行／暫停」只讓已啟用的模組開始或停下，不會啟用模組。", gui.borderColor())
    end
    graphics.context().gpu.setActiveBuffer(0)
    return true
end

--Content of the 回報來源 tab (main server only): each reporting host and its enabled modules.
local function drawSources()
    if detail.content == nil then return false end
    detail.sourcesDrawnAt = computer.uptime()
    clearBuffer(detail.content)
    local width, height = graphics.context().gpu.getBufferSize(detail.content)
    local server = findProcess("server")
    if server == nil or not server.func.getModuleReports then
        bufferText(2, 2, "區網連線沒有啟用。", gui.borderColor())
        graphics.context().gpu.setActiveBuffer(0)
        return true
    end
    local hosts = server.func.getModuleReports()
    --Computers that only send heartbeats or statuses (older versions) still show up, without modules.
    local listed = {}
    for _, host in ipairs(hosts) do listed[host.name] = true end
    local addressNames = {}
    for _, source in ipairs(server.func.getSources and server.func.getSources() or {}) do
        addressNames[source.address] = source.name
        if not listed[source.name] then
            table.insert(hosts, {name = source.name, secondsAgo = source.secondsAgo, stale = source.stale})
        end
    end
    table.sort(hosts, function(a, b)
        if (a.isLocal or false) ~= (b.isLocal or false) then return a.isLocal == true end
        return a.name < b.name
    end)
    bufferText(2, 2, pad("主機", 18) .. pad("連線", 18) .. "最後回報", gui.borderColor())
    local row = 3
    if #hosts == 0 then
        bufferText(2, row, "尚未收到任何回報。", gui.borderColor())
    end
    for i, host in ipairs(hosts) do
        if row > height - 1 then
            bufferText(2, row, "……還有 " .. (#hosts - i + 1) .. " 台", gui.borderColor())
            break
        end
        local link = "直連"
        if host.isLocal then
            link = "本機"
        elseif host.via then
            link = "經 " .. (addressNames[host.via] or "轉送")
        end
        local age = host.isLocal and "—" or (math.floor(host.secondsAgo or 0) .. " 秒前")
        local color = 0xFFFFFF
        if host.stale then age = age .. "  過時"; color = colors.red end
        bufferText(2, row, pad(host.name, 18) .. pad(link, 18) .. age, color)
        row = row + 1
        local names = {}
        for _, module in ipairs(report.withoutCompanions(host.modules)) do table.insert(names, moduleName(module)) end
        local text = host.modules and ("模組：" .. (#names > 0 and table.concat(names, "、") or "無"))
            or "模組：尚未收到心跳"
        for _, line in ipairs(gui.wrapText(text, width - 6)) do
            if row > height - 1 then break end
            bufferText(3, row, line, gui.borderColor())
            row = row + 1
        end
    end
    graphics.context().gpu.setActiveBuffer(0)
    return true
end

local function hasSourcesTab(entry)
    if entry == nil or entry.module ~= "server" then return false end
    local server = findProcess("server")
    return server ~= nil and server.func.isMain ~= nil and server.func.isMain()
end

--Shows entry (catalog entry or settingsEntry) in the detail panel, on tab "info", "config" or "sources".
--------------------------------------------------------------------------------------------------
--Settings tab with scrolling
--------------------------------------------------------------------------------------------------

--Module settings pages (configure(x, y, gui, graphics, renderer, page)) mix buffer rows and screen rows
--(written for a panel at row 1), so the content buffer's rows equal screen rows and only the rows inside
--the panel are shown (renderer.setSourceOffset). They get y+1 as their top: their first line lands at
--y+2 or below, and their 儲存設定 button (placed at y + buffer height - 4) just above the frame bottom.
--
--Scrolling by s rows builds the page again with its top s rows higher and the buffer s rows taller: every
--button, input box and the row a click opens land on their real screen rows, and 儲存設定 stays where it
--is. Objects outside the visible rows (between the tabs and 儲存設定) are removed before anything is drawn.
--How far a page can scroll is measured on the unscrolled page: some pages size their own lists from the
--buffer height, and those lists fit the panel only there.
local scrollStep = 3

local function buildScrollBar(x, top, bottom)
    local rows = bottom - top + 1
    if detail.maxScroll <= 0 or rows < 3 then return end
    local bar = renderer.createObject(x, top, 1, rows, true)
    local gpu = graphics.context().gpu
    gpu.setActiveBuffer(bar)
    bufferText(1, 1, "▲", gui.primaryColor())
    bufferText(1, rows, "▼", gui.primaryColor())
    local track = rows - 2
    if track > 0 then
        local thumbSize = math.max(1, math.floor(track * rows / (rows + detail.maxScroll)))
        local thumbTop = math.floor((track - thumbSize) * detail.scroll / detail.maxScroll + 0.5)
        for i = 1, track do
            local inThumb = i > thumbTop and i <= thumbTop + thumbSize
            bufferText(1, i + 1, inThumb and "█" or "│", inThumb and gui.accentColor() or gui.borderColor())
        end
    end
    gpu.setActiveBuffer(0)
    local function onClick()
        local row = renderer.getY() - top + 1
        local target
        if row <= 1 then
            target = detail.scroll - scrollStep
        elseif row >= rows then
            target = detail.scroll + scrollStep
        else
            target = math.floor(detail.maxScroll * (row - 2) / math.max(1, track - 1) + 0.5)
        end
        scrollSettings(target - detail.scroll)
    end
    renderer.setClickable(bar, onClick, {}, {x, top}, {x + 1, bottom + 1})
    table.insert(detail.pages, bar)
end

buildSettingsContent = function(data, contentX, y, contentWidth, height, emptyText)
    local gpu = graphics.context().gpu
    local scroll = detail.scroll
    local configureY = y + 1 - scroll
    local baseHeight = y + height - 4
    local bufferHeight = baseHeight + scroll
    local visibleTop = y + 2
    local saveTop = y + 1 + baseHeight - 4 --where the module puts its 儲存設定 button (3 rows)
    local visibleBottom = saveTop - 1
    detail.content = renderer.createObject(contentX, visibleTop, contentWidth, bufferHeight)
    renderer.setSourceOffset(detail.content, 1, visibleTop, contentWidth, visibleBottom - visibleTop + 1)
    table.insert(detail.pages, detail.content)
    if data == nil or data.configure == nil then
        gpu.setActiveBuffer(detail.content)
        bufferText(2, y + 3, emptyText or "這個模組沒有設定。", gui.borderColor())
        gpu.setActiveBuffer(0)
        renderer.update()
        return
    end
    local before = renderer.objectCount()
    renderer.hold(true)
    gpu.setActiveBuffer(detail.content)
    local ok, result = pcall(data.configure, contentX, configureY, gui, graphics, renderer, detail.content)
    renderer.hold(false)
    gpu.setActiveBuffer(0)
    --Keep the objects inside the visible rows and the 儲存設定 button; measure the page when unscrolled.
    local created = renderer.objectsFrom(before + 1)
    local outside, lowest = {}, visibleBottom
    for _, o in ipairs(created) do
        local bottom = o.y + o.height - 1
        local isSave = o.y == saveTop and o.height == 3
        if not isSave then
            if bottom > lowest then lowest = bottom end
            if o.y < visibleTop or bottom > visibleBottom then table.insert(outside, o.page) end
        end
    end
    if scroll == 0 then detail.maxScroll = lowest - visibleBottom end
    if #outside > 0 then renderer.removeObject(outside) end
    local removed = {}
    for _, page in ipairs(outside) do removed[page] = true end
    for _, o in ipairs(created) do
        if not removed[o.page] then table.insert(detail.pages, o.page) end
    end
    if not ok then
        gpu.setActiveBuffer(detail.content)
        bufferText(2, y + 3, "設定頁發生錯誤：", colors.red)
        for i, line in ipairs(gui.wrapText(tostring(result), contentWidth - 4)) do
            bufferText(2, y + 3 + i, line, colors.red)
        end
        gpu.setActiveBuffer(0)
    end
    buildScrollBar(contentX + contentWidth, visibleTop, visibleBottom)
    renderer.update()
end

--Scrolls the open settings tab by delta rows (clamped) and builds it again.
scrollSettings = function(delta)
    if detail.entry == nil or detail.tab ~= "config" then return end
    local target = math.max(0, math.min(detail.maxScroll, detail.scroll + delta))
    if target == detail.scroll then return end
    detail.scroll = target
    selectModule(detail.entry, detail.tab)
end

--Mouse wheel over the detail panel (direction > 0 is up)
local function onScroll(_, _, x, y, direction)
    if detail.tab ~= "config" or detail.maxScroll <= 0 then return end
    if monitoring or renderer.focused() or renderer.activeWindow() ~= "main" then return end
    local px, py, pw, ph = panelBox(graphics.context())
    if x < px or x >= px + pw or y < py or y >= py + ph then return end
    scrollSettings(-direction * scrollStep)
end

selectModule = function(entry, tab)
    local context = graphics.context()
    --A notice belongs to the module it was shown on; it goes away when another module is opened.
    if detail.notice and detail.noticeFor ~= entry then detail.notice = nil end
    local previous, previousTab = detail.entry, detail.tab
    detail.entry = entry
    detail.tab = tab or "info"
    if entry.settings then detail.tab = "config" end
    if detail.tab == "sources" and not hasSourcesTab(entry) then detail.tab = "info" end
    if previous ~= entry or previousTab ~= detail.tab then detail.scroll, detail.maxScroll = 0, 0 end
    clearDetail()
    local x, y, width, height = panelBox(context)
    --Frame with the title on its top border
    local frame = gui.listFrame(x, y, width, height)
    table.insert(detail.pages, frame)
    context.gpu.setActiveBuffer(frame)
    bufferText(3, 1, " " .. gui.truncate(entry.name, width - 8) .. " ", gui.accentColor())
    context.gpu.setActiveBuffer(0)
    --Tabs on the row below
    local tabs = {}
    if not entry.settings then table.insert(tabs, {"info", "說明"}) end
    if not entry.planned then table.insert(tabs, {"config", "設定"}) end
    if hasSourcesTab(entry) then table.insert(tabs, {"sources", "回報來源"}) end
    local tabX = x + 2
    for _, tabInfo in ipairs(tabs) do
        local current = tabInfo[1] == detail.tab
        local label = current and ("[" .. tabInfo[2] .. "]") or (" " .. tabInfo[2] .. " ")
        local color = current and gui.accentColor() or gui.primaryColor()
        table.insert(detail.pages, gui.smallButton(tabX, y + 1, label, selectModule, {entry, tabInfo[1]}, nil, color))
        tabX = tabX + gui.textWidth(label) + 3
    end
    --啟用／停用按鈕（說明分頁，在分頁按鈕右邊）：和清單的燈號、狀態按鈕同一個 toggle。
    --左下角的「執行／暫停」不會啟用模組，使用者曾以為它是啟用。
    if detail.tab == "info" and not entry.settings and not entry.planned then
        local label = findProcess(entry.module) ~= nil and "停用" or "啟用"
        table.insert(detail.pages, gui.smallButton(tabX + 1, y + 1, label, toggle, {entry}, nil,
            label == "啟用" and gui.primaryColor() or gui.accentColor()))
    end
    --Module screen (e.g. the autostocker editor), when the module is enabled and has one
    local process = not entry.settings and findProcess(entry.module)
    local okWindow, window = false, nil
    if process and type(process.func) == "table" and process.func.windowButton then
        okWindow, window = pcall(process.func.windowButton)
    end
    if okWindow and type(window) == "table" and type(window.func) == "function" then
        local label = "開啟畫面"
        --A module screen that fails to open marks the module as 錯誤 and returns to the menu.
        local function openWindow()
            stopBreathing()
            local ok, message = pcall(window.func)
            if not ok then
                process.error = "開啟畫面失敗：" .. tostring(message)
                process.errorAt = computer.uptime()
                if renderer.activeWindow() ~= "main" then renderer.switchWindow("main") end
                selectModule(entry, "info")
            end
        end
        table.insert(detail.pages, gui.smallButton(x + width - gui.textWidth(label) - 4, y + 1, label, openWindow, {}, nil, gui.primaryColor()))
    end
    --Content below the tabs: screen rows y+2 .. y+height-2
    local contentX = x + 1
    local contentWidth = width - 2
    if detail.tab == "config" then
        --Disabled modules are not loaded just to show their settings (loading runs their file).
        local data, emptyText = entry.settings and menu or nil, "這個模組沒有設定。"
        if not entry.settings then
            local record = runtime.get(entry.module)
            if record then data = record.func else emptyText = "請先啟用這個模組（「說明」分頁的「啟用」或清單上的狀態按鈕），再來設定。" end
        end
        buildSettingsContent(data, contentX, y, contentWidth, height, emptyText)
    else
        detail.content = renderer.createObject(contentX, y + 2, contentWidth, height - 3)
        table.insert(detail.pages, detail.content)
        if detail.tab == "sources" then drawSources() else drawInfo(true) end
        renderer.update()
    end
    if previous ~= entry then
        for _, row in ipairs(rows) do drawRow(row) end
        renderer.update()
    end
end

--------------------------------------------------------------------------------------------------
--Bottom bar
--------------------------------------------------------------------------------------------------

local function interrupt()
    stopBreathing()
    graphics.rectangle(1, 1, graphics.context().width, 2 * graphics.context().height, 0x000000)
    interrupted = true
end

local function reboot()
    stopBreathing()
    graphics.context().gpu.fill(1, 1, 160, 50, " ")
    renderer.multicast()
    computer.shutdown(true)
end

local savedAt = nil
local function drawMemory(force)
    if memoryPage == nil then return false end
    local total = computer.totalMemory()
    local used = total - computer.freeMemory()
    local text = "記憶體 " .. math.floor(used / 1024) .. "/" .. math.floor(total / 1024) .. " KB"
    if savedAt and computer.uptime() - savedAt < 3 then text = "已儲存" end
    if not force and text == memorySignature then return false end
    memorySignature = text
    clearBuffer(memoryPage)
    local width = graphics.context().gpu.getBufferSize(memoryPage)
    local color = used / total > 0.9 and colors.red or gui.borderColor()
    if text == "已儲存" then color = gui.accentColor() end
    bufferText(width - gui.textWidth(text) + 1, 1, text, color)
    graphics.context().gpu.setActiveBuffer(0)
    return true
end

local function switchRunStatus()
    running = not running
    buildRunButton()
    refreshMenu(true)
    --沒有啟用任何模組時按「執行」不會有事發生：提示怎麼啟用（使用者曾以為這顆是啟用）。
    if running and #runtime.list() == 0 then
        pcall(showNotice, detail.entry and not detail.entry.settings and detail.entry or (groups[1] and groups[1].modules[1]),
            "還沒有啟用任何模組。「執行」只讓已啟用的模組開始運作；要啟用模組，按清單上模組後面的「停用」按鈕、燈號，或說明分頁上方的「啟用」。")
    end
end

buildRunButton = function()
    local context = graphics.context()
    if runButton ~= nil then renderer.removeObject(runButton) end
    --Fixed width so the next buttons do not move when the label changes
    runButton = gui.smallButton(2, context.height, running and "暫停" or "執行", switchRunStatus, nil, 6, gui.primaryColor())
end

local function buildBottomBar(context)
    --Stops short of the corner logo (or the word DAEDALUS when the logo does not fit)
    local dividerWidth = context.width - (cornerLogoFits(context) and cornerWidth or 9)
    local divider = renderer.createObject(1, context.height - 1, dividerWidth, 1)
    context.gpu.setActiveBuffer(divider)
    bufferText(1, 1, string.rep("▂", dividerWidth), gui.borderColor())
    context.gpu.setActiveBuffer(0)
    runButton = nil
    buildRunButton()
    local x = 2 + 6 + 1
    local function button(label, onClick, args)
        gui.smallButton(x, context.height, label, onClick, args, nil, gui.primaryColor())
        x = x + gui.textWidth(label) + 3
    end
    button("儲存", function()
        save()
        savedAt = computer.uptime()
        if drawMemory() then renderer.update({memoryPage}) end
    end)
    button("重新開機", reboot)
    button("命令列", interrupt)
    button("全域設定", function() selectModule(settingsEntry, "config") end)
    local memoryWidth = 24
    memoryPage = renderer.createObject(context.width - memoryWidth, context.height, memoryWidth, 1)
    memorySignature = nil
    drawMemory(true)
    --The credit is under the logo; here only when the logo did not fit.
    local credit = gui.smallLogoCredit
    local creditX = context.width - memoryWidth - gui.textWidth(credit) - 2
    if logoPage == nil and creditX > x + 2 then
        local page = renderer.createObject(creditX, context.height, gui.textWidth(credit), 1)
        context.gpu.setActiveBuffer(page)
        bufferText(1, 1, credit, gui.borderColor())
        context.gpu.setActiveBuffer(0)
    end
end

--------------------------------------------------------------------------------------------------
--Whole menu
--------------------------------------------------------------------------------------------------

local updateFound = nil --result of the update check, made once during boot (and again after 儲存設定)

local function buildStatusBar(context)
    local startX = context.width - (gui.textWidth("開始監控") + 4) + 1
    solidButton(startX, 1, "開始監控", function() startMonitor() end)
    local right = startX - 1
    if updateFound == nil then updateFound = updateAvailable() end
    if updateFound then
        local label = "有可用更新！"
        right = startX - (gui.textWidth(label) + 2) - 1
        gui.smallButton(right, 1, label, installUpdate, nil, nil, gui.accentColor())
    end
    statusPage = renderer.createObject(1, 1, math.max(1, right - 1), 1)
    statusSignature = nil
    drawStatusBar(true)
    local divider = renderer.createObject(1, 2, context.width, 1)
    context.gpu.setActiveBuffer(divider)
    bufferText(1, 1, string.rep("─", context.width), gui.borderColor())
    context.gpu.setActiveBuffer(0)
end

local function buildMenu()
    local context = graphics.context()
    buildStatusBar(context)
    buildList(context)
    buildCornerLogo(context)
    buildBottomBar(context)
    detail.pages = {}
    local entry = detail.entry or catalogEntry("server")
    context.gpu.setActiveBuffer(0)
    context.gpu.fill(1, 1, 160, 50, " ")
    selectModule(entry, detail.tab)
end
rebuildMenu = buildMenu

--Redraws whatever changed (statuses, uplink, memory, the 說明／回報來源 tab). force redraws everything.
refreshMenu = function(force)
    if monitoring or renderer.activeWindow() ~= "main" then return end
    startBreathing()
    local pages = {}
    if drawStatusBar(force) then table.insert(pages, statusPage) end
    if drawMemory(force) then table.insert(pages, memoryPage) end
    for _, row in ipairs(rows) do
        if drawRow(row, force) then
            table.insert(pages, row.lamp)
            table.insert(pages, row.label)
        end
    end
    if detail.content ~= nil then
        if detail.tab == "info" and drawInfo(force) then
            table.insert(pages, detail.content)
        elseif detail.tab == "sources" and (force or computer.uptime() - detail.sourcesDrawnAt >= sourcesRefreshSeconds) then
            drawSources()
            table.insert(pages, detail.content)
        end
    end
    if force then
        --The open module page may need its 開啟畫面 button (enabled) or lose it (disabled).
        if detail.entry and detail.tab == "info" then
            selectModule(detail.entry, "info")
        else
            renderer.update()
        end
    elseif #pages > 0 then
        renderer.update(pages)
    end
end

--------------------------------------------------------------------------------------------------
--Daedalus settings (全域設定)
--------------------------------------------------------------------------------------------------

local function saveSettings()
    stopBreathing()
    updateFound = nil
    save()
    gui.setColors(configurationData.primaryColor, configurationData.accentColor, configurationData.borderColor)
    renderer.clear()
    component.gpu.setResolution(configurationData.xRes or 125, configurationData.yRes or 35)
    graphics.setContext(
        {gpu = component.gpu, width = configurationData.xRes or 125, height = configurationData.yRes or 35}
    )
    local primaryScreen = configurationData.primaryScreen or component.screen.address
    component.gpu.bind(primaryScreen, false)
    renderer.setPrimaryScreen(primaryScreen)
    flags.debug = configurationData.debug or false
    flags.legacyScaling = configurationData.legacyScaling or false
    renderer.setMulticasting(configurationData.multicasting and true)
    detail.entry = settingsEntry
    detail.tab = "config"
    buildMenu()
end

function menu.configure(x, y, _, _, _, page)
    local _, ySize = graphics.context().gpu.getBufferSize(page)
    graphics.context().gpu.setActiveBuffer(page)
    local currentConfigWindow = {}
    local attributeChangeList = {
        --Source name when reporting to the main server; left unset, the first characters of the computer address are used.
        {name = "主機名稱", attribute = "hostname", type = "string", defaultValue = hostname.default()},
        --Non-main servers that cannot reach the main server relay through another computer; "None" picks the one
        --with the fewest hops, a host name picks that computer when it answers (see server/uplink.lua).
        {name = "指定上層主機", attribute = "uplinkParent", type = "string", defaultValue = "None"},
        --Component limit of a server: the CPU/APU part is worked out, the component buses cannot be read,
        --so their total is entered here (see lib/utils/components-limit.lua).
        {name = "元件匯流排", attribute = "componentBus", type = "number", defaultValue = 0},
        {
            name = "主螢幕",
            attribute = "primaryScreen",
            type = "component",
            defaultValue = component.screen.address,
            componentType = "screen"
        },
        {
            name = "解析度 (X)",
            attribute = "xRes",
            type = "number",
            defaultValue = 125,
            minValue = 80,
            maxValue = 160
        },
        {name = "解析度 (Y)", attribute = "yRes", type = "number", defaultValue = 35, minValue = 20, maxValue = 50},
        {name = "主色", attribute = "primaryColor", type = "color", defaultValue = colors.electricBlue},
        {name = "強調色", attribute = "accentColor", type = "color", defaultValue = colors.magenta},
        {name = "邊框色", attribute = "borderColor", type = "color", defaultValue = colors.gray},
        {name = "", attribute = nil, type = "header", defaultValue = nil},
        {name = "開機自動執行", attribute = "autorun", type = "boolean", defaultValue = false},
        {name = "舊版文字縮放", attribute = "legacyScaling", type = "boolean", defaultValue = false},
        {name = "多螢幕同步", attribute = "multicasting", type = "boolean", defaultValue = true},
        {name = "開發者模式", attribute = "debug", type = "boolean", defaultValue = false}
    }
    gui.multiAttributeList(x + 3, y + 1, page, currentConfigWindow, attributeChangeList, configurationData)
    table.insert(currentConfigWindow, gui.bigButton(x + 2, y + tonumber(ySize) - 4, "儲存設定", saveSettings))
    renderer.update()
    return currentConfigWindow
end

--------------------------------------------------------------------------------------------------
--Load and main loop
--------------------------------------------------------------------------------------------------

--onStep (optional) is called after each module is loaded: the boot animation catches up there.
local function load(onStep)
    local saved = settings.loadText("enabledModules")
    graphics.setContext({gpu = component.gpu, width = 125, height = 35})
    if saved ~= nil then
        local ok, data = pcall(serialization.unserialize, saved)
        configurationData = ok and data or nil
        if configurationData ~= nil then
            --Set before the modules start, so the first report already carries the name.
            hostname.set(configurationData.hostname)
            report.setPreferredParent(configurationData.uplinkParent)
            sharedState.set("componentBus", tonumber(configurationData.componentBus) or 0)
            local mergedFound = {}
            for i = 1, #(configurationData.processes or {}) do
                local saved = configurationData.processes[i]
                --Use the current (translated) name and description when the module is known;
                --settings saved by older versions still hold the English ones.
                local entry = catalogEntry(saved.module)
                local merged = mergedModules[saved.module]
                if merged then
                    --不載入，也不替玩家啟用併入的模組（自動補貨會下單）；那個模組沒啟用時在下面提示
                    table.insert(mergedFound, merged)
                elseif entry == nil then
                    --Enabled by an older version but not in the catalog: listed under 其他 so it can be disabled.
                    local others = groups[#groups]
                    if others.name ~= "其他" then
                        others = {name = "其他", modules = {}}
                        table.insert(groups, others)
                    end
                    entry = {name = saved.name or saved.module, module = saved.module, desc = saved.desc}
                    table.insert(others.modules, entry)
                end
                if not merged then
                    if onStep then onStep(i - 1, #configurationData.processes + 1, entry.name) end
                    activate(entry, true)
                end
            end
            for _, merged in ipairs(mergedFound) do
                local entry = catalogEntry(merged.into)
                if entry and findProcess(merged.into) == nil then
                    detail.entry, detail.noticeFor = entry, entry
                    detail.notice = "「" .. merged.name .. "」已併入「" .. entry.name .. "」：啟用「" .. entry.name ..
                        "」就有，設定也在它的設定頁。這台原本只啟用" .. merged.name .. "，現在沒有在跑；按「儲存」後不再提示。"
                end
            end
            local primaryScreen = configurationData.primaryScreen or component.screen.address
            gui.setColors(configurationData.primaryColor, configurationData.accentColor, configurationData.borderColor)
            graphics.setContext(
                {gpu = component.gpu, width = configurationData.xRes or 125, height = configurationData.yRes or 35}
            )
            renderer.setPrimaryScreen(primaryScreen)
            flags.debug = configurationData.debug or false
            flags.legacyScaling = configurationData.legacyScaling or false
            renderer.setMulticasting(configurationData.multicasting and true)
        else
            configurationData = {}
        end
    end
end

local lastRefresh = 0
local screens = require("lib.graphics.screens")
local interaction = require("lib.utils.interaction")

local function main()
    lastLoopAt = computer.uptime()
    pcall(screens.tick)
    --「開始監控」以及模組「開啟畫面」開的面板（機器顯示、電力控制）都要 tick，否則後者只畫第一次
    if monitoring or panelMonitor.isOpen() then
        local okMonitor, message = pcall(panelMonitor.tick)
        if not okMonitor and tostring(message):find("interrupted") then error(message, 0) end
    end
    --從自動補貨面板開的遠端補貨編輯頁（modules/tools/autostocker/remoteEditor.lua）
    if monitoring then
        local okRequire, remoteEditor = pcall(require, "modules.tools.autostocker.remoteEditor")
        if okRequire then
            local okEditor, message = pcall(remoteEditor.tick)
            if not okEditor and tostring(message):find("interrupted") then error(message, 0) end
        end
    end
    --淨水廠設定（modules/tools/purification/editor.lua）：等遠端回應。沒開過就不載入
    local purificationEditor = package.loaded["modules.tools.purification.editor"]
    if type(purificationEditor) == "table" then
        local okEditor, message = pcall(purificationEditor.tick)
        if not okEditor and tostring(message):find("interrupted") then error(message, 0) end
    end
    --Modules run in core/runtime.lua, each in pcall: an error only marks that module as 錯誤.
    if running then
        runtime.tick()
    elseif computer.uptime() - lastNetworkTick >= 1 then
        --暫停時區網連線照跑（心跳、回覆搜尋、收送回報），只停各模組的動作。
        lastNetworkTick = computer.uptime()
        local record = findProcess("server")
        if record and type(record.func) == "table" and record.func.networkUpdate then
            local ok, message = pcall(record.func.networkUpdate)
            if not ok and tostring(message):find("interrupted") then error(message, 0) end
        end
    end
    do
        local okChoices, message = pcall(choicesTick)
        if not okChoices and tostring(message):find("interrupted") then error(message, 0) end
    end
    if computer.uptime() - lastRefresh >= statusRefreshSeconds then
        lastRefresh = computer.uptime()
        local ok, message = pcall(refreshMenu)
        if not ok and event.onError then event.onError("主選單更新失敗：" .. tostring(message)) end
    end
    --玩家操作中（lib/utils/interaction.lua）：正在操作的畫面每 3 tick 刷新，閒置 10 秒回到原本的頻率
    interaction.pump()
    os.sleep()
end

--Boot: the animation (lib/graphics/logo.lua, about 2.6 s) is driven by the clock and stepped between
--the loading steps, so loading does not wait for it. Modules start running (autorun) while it finishes;
--the menu is drawn once it is done.
--Loading bar: drawn straight on the screen (buffer 0) before the menu exists, one step per module and
--one for the update check, with the name of what is loading. Colors are the logo's: the saved theme is
--not applied yet.
local function loadingBar(done, total, label)
    local gpu = component.gpu
    pcall(gpu.setActiveBuffer, 0)
    local width, height = gpu.getResolution()
    local barWidth = math.min(40, width - 4)
    local x = math.floor((width - barWidth) / 2) + 1
    local y = math.floor(height / 2)
    gpu.setBackground(0x000000)
    gpu.fill(1, y - 1, width, 3, " ")
    local text = gui.truncate("載入中：" .. tostring(label), barWidth)
    gpu.setForeground(logo.colors.credit)
    gpu.set(math.floor((width - gui.textWidth(text)) / 2) + 1, y - 1, text)
    local filled = total > 0 and math.floor(barWidth * done / total + 0.5) or 0
    gpu.setForeground(logo.colors.rings[1])
    gpu.set(x, y + 1, string.rep("█", filled))
    gpu.setForeground(0x333333)
    gpu.set(x + filled, y + 1, string.rep("█", barWidth - filled))
end

--Boot: modules load first, with a loading bar; the animation (lib/graphics/logo.lua, about 2.6 s) then
--plays in full while the modules already run (autorun), and the menu is drawn once it is done.
local function start()
    local gpu = component.gpu
    pcall(gpu.setActiveBuffer, 0)
    gpu.setBackground(0x000000)
    local width, height = gpu.getResolution()
    gpu.fill(1, 1, width, height, " ")
    local total = 1
    load(function(done, steps, name)
        total = steps
        pcall(loadingBar, done, steps, name)
    end)
    pcall(loadingBar, total - 1, total, "檢查更新")
    updateFound = updateAvailable() --network request
    pcall(loadingBar, total, total, "完成")
    local boot = logo.bootAnimation(component.gpu)
    boot.step()
    if configurationData.autorun then running = true end
    while not boot.done() and not interrupted do
        main()
        boot.step()
    end
    buildMenu()
    --顯示端（平板，使用者定案）：開機直接進監控，打開上次的面板；沒有紀錄就跳出面板選單。出錯就留在主選單。
    pcall(function()
        local displayMode = require("lib.utils.displayMode")
        if not displayMode.isDisplay() then return end
        local last = displayMode.lastPanel()
        if last then startMonitor({id = last}) else startMonitor() end
    end)
    --Extra GPUs with their own screen show monitor panels; their data comes from 區網連線 (server.feed).
    --沒有區網連線時只有本機回報（自動補貨、礦物處理），其他面板顯示沒資料的說明
    pcall(screens.init, monitorFeed)
    event.listen("scroll", onScroll)
    interaction.start()
    while not interrupted do
        local ok, message = pcall(main)
        if not ok then
            event.ignore("scroll", onScroll)
            interaction.stop()
            runtime.stopAll()
            error(message, 0)
        end
    end
    event.ignore("scroll", onScroll)
    interaction.stop()
    pcall(screens.stop)
    runtime.stopAll() --their listeners and timers must not outlive the program (命令列)
end

return start
