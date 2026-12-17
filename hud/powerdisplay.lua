local settings = require("core.settings")
local computer = require("computer")
local colors = require("lib.graphics.colors")
local ar = require("lib.graphics.ar")
local parser = require("lib.utils.parser")
local time = require("lib.utils.time")
local screen = require("lib.utils.screen")
local states = require("server.entities.states")
local serialization = require("serialization")
local powerDisplay = {}

local hudObjects = {}

local function getNewTable(size, value)
    local array = {}
    for i = 1, size, 1 do
        array[i] = value
    end
    return array
end

local function getAverage(array)
    local sum = 0
    for i = 1, #array, 1 do
        sum = sum + array[i]
    end
    return sum / #array
end

local function updateMaxEU(value)
    settings.save("maxWireless", {maxCapacity = value})
end

local function getMaxEU()
    local maxValue = 10e5
    local data = settings.load("maxWireless", nil)
    if type(data) == "table" and tonumber(data.maxCapacity) then
        maxValue = tonumber(data.maxCapacity)
    end
    return maxValue
end

--輸入／輸出與淨流量的計算期間（秒）。以前用呼叫次數（100 次，原本假設每 tick 呼叫一次），
--改成每秒更新後依時間算；5 分、1 小時平均也改成依時間。
local updateInterval = 100
local rateSeconds = 5

--Rate and average tracking, one per power view ("All" or a source name), so switching views does not mix readings.
local function newEnergyData()
    return {
        intervalCounter = 1,
        readings = {},
        hourData = {intervalCounter = 1, readings = {}, average = 0, startTime = 0, endTime = 0},
        minuteData = {intervalCounter = 1, readings = {}, average = 0, startTime = 0, endTime = 0},
        startTime = 0,
        endTime = 0,
        updateInterval = updateInterval,
        energyPerTick = 0,
        offset = 0,
        highestInput = 1,
        highestOutput= -1,
        energyIn = getNewTable(updateInterval, 0),
        energyOut = getNewTable(updateInterval, 0),
        input = 0,
        output = 0,
        wirelessMode = false,
        currentEU = 0,
        maxEU = 1,
        percentage = 0,
        tick = 0
    }
end
local energyStates = {}

--眼鏡物件包一層：setText／setColor／setPosition／setAlpha／setVertex 的參數和上次一樣就不呼叫元件
--（每次都是元件呼叫；數字沒變的欄位不再送）。其他方法（getID 等）照原樣。
local cachedMethods = {setText = true, setColor = true, setPosition = true, setAlpha = true, setVertex = true}
local function cached(object)
    local last = {}
    return setmetatable({}, {__index = function(_, name)
        local method = object[name]
        if not cachedMethods[name] or method == nil then return method end
        return function(...)
            local args = table.pack(...)
            local key, parts = name, {}
            if name == "setVertex" then key = name .. tostring(args[1]) end
            for i = 1, args.n do parts[i] = tostring(args[i]) end
            local signature = table.concat(parts, ",")
            if last[key] == signature then return end
            last[key] = signature
            return method(...)
        end
    end})
end

local energyUnit = "EU"

function powerDisplay.changeColor(glasses, backgroundColor, primaryColor, accentColor)
    local graphics = require("lib.graphics.graphics")
    for i = 1, #hudObjects do
        if hudObjects[i] then
            if hudObjects[i].glasses ~= nil then
                if hudObjects[i].glasses.address == glasses then
                    if backgroundColor ~= nil then
                        for j = 1, #hudObjects[i].static do
                            hudObjects[i].static[j].setColor(screen.toRGB(backgroundColor))
                        end
                    end
                    if primaryColor ~= nil then
                        hudObjects[i].primaryColor = primaryColor
                        hudObjects[i].dynamic.energyBar.setColor(screen.toRGB(primaryColor))
                        hudObjects[i].dynamic.currentEU.setColor(screen.toRGB(primaryColor))
                    end
                    if accentColor ~= nil then
                        hudObjects[i].dynamic.maxEU.setColor(screen.toRGB(accentColor))
                        hudObjects[i].dynamic.percentage.setColor(screen.toRGB(accentColor))
                        hudObjects[i].dynamic.filltime.setColor(screen.toRGB(accentColor))
                    end
                end
            end
        end
    end
end
local wirelessMax = getMaxEU()
local cycleSeconds = 10 --How long each view stays on screen when a pair of glasses is set to "Cycle"

