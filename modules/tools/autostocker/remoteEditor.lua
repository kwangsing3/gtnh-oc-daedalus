-- 遠端補貨編輯頁（使用者定案：隨手補貨）：本機沒跑自動補貨也能開（子主機、平板這種顯示端），
-- 從「開始監控」的自動補貨面板點畫面後的「補貨編輯」進入。畫面就是補貨編輯頁（editor.lua）的遠端模式：
-- 只列有回報自動補貨的主機、只看那台的清單與樣板頁面、只送修改（modules/tools/autostocker/remote.lua），
-- 不碰 ME、不讀樣板、不搶下單權。主選單主迴圈呼叫 remoteEditor.tick()。每一步都包 pcall。
--   remoteEditor.open(onExit[, 主機])   remoteEditor.tick()   remoteEditor.isOpen()
local renderer = require("lib.graphics.renderer")
local remote = require("modules.tools.autostocker.remote")

local remoteEditor = {}
local windowName = "remoteStock"
local editor = nil
local onExit = nil
local hostsProblem = nil

local function close()
    if editor then pcall(editor.close) end
    pcall(renderer.switchWindow, "main")
    pcall(renderer.clearWindow, windowName)
    local callback = onExit
    onExit = nil
    if callback then
        local ok, message = pcall(callback)
        if not ok and tostring(message):find("interrupted") then error(message, 0) end
    end
end

local function hosts()
    local ok, list, problem = pcall(remote.hosts)
    if not ok then
        hostsProblem = "讀不到主機清單：" .. tostring(list)
        return {}
    end
    hostsProblem = problem
    return type(list) == "table" and list or {}
end

local function build()
    if editor ~= nil then return editor end
    editor = require("modules.tools.autostocker.editor")({
        remoteOnly = true,
        windowName = windowName,
        config = {},
        stockingLevels = function() return {} end,
        itemOptions = function() return {} end,
        listVersion = function() return nil end,
        setItem = function() end,
        deleteItem = function() end,
        setEnabled = function() end,
        reportData = function() return nil end,
        remoteHosts = hosts,
        hostsProblem = function() return hostsProblem end,
        sendRemote = function(host, change)
            if type(change) == "table" and change.search ~= nil then return remote.search(host, change) end
            return remote.send(host, change)
        end,
        searchResult = function(host) return remote.searchResult(host) end,
        craftablesList = function() return {} end,
        patternTypeIndex = function() return {} end,
        patternStatus = function() return {initialized = false, meMissing = {"先在上方選一台主機"}} end,
        startPatternLoad = function() end,
        namesEpoch = function() return 0 end,
        getLog = function() return {} end,
        getName = function() return nil end,
        back = close,
        openMonitor = function() end,
        drawStatus = nil
    })
    return editor
end

function remoteEditor.open(exitCallback, host)
    onExit = exitCallback
    local ok, message = pcall(function()
        build().open(host)
    end)
    if not ok then
        if tostring(message):find("interrupted") then error(message, 0) end
        close()
        error("補貨編輯打不開：" .. tostring(message), 0)
    end
end

function remoteEditor.isOpen()
    return editor ~= nil and editor.isOpen()
end

function remoteEditor.tick()
    if editor == nil or not editor.isOpen() then return end
    local ok, message = pcall(editor.tick)
    if not ok and tostring(message):find("interrupted") then error(message, 0) end
end

return remoteEditor
