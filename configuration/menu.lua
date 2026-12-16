local gui = require("lib.graphics.gui")
local graphics = require("lib.graphics.graphics")
local renderer = require("lib.graphics.renderer")
local serialization = require("serialization")
local colors = require("lib.graphics.colors")
local descriptions = require("configuration.descriptions")
local hostname = require("lib.utils.hostname")
local report = require("lib.utils.report")

local component = require("component")

local selectionBoxWidth = 20
local listSpacing = 2 --Rows per entry in the 可用／啟用中 lists (2 = one empty row between entries)
local location = {x = 2, y = 1}
local configurationData = {}

local modules = {
    {name = "HUD", module = "hud", desc = descriptions.hud},
    {name = "主伺服器", module = "server", desc = descriptions.server},
    {name = "電力控制", module = "modules.tools.powerControl", desc = descriptions.powerControl},
    {name = "機器顯示", module = "modules.displays.machineDisplay", desc = descriptions.machineDisplay},
    {name = "注魔", module = "modules.infusion", desc = descriptions.infusion},
    {name = "自動補貨", module = "modules.tools.autostocker", desc = descriptions.autostocker},
    {name = "流體選擇", module = "modules.displays.fluidSelector", desc = descriptions.fluidSelector},
    {name = "礦物處理", module = "modules.tools.OreProcessing", desc = descriptions.OreProcessing}
}
local processes = {}

--Enabled modules, sent to the main server with every heartbeat (see lib/utils/report.lua).
local function updateEnabledModules()
    local list = {}
    for i = 1, #processes do table.insert(list, processes[i].module) end
    report.setEnabledModules(list)
end

local activatorVar = nil
local selector = nil
local deselector = nil

local function save()
    hostname.set(configurationData.hostname)
    report.setPreferredParent(configurationData.uplinkParent)
    configurationData.modules = {}
    configurationData.processes = {}
    for i = 1, #modules do
        table.insert(
            configurationData.modules,
            {name = modules[i].name, module = modules[i].module, desc = modules[i].desc}
        )
    end
    for i = 1, #processes do
        table.insert(
            configurationData.processes,
            {name = processes[i].name, module = processes[i].module, desc = processes[i].desc}
        )
    end
    local file = io.open("/home/NIDAS/settings/enabledModules", "w")
    file:write(serialization.serialize(configurationData))
    file:close()
end

local deactivateVar = nil

local windows = {}
local windowOffset = 40
local function activate(module, displayName, desc, skipRendering)
    displayName = displayName or module
    if module == "server" or module == "local" then --Server or primary process is always #1
        table.insert(
            processes,
            1,
            {func = require(module), returnValue = nil, name = displayName, module = module, desc = desc}
        )
    else
        local moduleFunctions = require(module)
        table.insert(
            processes,
            {func = moduleFunctions, returnValue = nil, name = displayName, module = module, desc = desc}
        )
        if moduleFunctions.windowButton then
            table.insert(windows, moduleFunctions.windowButton())
        end
    end
    local found = 0
    for i = 1, #modules do
        if modules[i].module == module then
            found = i
        end
    end
    if found ~= 0 then
        table.remove(modules, found)
    end
    updateEnabledModules()
    selector =
        activatorVar(
        location.x,
        location.y,
        selectionBoxWidth,
        graphics.context().height - 5,
        "啟用",
        activate,
        modules,
        "可用",
        selector
    )
    deselector =
        activatorVar(
        location.x + selectionBoxWidth + 1,
        location.y,
        selectionBoxWidth,
        graphics.context().height - 5,
        "停用",
        deactivateVar,
        processes,
        "啟用中",
        deselector
    )
    if not skipRendering then
        renderer.update()
    end
end

local function deactivate(module)
    local found = 0
    for i = 1, #processes do
        if processes[i].module == module then
            table.insert(modules, {name = processes[i].name, module = processes[i].module, desc = processes[i].desc})
            found = i
        end
    end
    if found ~= 0 then
        table.remove(processes, found)
    end
    updateEnabledModules()
    selector =
        activatorVar(
        location.x,
        location.y,
        selectionBoxWidth,
        graphics.context().height - 5,
        "啟用",
        activate,
        modules,
        "可用",
        selector
    )
    deselector =
        activatorVar(
        location.x + selectionBoxWidth + 1,
        location.y,
        selectionBoxWidth,
        graphics.context().height - 5,
        "停用",
        deactivate,
        processes,
        "啟用中",
        deselector
    )
    renderer.update()
end
deactivateVar = deactivate

local function addWindowButtons()
    for i = 1, #windows do
        local data = windows[i]
        gui.bigButton(windowOffset, graphics.context().height - 4, data.name, data.func, _, _, true)
        windowOffset = windowOffset + gui.textWidth(data.name) + 2
    end
end

