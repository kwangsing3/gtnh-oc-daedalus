--顯示端（使用者定案：平板是可攜式顯示端）：只看面板與遠端補貨，不讀機器、電力，不當別台的上層主機。
--判斷：有 tablet 元件（OC 平板）或設定 enabledModules 的 displayOnly = true（setup-tablet 裝的會寫這個）。
--  displayMode.isDisplay()   是不是顯示端（開機時判斷一次，之後沿用）
--  displayMode.isTablet()    是不是 OC 平板（解析度改用 GPU 最大值：平板內建螢幕只算 1 格）
--  displayMode.lastPanel() / displayMode.setLastPanel(面板代號)   開機直接打開上次的面板
local component = require("component")
local settings = require("core.settings")

local displayMode = {}
local cachedDisplay, cachedTablet = nil, nil

function displayMode.isTablet()
    if cachedTablet == nil then
        local ok, available = pcall(component.isAvailable, "tablet")
        cachedTablet = ok and available and true or false
    end
    return cachedTablet
end

function displayMode.isDisplay()
    if cachedDisplay == nil then
        local ok, data = pcall(settings.load, "enabledModules", {})
        local flag = ok and type(data) == "table" and data.displayOnly == true
        cachedDisplay = flag or displayMode.isTablet()
    end
    return cachedDisplay
end

local panelFile = "displayPanel"
function displayMode.lastPanel()
    local ok, value = pcall(settings.loadText, panelFile)
    if ok and type(value) == "string" then
        value = value:match("^%s*(.-)%s*$")
        if value ~= "" then return value end
    end
    return nil
end

function displayMode.setLastPanel(id)
    if type(id) ~= "string" then return end
    pcall(settings.saveText, panelFile, id)
end

return displayMode