local function stateName(data)
    return data and data.state and data.state.name
end

--Updates the rate tracking of one view with its latest reading.
local function updateEnergy(e, data)
    --Wireless EU addition
    local wirelessEU = tonumber(data.wirelessEU) or 0
    if e.wirelessMode or wirelessEU > 10000000 then
        if not e.wirelessMode then
            e.maxEU = math.max(e.maxEU, wirelessMax)
        end
        e.wirelessMode = true
        e.currentEU = wirelessEU
        while e.currentEU > e.maxEU do
            e.maxEU = e.maxEU * 10
        end
        if e.maxEU > wirelessMax then
            wirelessMax = e.maxEU
            updateMaxEU(wirelessMax)
        end
    else
        e.currentEU = math.abs(math.floor(data.storedEU))
        e.maxEU = math.abs(math.floor(data.EUCapacity))
    end

    if e.maxEU <= 0 then e.maxEU = 1 end
    e.percentage = math.min(e.currentEU/e.maxEU, 1.0)
    if e.percentage >= 0.999 then
        e.currentEU = e.maxEU
        e.percentage = 1.0
    end

    e.tick = e.tick + 1
    if e.tick > 72100 then e.tick = 0 end
    --Update I/O (time based: every rateSeconds)
    local now = computer.uptime()
    if e.intervalCounter == 1 then
        e.startTime = now
        e.readings[1] = e.currentEU
        e.energyIn, e.energyOut = {}, {}
        e.intervalCounter = 2
    end
    table.insert(e.energyIn, tonumber(data.EUIn) or 0)
    table.insert(e.energyOut, tonumber(data.EUOut) or 0)
    if now - e.startTime >= rateSeconds then
        e.endTime = now
        e.readings[2] = e.currentEU

        e.input = getAverage(e.energyIn)
        e.output = getAverage(e.energyOut)

        local ticks = math.ceil((e.endTime - e.startTime) * 20)
        e.energyPerTick = math.floor((e.readings[2] - e.readings[1])/ticks)
        if e.energyPerTick >= 0 then
            if e.energyPerTick > e.highestInput then
                e.highestInput = e.energyPerTick
            end
        else
            if e.energyPerTick < e.highestOutput then
                e.highestOutput = e.energyPerTick
            end
        end
        e.intervalCounter = 1
    end
    e.offset = e.offset + 2
    if e.energyPerTick >= 0 then
        e.offset = e.offset + 10*(e.energyPerTick / e.highestInput)
    else
        e.offset = e.offset + 10*(e.energyPerTick / e.highestOutput)
    end

    --5 minute average
    if e.minuteData.intervalCounter == 1 then
        e.minuteData.startTime = computer.uptime()
        e.minuteData.readings[1] = e.currentEU
        e.minuteData.intervalCounter = e.minuteData.intervalCounter + 1
    end
    if now - e.minuteData.startTime >= 300 then
        e.minuteData.endTime = computer.uptime()
        e.minuteData.readings[2] = e.currentEU
        local ticks = math.ceil((e.minuteData.endTime - e.minuteData.startTime) * 20) + 1
        e.minuteData.average = ((e.minuteData.readings[2] - e.minuteData.readings[1])/ticks)
        
        e.minuteData.intervalCounter = 1
    end

    if e.hourData.intervalCounter == 1 then
        e.hourData.startTime = computer.uptime()
        e.hourData.readings[1] = e.currentEU
        e.hourData.intervalCounter = e.hourData.intervalCounter + 1
    end
    if now - e.hourData.startTime >= 3600 then
        e.hourData.endTime = computer.uptime()
        e.hourData.readings[2] = e.currentEU
        local ticks = math.ceil((e.hourData.endTime - e.hourData.startTime) * 20) + 1
        e.hourData.average = ((e.hourData.readings[2] - e.hourData.readings[1])/ticks)
        e.hourData.intervalCounter = 1
    end

end