local function load()
    local file = io.open("/home/NIDAS/settings/enabledModules", "r")
    graphics.setContext({gpu = component.gpu, width = 125, height = 35})
    if file ~= nil then
        configurationData = serialization.unserialize(file:read("*a"))
        if configurationData ~= nil then
            --Set before the modules start, so the first report already carries the name.
            hostname.set(configurationData.hostname)
            report.setPreferredParent(configurationData.uplinkParent)
            for i = 1, #configurationData.processes do
                local saved = configurationData.processes[i]
                --Use the current (translated) name and description when the module is known;
                --settings saved by older versions still hold the English ones.
                local name, desc = saved.name, saved.desc
                for j = 1, #modules do
                    if modules[j].module == saved.module then
                        name, desc = modules[j].name, modules[j].desc
                    end
                end
                activate(saved.module, name, desc, true)
            end
            local primaryScreen = configurationData.primaryScreen or component.screen.address
            gui.setColors(configurationData.primaryColor, configurationData.accentColor, configurationData.borderColor)
            graphics.setContext(
                {gpu = component.gpu, width = configurationData.xRes or 125, height = configurationData.yRes or 35}
            )
            graphics.context().width = graphics.context().width
            graphics.context().height = graphics.context().height
            renderer.setPrimaryScreen(primaryScreen)
            DEBUG = configurationData.debug or false
            legacyScaling = configurationData.legacyScaling or false
            renderer.setMulticasting(configurationData.multicasting and true)
        else
            configurationData = {}
        end
        file:close()
    end
end

local currentTab = nil
local function flush()
    if currentTab ~= nil then
        renderer.removeObject(currentTab)
    end
    currentTab = nil
end

local function infoScreen(x, y, width, height, text, title)
    flush()
    currentTab = gui.wrappedTextBox(x, y, width, height, text, title)
    renderer.update()
end

local function configScreen(x, y, width, height, title, data)
    flush()
    currentTab = gui.configMenu(x, y, width, height, title, data)
    graphics.context().gpu.setActiveBuffer(currentTab)
    local configurationTab = data.configure(x, y, gui, graphics, renderer, currentTab)
    currentTab = {currentTab}
    if configurationTab ~= nil then
        for i = 1, #configurationTab do
            table.insert(currentTab, configurationTab[i])
        end
    end
end

