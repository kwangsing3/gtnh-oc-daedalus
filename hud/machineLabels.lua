--AR 眼鏡：投影到每台機器上方的浮空標籤（機器資訊規格，2026-12-18 定案）。
--眼鏡畫面上不放任何卡，機器資訊只投影在機器上方：第 1 行 名稱＋狀態（狀態顏色），第 2 行 近 1 小時忙碌率與平均 EU/t。
--  machineLabels.update(terminals, list)
--    terminals = {{glasses = 眼鏡終端 proxy, address, origin = {x, y, z}, height, size}, ...}
--    list      = feed 的 machines（server/feed.lua：location、state、problems、active、stuck、h1、euH1……）
--  machineLabels.clear(address)   拿掉這副眼鏡終端畫的全部標籤
--OpenGlasses 的世界物件座標是相對於眼鏡終端方塊的，所以要知道終端的世界座標（HUD 設定頁手填）：
--標籤位置 = 機器座標 − 終端座標 + (0.5, 投影高度, 0.5)。沒有座標的機器不畫。
--每個標籤只在文字、位置變了時才呼叫 setText／set3DPos；機器不見了就移除。所有眼鏡呼叫都包 pcall。
local machinePanel = require("lib.graphics.machinePanel")

local machineLabels = {}

local drawn = {} --[終端位址] = {[機器位址] = {lines = {物件, 物件}, texts = {}, pos = "x,y,z", key}}

local function RGB(hex)
    return ((hex >> 16) & 0xFF) / 255.0, ((hex >> 8) & 0xFF) / 255.0, (hex & 0xFF) / 255.0
end

local function location(m)
    local l = type(m) == "table" and m.location or nil
    if type(l) ~= "table" then return nil end
    local x, y, z = tonumber(l[1] or l.x), tonumber(l[2] or l.y), tonumber(l[3] or l.z)
    if x and y and z then return x, y, z end
    return nil
end

local function pct(value)
    value = tonumber(value)
    if value == nil then return "--" end
    if value > 1 then value = value / 100 end
    return math.floor(value * 100 + 0.5) .. "%"
end

local function removeLabel(glasses, label)
    for _, object in ipairs(label.lines or {}) do
        pcall(function() glasses.removeObject(object.getID()) end)
    end
end

function machineLabels.clear(address)
    drawn[address] = nil
end

local function texts(m)
    local status, color = machinePanel.describe(m)
    local eu = machinePanel.formatEU(tonumber(m.euH1) or tonumber(m.eu10))
    local first = tostring(m.name or "?") .. "  " .. status
    local second = "忙碌 " .. pct(tonumber(m.h1) or tonumber(m.m10)) .. "  " .. (eu and (eu .. " EU/t") or "-- EU/t")
    return {{first, color}, {second, 0xFFFFFF}}
end

local function updateTerminal(terminal, list)
    local glasses = terminal.glasses
    local origin = terminal.origin
    local mine = drawn[terminal.address] or {}
    drawn[terminal.address] = mine
    local scale = math.max(1, tonumber(terminal.size) or 10) / 100
    local height = tonumber(terminal.height) or 2
    local spacing = scale * 3 --兩行的間距（方塊），未在遊戲內核對
    local seen = {}
    for _, m in ipairs(list) do
        local x, y, z = location(m)
        if x and m.address then
            local key = tostring(m.address) .. "@" .. tostring(m.source)
            seen[key] = true
            local label = mine[key]
            if label == nil then
                label = {lines = {}, texts = {}}
                mine[key] = label
            end
            local px, py, pz = x - origin[1] + 0.5, y - origin[2] + height, z - origin[3] + 0.5
            local pos = px .. "," .. py .. "," .. pz .. "," .. scale
            local lines = texts(m)
            for i, line in ipairs(lines) do
                local object = label.lines[i]
                if object == nil then
                    local ok, created = pcall(glasses.addFloatingText)
                    if ok and created then
                        object = created
                        label.lines[i] = object
                        pcall(object.setAlpha, 1)
                    end
                end
                if object then
                    local text = line[1] .. "|" .. line[2]
                    if label.texts[i] ~= text then
                        label.texts[i] = text
                        pcall(object.setText, line[1])
                        pcall(object.setColor, RGB(line[2]))
                    end
                    if label.pos ~= pos then
                        pcall(object.setScale, scale)
                        pcall(object.set3DPos, px, py - (i - 1) * spacing, pz)
                    end
                end
            end
            label.pos = pos
        end
    end
    for key, label in pairs(mine) do
        if not seen[key] then
            removeLabel(glasses, label)
            mine[key] = nil
        end
    end
end

function machineLabels.update(terminals, list)
    list = type(list) == "table" and list or {}
    for _, terminal in ipairs(terminals or {}) do
        if terminal.glasses and type(terminal.origin) == "table" then
            local ok, message = pcall(updateTerminal, terminal, list)
            if not ok and tostring(message):find("interrupted") then error(message, 0) end
        end
    end
end

return machineLabels