--Views the glasses can show: "All" plus, on the main server, one per power source.
--power = {own = this computer's reading or nil, sources = list from server.getPowerSources() or nil, total = server.getPowerTotal()}
local function buildViews(power)
    local views, order = {}, {}
    if power.sources then
        local total = power.total
        local label = "全部（" .. total.sources .. " 台）"
        if total.staleSources > 0 then
            label = label .. " " .. total.staleSources .. " 台過時"
        end
        views.All = {data = total, label = label, stale = total.staleSources > 0}
        table.insert(order, "All")
        for _, source in ipairs(power.sources) do
            local label = source.name
            if source.stale then
                label = label .. " 過時（" .. math.floor(source.secondsAgo) .. " 秒前）"
            end
            views[source.name] = {data = source.status, label = label, stale = source.stale}
            table.insert(order, source.name)
        end
    elseif power.own then
        views.All = {data = power.own, label = "", stale = false}
        table.insert(order, "All")
    end
    return views, order
end

--Which view a pair of glasses shows: its setting, or the total when that source is not reporting.
local function pickView(setting, views, order)
    if setting == "Cycle" and #order > 0 then
        local index = math.floor(computer.uptime() / cycleSeconds) % #order + 1
        return order[index]
    end
    if setting and views[setting] then
        return setting
    end
    return "All"
end

--Scales: Small = 1, Normal = 2, Large = 3, Auto = 4x to 10x (Even)
--Glasses is a table of all glasses you want to dispaly the data on, with optional colour data.
--Glass table format {glassProxy, [{resolutionX, resolutionY}], [scale], [borderColor], [primaryColor], [accentColor], [compactMode], [powerSource]}
--powerSource: "All" (default), "Cycle" or a source name.
--Only the glass proxy is required, rest have default values.
function powerDisplay.widget(glasses, power)
    if power == nil then return end
    local views, order = buildViews(power)
    for key, view in pairs(views) do
        if view.data and stateName(view.data) ~= states.MISSING.name and view.data.storedEU then
            energyStates[key] = energyStates[key] or newEnergyData()
            updateEnergy(energyStates[key], view.data)
            energyStates[key].ready = true
        end
    end
    local sourceSettings = {}
    for i = 1, #glasses do
        if glasses[i][1] then
            sourceSettings[glasses[i][1].address] = glasses[i][8]
        end
    end

    if #hudObjects < #glasses then
        for i = 1, #glasses do
            if glasses[i][1] == nil then
                error("電力顯示必須提供眼鏡元件。")
            end
            table.insert(hudObjects,  {
                static          = {},
                dynamic         = {},
                glasses         = glasses[i][1],
                resolution      = glasses[i][2] or {2560, 1440},
                scale           = glasses[i][3] or 3,
                borderColor     = glasses[i][4] or colors.darkGray,
                primaryColor    = glasses[i][5] or colors.electricBlue,
                accentColor     = glasses[i][6] or colors.magenta,
                width           = 0,
                heigth          = 29,
                compactMode     = glasses[i][7] or false
            })
        end 
    end
    for i = 1, #hudObjects do
        local viewKey = hudObjects[i] and pickView(sourceSettings[hudObjects[i].glasses.address], views, order)
        local view = viewKey and views[viewKey]
        local energyData = viewKey and energyStates[viewKey]
        if hudObjects[i] and view and energyData and energyData.ready then
            local data = view.data
            local currentEU, maxEU, percentage = energyData.currentEU, energyData.maxEU, energyData.percentage
            if hudObjects[i].width == 0 then hudObjects[i].width = screen.size(hudObjects[i].resolution, hudObjects[i].scale)[1]/2 - 91 end
            local h = hudObjects[i].heigth
            local w = hudObjects[i].width
            local compact = (w < 250) or hudObjects[i].compactMode
            local x = 0
            local y = screen.size(hudObjects[i].resolution, hudObjects[i].scale)[2] - h
            local hProgress = math.ceil(h * 0.4)
            local energyBarLength = w-4-hProgress
            local hDivisor = 3
            local hIO = h-hProgress-2*hDivisor-1
            if #hudObjects[i].static == 0 and #hudObjects[i].glasses ~= nil then
                local borderColor = hudObjects[i].borderColor
                local primaryColor = hudObjects[i].primaryColor
                local accentColor = hudObjects[i].accentColor
                table.insert(hudObjects[i].static, ar.rectangle(hudObjects[i].glasses, {x, y}, w, h, borderColor, 0.6))
                table.insert(hudObjects[i].static, ar.rectangle(hudObjects[i].glasses, {x, y-2}, w, 5+hProgress, borderColor, 0.6))
                table.insert(hudObjects[i].static, ar.rectangle(hudObjects[i].glasses, {x, y-4}, w, 2, borderColor, 0.5))
                table.insert(hudObjects[i].static, ar.rectangle(hudObjects[i].glasses, {x, y-6}, w, 2, borderColor, 0.4))
                table.insert(hudObjects[i].static, ar.rectangle(hudObjects[i].glasses, {x, y-8}, w, 2, borderColor, 0.3))
                table.insert(hudObjects[i].static, ar.rectangle(hudObjects[i].glasses, {x, y-10}, w, 2, borderColor, 0.2))
                table.insert(hudObjects[i].static, ar.rectangle(hudObjects[i].glasses, {x, y}, w, hDivisor, borderColor))
                table.insert(hudObjects[i].static, ar.rectangle(hudObjects[i].glasses, {x, y+hDivisor+hProgress}, w, hDivisor, borderColor))
                table.insert(hudObjects[i].static, ar.rectangle(hudObjects[i].glasses, {x, y+h-1}, w, 1, borderColor))
                table.insert(hudObjects[i].static, ar.quad(hudObjects[i].glasses, {x, y+hDivisor}, {x, y+hDivisor+hProgress}, {x+3+hProgress, y+hDivisor+hProgress}, {x+3, y+hDivisor}, borderColor))
                table.insert(hudObjects[i].static, ar.quad(hudObjects[i].glasses, {x+w-1-hProgress, y+hDivisor}, {x+w-1, y+hDivisor+hProgress}, {x+w, y+hDivisor+hProgress}, {x+w, y+hDivisor}, borderColor))
                table.insert(hudObjects[i].static, ar.quad(hudObjects[i].glasses, {x, y+2*hDivisor+hProgress}, {x, y+2*hDivisor+hProgress+hIO}, {x+30+hIO, y+2*hDivisor+hProgress+hIO}, {x+30, y+2*hDivisor+hProgress}, borderColor))
                table.insert(hudObjects[i].static, ar.quad(hudObjects[i].glasses, {x+w-40-hIO, y+2*hDivisor+hProgress}, {x+w-40, y+2*hDivisor+hProgress+hIO}, {x+w, y+2*hDivisor+hProgress+hIO}, {x+w, y+2*hDivisor+hProgress}, borderColor))
                hudObjects[i].dynamic.energyBar = ar.quad(hudObjects[i].glasses, {x+3, y+hDivisor}, {x+3+hProgress, y+hDivisor+hProgress}, {x+3+hProgress, y+hDivisor+hProgress}, {x+3, y+hDivisor}, primaryColor)
                hudObjects[i].dynamic.currentEU = ar.text(hudObjects[i].glasses, "", {x+2, y-9}, primaryColor)
                hudObjects[i].dynamic.maxEU = ar.text(hudObjects[i].glasses, "", {x+w-90, y-9}, accentColor)
                hudObjects[i].dynamic.percentage = ar.text(hudObjects[i].glasses, "", {x+w/2-5, y-9}, accentColor)
                hudObjects[i].dynamic.wirelessEU = ar.text(hudObjects[i].glasses, "", {x+w/2-5 + 50, y-9}, primaryColor)
                hudObjects[i].dynamic.filltime = ar.text(hudObjects[i].glasses, "耗盡時間：", {x+30+hIO, y+2*hDivisor+hProgress+3}, accentColor, 0.7)
                hudObjects[i].dynamic.fillrate = ar.text(hudObjects[i].glasses, "", {x+w/2-10, y+2*hDivisor+hProgress+2}, borderColor)
                hudObjects[i].dynamic.input = ar.text(hudObjects[i].glasses, "", {x+w - 46, y+2*hDivisor+hProgress - 1}, primaryColor, 0.55)
                hudObjects[i].dynamic.output = ar.text(hudObjects[i].glasses, "", {x+w - 40, y+2*hDivisor+hProgress + 5}, accentColor, 0.55)
                hudObjects[i].dynamic.state = ar.text(hudObjects[i].glasses, "", {x+w-95, y+2*hDivisor+hProgress+2}, colors.red)
                --Which power source is shown (main server only); red when stale.
                hudObjects[i].dynamic.source = ar.text(hudObjects[i].glasses, "", {x+2, y-18}, primaryColor, 0.7)
                hudObjects[i].dynamic.fillIndicator = ar.quad(hudObjects[i].glasses, {x+3, y+hDivisor}, {x+3+hProgress, y+hDivisor+hProgress}, {x+3+hProgress, y+hDivisor+hProgress}, {x+3, y+hDivisor}, colors.golden, 0.7)
                if compact then
                    hudObjects[i].dynamic.state.setPosition(x+w/2-15, y+hDivisor+2)
                    hudObjects[i].dynamic.filltime.setPosition(x+hProgress, y+hDivisor+2)
                    hudObjects[i].dynamic.maxEU.setPosition(x+w-32, y-9)
                    hudObjects[i].dynamic.percentage.setPosition(x+w/2-10, y-9)
                end
                for name, object in pairs(hudObjects[i].dynamic) do
                    hudObjects[i].dynamic[name] = cached(object)
                end
            end
            hudObjects[i].dynamic.source.setText(view.label)
            if view.stale then
                hudObjects[i].dynamic.source.setColor(screen.toRGB(colors.red))
            else
                hudObjects[i].dynamic.source.setColor(screen.toRGB(hudObjects[i].primaryColor))
            end
            hudObjects[i].dynamic.energyBar.setVertex(3, x+3+hProgress+energyBarLength*percentage, y+hDivisor+hProgress)
            hudObjects[i].dynamic.energyBar.setVertex(4, x+3+energyBarLength*percentage, y+hDivisor)
            if compact then
                if currentEU > 9000000000000000000 then
                    hudObjects[i].dynamic.currentEU.setText(string.format("%.2e " .. energyUnit, currentEU))
                else
                    hudObjects[i].dynamic.currentEU.setText(parser.metricNumber(currentEU))
                end
            else
                if currentEU > 9000000000000000000 then
                    hudObjects[i].dynamic.currentEU.setText(string.format("%.2e " .. energyUnit, currentEU))
                else
                    hudObjects[i].dynamic.currentEU.setText(parser.splitNumber(currentEU).." "..energyUnit)
                end
            end

            if maxEU > 9000000000000000000 then
                hudObjects[i].dynamic.maxEU.setText(string.format("%.2e " .. energyUnit, maxEU))
                hudObjects[i].dynamic.maxEU.setPosition(x+w-60, y-9)
            else
                if compact then
                    hudObjects[i].dynamic.maxEU.setText(parser.metricNumber(maxEU))
                else
                    hudObjects[i].dynamic.maxEU.setText(parser.splitNumber(maxEU).." "..energyUnit)
                end
                if not compact then
                    hudObjects[i].dynamic.maxEU.setPosition(x+w-30-(4.5*#parser.splitNumber(maxEU)), y-9)
                end
            end
            --Show LSC EU if wireless mode (for every player)
            if energyData.wirelessMode then
                hudObjects[i].dynamic.wirelessEU.setText(parser.metricNumber(math.abs(math.floor(data.storedEU))).." "..energyUnit)
            end

            local hIOString = ""
            if compact then
                hIOString = parser.metricNumber(energyData.energyPerTick)
            else
                hIOString = parser.splitNumber(energyData.energyPerTick)
            end
            hudObjects[i].dynamic.fillrate.setPosition(x+w/2-18-(#hIOString*1.6), y+2*hDivisor+hProgress+2)
            if energyData.energyPerTick >= 0 then
                hudObjects[i].dynamic.fillrate.setText("+"..hIOString.." "..energyUnit.."/t") 
                hudObjects[i].dynamic.fillrate.setColor(screen.toRGB(colors.lime))
            else
                hudObjects[i].dynamic.fillrate.setText(hIOString.." "..energyUnit.."/t")
                hudObjects[i].dynamic.fillrate.setColor(screen.toRGB(colors.red))
            end

            if energyData.wirelessMode then
                if energyData.minuteData.average < 0 then
                    hudObjects[i].dynamic.input.setText("5m: " .. parser.metricNumber(energyData.minuteData.average) .. " " .. energyUnit.."/t")
                else
                    hudObjects[i].dynamic.input.setText("5m: +" .. parser.metricNumber(energyData.minuteData.average) .. " " .. energyUnit.."/t")
                end
                if energyData.hourData.average < 0 then
                    hudObjects[i].dynamic.output.setText("1h: " .. parser.metricNumber(energyData.hourData.average) .. " " .. energyUnit.."/t") 
                else
                    hudObjects[i].dynamic.output.setText("1h: +" .. parser.metricNumber(energyData.hourData.average) .. " " .. energyUnit.."/t") 
                end
            else
                hudObjects[i].dynamic.input.setText("+" .. parser.metricNumber(energyData.input) .. " " .. energyUnit.."/t")
                hudObjects[i].dynamic.output.setText("-" .. parser.metricNumber(energyData.output) .. " " .. energyUnit.."/t") 
            end

            local fillTimeString = ""
            local fillTime = 0
            if data.wirelessMode then
                hudObjects[i].dynamic.percentage.setText("")
            else
                if energyData.energyPerTick > 0 then
                    fillTime = math.floor((maxEU-currentEU)/(energyData.energyPerTick*20))
                    fillTimeString = "充滿：" .. time.format(math.abs(fillTime))
                elseif energyData.energyPerTick < 0 then
                    fillTime = math.floor((currentEU)/(energyData.energyPerTick*20))
                    fillTimeString = "耗盡：" .. time.format(math.abs(fillTime))
                else
                    fillTimeString = ""
                end
                if math.abs(fillTime) > 500000 or percentage < 0.05 then
                    hudObjects[i].dynamic.percentage.setPosition(x+w/2-20, y-9)
                    hudObjects[i].dynamic.percentage.setText(tostring(math.floor(percentage*10000000)/100000).."%")
                else
                    hudObjects[i].dynamic.percentage.setPosition(x+w/2-5, y-9)
                    hudObjects[i].dynamic.percentage.setText(parser.percentage(percentage))
                end
            end

            if stateName(data) == states.OFF.name then
                hudObjects[i].dynamic.state.setText("已停機")
            else
                if (tonumber(data.problems) or 0) > 0 then
                    hudObjects[i].dynamic.state.setText("需要維護")
                else
                    hudObjects[i].dynamic.state.setText("")
                end
            end
            if data.wirelessMode then
                hudObjects[i].dynamic.filltime.setText("")
            else
                hudObjects[i].dynamic.filltime.setText(fillTimeString)
            end
            local function moveForward(quad)
                if energyData.energyPerTick > 0 then
                    local remaining = math.min((x+w-hIO-6) - (x+3+energyBarLength*percentage), ((x+w-hIO-6 - x+3) / 8))
                    quad.setColor(screen.toRGB(colors.golden))
                    if energyData.offset < 102 then
                        local xOffset = remaining * (energyData.offset/100)
                        quad.setAlpha(0.9 - (energyData.offset/100.0))
                        quad.setVertex(1, x+energyBarLength*percentage + xOffset, y+hDivisor)
                        quad.setVertex(2, x+hProgress+energyBarLength*percentage + xOffset, y+hDivisor+hProgress)
                        quad.setVertex(3, x+hProgress+energyBarLength*percentage+3 + xOffset, y+hDivisor+hProgress)
                        quad.setVertex(4, x+energyBarLength*percentage+3 + xOffset, y+hDivisor)
                    end
                else
                    local remaining = math.min((x+3+energyBarLength*percentage), energyBarLength/8)
                    quad.setColor(screen.toRGB(colors.maroon))
                    if energyData.offset < 102 then
                        local xOffset = -remaining * (energyData.offset/100)
                        quad.setAlpha(0.9 - (energyData.offset/100.0))
                        quad.setVertex(1, x+energyBarLength*percentage + xOffset, y+hDivisor)
                        quad.setVertex(2, x+hProgress+energyBarLength*percentage + xOffset, y+hDivisor+hProgress)
                        quad.setVertex(3, x+hProgress+energyBarLength*percentage+3 + xOffset, y+hDivisor+hProgress)
                        quad.setVertex(4, x+energyBarLength*percentage+3 + xOffset, y+hDivisor)
                    end
                end
                if energyData.offset > 120 then
                    energyData.offset = 0
                end
            end
            --Charging indicator
            moveForward(hudObjects[i].dynamic.fillIndicator)
        end
    end
end

function powerDisplay.remove(glassAddress)
    for i = 1, #hudObjects do
        local hudObject = hudObjects[i]
        if hudObject then
            local glasses = hudObject.glasses
            if glasses ~= nil then
                if glasses.address == glassAddress then
                    for j = 1, #hudObjects[i].static do
                        hudObjects[i].glasses.removeObject(hudObjects[i].static[j].getID())
                    end
                    hudObjects[i].static = {}
                    for name, value in pairs(hudObjects[i].dynamic) do
                        hudObjects[i].glasses.removeObject(hudObjects[i].dynamic[name].getID())
                    end
                    hudObjects[i].dynamic = {}
                    hudObjects[i] = nil
                end
            end
        end
    end
end

return powerDisplay