local function activator(x, y, width, height, functionName, mainFunction, dataSource, listName, storageVariable)
    if storageVariable ~= nil then
        renderer.removeObject(storageVariable)
    end
    local buttons = {}
    for i = 1, #dataSource do
        local onActivation = {
            {
                displayName = functionName,
                value = mainFunction,
                args = {dataSource[i].module, dataSource[i].name, dataSource[i].desc}
            },
            {
                displayName = "說明",
                value = infoScreen,
                args = {
                    location.x + 2 * selectionBoxWidth + 2,
                    location.y,
                    graphics.context().width - (location.x + 2 * selectionBoxWidth + 2),
                    graphics.context().height - 5,
                    dataSource[i].desc,
                    dataSource[i].name
                }
            },
            {
                displayName = "設定",
                value = configScreen,
                args = {
                    location.x + 2 * selectionBoxWidth + 2,
                    location.y,
                    graphics.context().width - (location.x + 2 * selectionBoxWidth + 2),
                    graphics.context().height - 5,
                    dataSource[i].name,
                    require(dataSource[i].module)
                }
            }
        }
        table.insert(
            buttons,
            --The popup opens one row above the button; buttons sit listSpacing rows apart (see multiButtonList).
            {name = dataSource[i].name, func = gui.selectionBox, args = {x + width / 2, y + 1 + (i - 1) * listSpacing, onActivation}}
        )
    end
    return gui.multiButtonList(x, y, buttons, width, height, listName .. " " .. "(" .. math.floor(#buttons) .. ")", nil, nil, listSpacing)
end
activatorVar = activator

local menuVariable = nil
local menu = {}
local function saveSettings()
    save()
    gui.setColors(configurationData.primaryColor, configurationData.accentColor, configurationData.borderColor)
    renderer.clear()
    component.gpu.setResolution(configurationData.xRes or 125, configurationData.yRes or 35)
    graphics.setContext(
        {gpu = component.gpu, width = configurationData.xRes or 125, height = configurationData.yRes or 35}
    )
    graphics.context().width = graphics.context().width
    graphics.context().height = graphics.context().height
    local primaryScreen = configurationData.primaryScreen or component.screen.address
    component.gpu.bind(primaryScreen, false)
    renderer.setPrimaryScreen(primaryScreen)
    DEBUG = configurationData.debug or false
    renderer.setMulticasting(configurationData.multicasting and true)
    windowOffset = 40
    menuVariable()
    graphics.context().gpu.fill(1, 1, 160, 50, " ")
    configScreen(
        location.x + 2 * selectionBoxWidth + 2,
        location.y,
        graphics.context().width - (location.x + 2 * selectionBoxWidth + 2),
        graphics.context().height - 5,
        "Daedalus 設定",
        menu
    )
    renderer.update()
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
    gui.multiAttributeList(x + 3, y + 3, page, currentConfigWindow, attributeChangeList, configurationData)
    table.insert(currentConfigWindow, gui.bigButton(x + 2, y + tonumber(ySize) - 4, "儲存設定", saveSettings))
    renderer.update()
    return currentConfigWindow
end

local running = false
local serverData = nil
local interrupted = false
local function switchRunStatus()
    running = not running
end

local function interrupt()
    graphics.rectangle(1, 1, graphics.context().width, 2 * (graphics.context().height - 5), 0x000000)
    interrupted = true
end

--Update check and install use the same lookup, in setup.lua ("setup query [dev]"), so the version found
--is the version installed. Developer mode (configurationData.debug) also looks at "dev-" tags;
--otherwise only the newest normal tag (the latest release) counts.
local availableTag = nil

local function update()
    require("shell").execute("cd /home")
    if availableTag ~= nil then
        require("shell").execute("setup " .. availableTag)
    else
        require("shell").execute("setup" .. (configurationData.debug and " dev" or ""))
    end
end

--Tag of this installation: written by setup.lua; older installs fall back to "v" .. nidas_version.
local function installedTag()
    local file = io.open("/home/NIDAS/settings/installedTag", "r")
    if file then
        local tag = file:read("*l")
        file:close()
        if tag and tag ~= "" then return tag end
    end
    return "v" .. tostring(require("nidas_version"))
end

local function updateAvailable()
    availableTag = nil
    local script = loadfile("/home/NIDAS/setup.lua") or loadfile("/home/setup.lua")
    if script == nil then return false end
    local ok, tag = pcall(script, "query", configurationData.debug and "dev" or nil)
    if not ok or type(tag) ~= "string" then return false end
    --Same comparison as setup.lua: by number parts; on equal numbers a normal tag is newer than a dev- tag.
    local function parts(text)
        local list = {}
        for number in text:gmatch("%d+") do table.insert(list, tonumber(number)) end
        return list
    end
    local current = installedTag()
    if tag == current then return false end
    local a, b = parts(tag), parts(current)
    for i = 1, math.max(#a, #b) do
        local x, y = a[i] or 0, b[i] or 0
        if x ~= y then
            if x > y then availableTag = tag end
            return x > y
        end
    end
    local newer = current:sub(1, 4) == "dev-" and tag:sub(1, 4) ~= "dev-"
    if newer then availableTag = tag end
    return newer
end

local function reboot()
    graphics.context().gpu.fill(1, 1, 160, 50, " ")
    renderer.multicast()
    require("computer").shutdown(true)
end
local windowButtons = {}
local function generateMenu()
    selector =
        activator(
        location.x,
        location.y,
        selectionBoxWidth,
        graphics.context().height - 5,
        "啟用",
        activate,
        modules,
        "可用",
        selector
    )
    deselector =
        activator(
        location.x + selectionBoxWidth + 1,
        location.y,
        selectionBoxWidth,
        graphics.context().height - 5,
        "停用",
        deactivate,
        processes,
        "啟用中",
        deselector
    )
    --Bottom buttons are laid out one after another by display width, so translated labels do not overlap.
    local buttonX = location.x
    local function bottomButton(label, onClick, args)
        gui.bigButton(buttonX, location.y + graphics.context().height - 5, label, onClick, args)
        buttonX = buttonX + gui.textWidth(label) + 2
    end
    bottomButton("執行", switchRunStatus)
    bottomButton("儲存", save)
    bottomButton("重新開機", reboot)
    bottomButton("命令列", interrupt)
    bottomButton(
        "設定",
        configScreen,
        {
            location.x + 2 * selectionBoxWidth + 2,
            location.y,
            graphics.context().width - (location.x + 2 * selectionBoxWidth + 2),
            graphics.context().height - 5,
            "Daedalus 設定",
            menu
        }
    )
    local version = require("nidas_version")
    local logoX = graphics.context().width - gui.smallLogoWidth(version)
    if updateAvailable() then
        --The logo now uses the bottom row too (credit line), so put the button left of the whole logo
        local updateLabel = "有可用更新！"
        gui.smallButton(logoX - 1 - (gui.textWidth(updateLabel) + 2), graphics.context().height, updateLabel, update)
    end
    gui.smallLogo(logoX, graphics.context().height - 4, version)
    addWindowButtons()
    component.gpu.fill(1, 1, 160, 50, " ")
    renderer.update()
end
menuVariable = generateMenu
local function main()
    if #processes > 0 and running then
        serverData = processes[1].func.update()
        for i = 2, #processes do
            local p = processes[i]
            processes[i].returnValue = p.func.update(serverData, table.unpack(p.args or {}))
        end
    end
    os.sleep()
end

local function update()
    load()
    generateMenu()
    if configurationData.autorun then
        switchRunStatus()
    end
    while not interrupted do
        main()
    end
end

return update
