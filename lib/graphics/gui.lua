local graphics = require("lib.graphics.graphics")
local colors    = require("lib.graphics.colors")
local event = require("event")
local uc = require("unicode")
local renderer = require("lib.graphics.renderer")
local parser = require("lib.utils.parser")
local gui = {}

local borderColor = colors.gray
local primaryColor = colors.electricBlue
local accentColor = colors.magenta

function gui.setColors(primary, accent, border)
    primaryColor = primary or colors.electricBlue
    accentColor = accent or colors.magenta
    borderColor = border or colors.gray
end

function gui.borderColor() return borderColor end
--Background of everything clickable (gui.smallButton, the menu's list status): one style, so a button
--looks like a button (使用者要求). The rest of the graphics library draws on black.
gui.buttonBackground = 0x333333
function gui.primaryColor() return primaryColor end
function gui.accentColor() return accentColor end

--Display width in screen cells. CJK characters take 2 cells and 3 bytes in UTF-8, so #text is wrong for them.
local function textWidth(text)
    return uc.wlen(tostring(text))
end
gui.textWidth = textWidth

--Cuts text so it takes at most maxWidth screen cells, without splitting a multi-byte character.
local function truncate(text, maxWidth)
    text = tostring(text)
    if maxWidth < 0 then maxWidth = 0 end
    if textWidth(text) <= maxWidth then return text end
    local result = ""
    for i = 1, uc.len(text) do
        local char = uc.sub(text, i, i)
        if textWidth(result .. char) > maxWidth then break end
        result = result .. char
    end
    return result
end
gui.truncate = truncate

--Stored values stay in English (e.g. "None"); only the text shown on screen is translated.
local valueLabels = {
    None = "無"
}
function gui.displayValue(value)
    if value == nil then return value end
    return valueLabels[value] or value
end

local colorLabels = {
    red = "紅", lime = "萊姆綠", blue = "藍", magenta = "洋紅", yellow = "黃", cyan = "青",
    greenYellow = "黃綠", green = "綠", darkOliveGreen = "暗橄欖綠", indigo = "靛", purple = "紫",
    electricBlue = "電光藍", dodgerBlue = "道奇藍", steelBlue = "鋼藍", darkSlateBlue = "暗岩藍",
    midnightBlue = "午夜藍", darkBlue = "深藍", darkOrange = "暗橙", rosyBrown = "玫瑰褐",
    golden = "金", maroon = "栗紅", black = "黑", white = "白", gray = "灰", lightGray = "淺灰",
    darkGray = "深灰", darkSlateGrey = "暗岩灰"
}
--Translated name of a color from lib.graphics.colors; the color keys themselves are not changed.
function gui.colorLabel(name)
    if name == nil then return nil end
    return colorLabels[name] or name
end

--Creates a bounded 3-tall button.
--  text = Text to display on button
--  onClick = Function to call when button is pressed
--  args = Arguments to pass to the button
--  [width] = Optional width to force the button to be a certain width. Defaults to the length of the text + 2
function gui.bigButton(x, y, text, onClick, args, width, suppressFlash)
    width = width or textWidth(text)+2
    local gpu = graphics.context().gpu
    local page = renderer.createObject(x, y, width, 3, true)
    gpu.setActiveBuffer(page)
    local top = "╭"
    local middle = "│"
    local bottom = "╰"
    for i = 1, width-2 do
        top = top .. "─"
        middle = middle .. " "
        bottom = bottom .. "─"
    end
    top = top .. "╮"
    middle = middle .. "│"
    bottom = bottom .. "╯"
    graphics.outline(1, 1, {top, middle, bottom}, primaryColor)
    graphics.text(math.floor(width/2 - textWidth(text)/2 + 1), 3, text, accentColor)
    local function flash()
        graphics.outline(x, y*2-1, {top, middle, bottom}, accentColor)
        graphics.text(math.floor(x+width/2 - textWidth(text)/2), y*2+1, text, accentColor)
        local function done()
            gpu.bitblt(0, x, y, width, 3, page, 1, 1)
        end
        if not suppressFlash then event.timer(0.3, done, 1) end
    end
    renderer.setClickable(page, {flash, onClick}, args, {x, y}, {x+width, y+3})
    gpu.setActiveBuffer(0)
    return page
end

--Creates a small, 1-tall button.
--  text = Text to display on button
--  onClick = Function to call when button is pressed
--  args = Arguments to pass to the button
--  [width] = Optional width to force the button to be a certain width. Defaults to the length of the text + 2
function gui.smallButton(x, y, text, onClick, args, width, color, leftAlign)
    color = color or primaryColor
    text = tostring(text)
    if width then
        --Keep the label inside the button (2 cells of padding), e.g. long item or fluid names in lists.
        text = truncate(text, width-2)
    end
    width = width or textWidth(text)+2
    leftAlign = leftAlign or false
    local gpu = graphics.context().gpu
    local page = renderer.createObject(x, y, width, 1, true)
    gpu.setActiveBuffer(page)
    gpu.setBackground(gui.buttonBackground)
    gpu.fill(1, 1, width, 1, " ")
    if leftAlign then
        graphics.text(2, 1, text, color)
    else
        graphics.text(math.ceil(width/2 - textWidth(text)/2 + 1), 1, text, color)
    end
    gpu.setBackground(0x000000)
    renderer.setClickable(page, onClick, args, {x, y}, {x+width, y+1})
    gpu.setActiveBuffer(0)
    return page
end

--Creates a rectangular frame, starting from x, y and going to x+width, y+height
function gui.listFrame(x, y, width, height, title)
    local gpu = graphics.context().gpu
    local page = renderer.createObject(x, y, width, height)
    local top = "╭"
    local middle = "│"
    local bottom = "╰"
    for i = 1, width-2 do
        top = top .. "─"
        middle = middle .. " "
        bottom = bottom .. "─"
    end
    top = top .. "╮"
    middle = middle .. "│"
    bottom = bottom .. "╯"
    local borders = {top, bottom}
    for i = 1, height-2 do table.insert(borders, 2, middle) end
    gpu.setActiveBuffer(page)
    graphics.outline(1, 1, borders, borderColor)
    if title ~= nil then
        graphics.text(math.ceil(1+width/2-textWidth(title)/2), 3, title, borderColor)
    end
    gpu.setActiveBuffer(0)
    return page
end

--Creates a list of multiple small buttons at x, y, with borders.
--Buttons are passed as a table of tables:
--Each button is of the form {name = "Name", func = functionToCall, args = argsToPass}
--  [spacing] = Optional rows per button (default 1 = buttons on consecutive rows, 2 = one empty row between them)
function gui.multiButtonList(x, y, buttons, width, height, title, color, leftAlign, spacing)
    leftAlign = leftAlign or false
    spacing = spacing or 1
    color = color or primaryColor
    local pages = {}
    table.insert(pages, gui.listFrame(x, y, width, height, title))
    local titleOffset = 0
    if title ~= nil then titleOffset = 1 end
    for i = 0, #buttons-1 do
        if leftAlign then
            table.insert(pages, gui.smallButton(x+1, y+i*spacing+1+titleOffset, buttons[i+1].name, buttons[i+1].func, buttons[i+1].args, width-2, color, true))
        else
            table.insert(pages, gui.smallButton(x+1, y+i*spacing+1+titleOffset, buttons[i+1].name, buttons[i+1].func, buttons[i+1].args, width-2, color))
        end
    end
    return pages
end

--Creates an undecorated text input box at x, y, with optional max width.
--The start value of the text box is passed in startValue.
--Returns the value inserted when pressing ENTER, or nil if focus is lost (touch signal not in box).
function gui.textInput(x, y, maxWidth, startValue)
    x = x or 1
    y = y or 1
    maxWidth = maxWidth or 15
    startValue = startValue or ""
    local returnString = startValue
    graphics.rectangle(x, -1+2*y, maxWidth, 2, colors.black)
    graphics.text(x, -1+2*y, returnString.."_", accentColor)
    local value = 0
    local function checkExit(_, _, X, Y)
        if X < x or X > x+maxWidth or Y ~= y then
            value = -1
        end
    end
    local focusListener = event.listen("touch", checkExit)
    while value ~= 13 and value ~= -1 and value ~= 9 do
        --key_down 的字元碼可以是中文（Unicode）；貼上（clipboard，例如中文名稱）整段加進去。
        local signal, _, key = event.pull(0.05)
        if signal == "clipboard" and type(key) == "string" then
            for _, char in ipairs((function()
                local chars = {}
                for i = 1, uc.len(key) do chars[#chars + 1] = uc.sub(key, i, i) end
                return chars
            end)()) do
                if char:byte() >= 32 and textWidth(returnString .. char) <= maxWidth then returnString = returnString .. char end
            end
            key = 0
        elseif signal ~= "key_down" then
            key = nil
        end
        if key ~= nil then
            value = key
            if textWidth(returnString) < maxWidth then
                if key >= 32 and key ~= 127 and textWidth(returnString .. uc.char(key)) <= maxWidth then
                    returnString = returnString..uc.char(key)
                end
            end
            if key == 8 then
                returnString = uc.sub(returnString, 1, -2)
            end
            local padded = returnString
            if textWidth(returnString) ~= maxWidth then
                padded = returnString.."_"
                for i = 2, maxWidth-textWidth(returnString)+1 do padded = padded.." " end
            end
            graphics.text(x, -1+2*y, padded, accentColor)
        end
        renderer.multicast()
    end
    event.cancel(focusListener)
    if value == 9 then
        event.push("touch", _, x, y+1)
    end
    local padded = returnString
    for i = 1, maxWidth-textWidth(padded)+1 do padded = padded.." " end
    graphics.text(x, -1+2*y, padded, primaryColor)
    renderer.multicast()
    return returnString
end

local function split(string, sep)
    if sep == nil then sep = "%s" end
    local words = {}
    for str in string.gmatch(string, "([^"..sep.."]+)") do
        table.insert(words, str)
    end
    return words
end

--Splits text into wrap units: runs of ASCII non-space characters stay together as one word,
--every other character (e.g. CJK) is its own unit, and spaces are kept as " " units.
local function wrapTokens(text)
    local tokens = {}
    local word = ""
    for i = 1, uc.len(text) do
        local char = uc.sub(text, i, i)
        if char == " " then
            if word ~= "" then table.insert(tokens, word); word = "" end
            table.insert(tokens, " ")
        elseif #char == 1 then
            word = word .. char
        else
            if word ~= "" then table.insert(tokens, word); word = "" end
            table.insert(tokens, char)
        end
    end
    if word ~= "" then table.insert(tokens, word) end
    return tokens
end

--Wraps text into lines that each take less than width screen cells; every line starts with one space.
function gui.wrapText(text, width)
    local tokens = wrapTokens(text or "")
    local lines = {}
    local line = " "
    for i = 1, #tokens do
        local token = tokens[i]
        if textWidth(line) + textWidth(token) < width then
            line = line .. token
        elseif token ~= " " then
            table.insert(lines, line)
            line = " " .. token
        end
    end
    if textWidth(line) > 1 then
        table.insert(lines, line)
    end
    return lines
end

--Creates a bounded text box that wraps the text.
function gui.wrappedTextBox(x, y, width, height, text, title)
    local page = gui.listFrame(x, y, width, height, title)
    local gpu = graphics.context().gpu
    local lines = gui.wrapText(text, width-2)
    gpu.setActiveBuffer(page)
    for i = 1, #lines do
        graphics.text(2, 5+i*2, lines[i])
    end
    gpu.setActiveBuffer(0)
    return page
end

function gui.configMenu(x, y, width, height, title, data)
    local page = gui.listFrame(x, y, width, height, title)
    return page
end

--Creates an undecorated number input box at x, y, with optional max width.
--The start value of the number box is passed in startValue. Defaults to 0.
--The number can either expand right or left, depending on startLeft. True = Number grows to the right, False = Number grows to the left. Defaults to false.
--Returns the value inserted when pressing ENTER or TAB, or when focus is lost (touch outside the box): the
--number typed so far is kept (使用者要求：點別處就套用). While typing, other clicks are not handled; the
--click that ends typing is pushed again afterwards, so a button clicked right away (e.g. 加入補貨清單)
--sees the new value.
function gui.numberInput(x, y, maxWidth, startValue, startLeft, delim, minValue, maxValue)
    x = x or 1
    y = y or 1
    maxWidth = maxWidth or 15
    startValue = startValue or 0
    startLeft = startLeft or false
    delim = delim or " "
    local number = startValue
    local padded = parser.splitNumber(tonumber(number), delim)
    if startLeft then
        padded = padded.."_"
        for i = 1, maxWidth-#padded do padded = padded.." " end
    else
        for i = 1, maxWidth-#padded do padded = " "..padded end
        padded = padded.."_"
    end
    graphics.text(x, -1+2*y, padded, accentColor)
    renderer.multicast()
    local value = 0
    local pendingTouch = nil
    local function checkExit(_, screen, X, Y, button, player)
        if X < x or X > x+maxWidth or Y ~= y then
            value = -1
            pendingTouch = {screen, X, Y, button, player}
        end
    end
    local wasFocused = renderer.focused()
    renderer.setFocus()
    local focusListener = event.listen("touch", checkExit)
    while value ~= 13 and value ~= -1 and value ~= 9 do
        local _, _, key, _, _ = event.pull(0.05, "key_down")
        if key ~= nil then
            value = key
            if #parser.splitNumber(tonumber(number), delim) < maxWidth then
                if (key >= 48 and key <= 57) or key == 45 then
                    if key == 45 then
                        number = -number
                    else
                        number = tonumber(tostring(number)..uc.char(key))
                    end
                end
            end
            if key == 8 then
                if number > 9 or number < -9 then
                    number = tonumber(tostring(number):sub(1, -2))
                else
                    number = 0
                end
            end
            padded = parser.splitNumber(tonumber(number), delim)
            if #padded ~= maxWidth then
                if startLeft then
                    padded = padded.."_"
                    for i = 1, maxWidth-#padded do padded = padded.." " end
                else
                    for i = 1, maxWidth-#padded do padded = " "..padded end
                    padded = padded.."_"
                end
            end
            graphics.text(x, -1+2*y, padded, accentColor)
        end
        renderer.multicast()
    end
    event.cancel(focusListener)
    if not wasFocused then renderer.leaveFocus() end
    if value == -1 then
        value = 13 --點別處：照 Enter 套用
        if pendingTouch then event.push("touch", table.unpack(pendingTouch, 1, 5)) end
    end
    if value == 13 or value == 9 then
        padded = parser.splitNumber(tonumber(number), delim)
        if not startLeft then
            for i = 1, maxWidth-#padded do padded = " "..padded end
        end
        graphics.text(x, -1+2*y, padded.." ", primaryColor)
        renderer.multicast()
        if value == 9 then
            event.push("touch", _, x, y+1)
        end
        if minValue and number < minValue then return minValue end
        if maxValue and number > maxValue then return maxValue end
        return number
    else
        padded = parser.splitNumber(tonumber(startValue),delim)
        if not startLeft then
            for i = 1, maxWidth-#padded do padded = " "..padded end
        end
        graphics.text(x, -1+2*y, padded.." ", primaryColor)
        renderer.multicast()
        return nil
    end
end

local function compareColors(a,b)
    return a[2] < b[2]
  end
--Color selection return the color value that was selected, or nil if click was not in the box.
function gui.colorSelection(x, y, colorList)
    local context = graphics.context()
    local maxX = context.width
    local maxY = context.height
    local gpu = context.gpu
    local colorTable = {}
    local longestName = 0
    if x < 0 then
        x = renderer.getX()
    end
    if y < 0 then
        y = renderer.getY()
    end
    x, y = math.floor(x), math.floor(y)
    for name, value in pairs(colorList) do
        if type(name) == "string" then
            local label = gui.colorLabel(name)
            if textWidth(label) > longestName then longestName = textWidth(label) end
            table.insert(colorTable, {label, value})
        end
    end
    table.sort(colorTable, compareColors)
    local height = #colorTable + 4
    if maxX <= (x+longestName+5) then x = maxX-(longestName+4) end
    if maxY <= (y+height) then y = maxY-(height-1) end
    local page = gpu.allocateBuffer(longestName+5, height)
    gpu.setActiveBuffer(page)
    graphics.rectangle(1, 1, 5+longestName, 6+2*#colorTable, borderColor)
    graphics.rectangle(5, 3, longestName, 2+2*#colorTable, colors.black)
    graphics.text(5, 3, "自訂")
    for i = 1, #colorTable do
        graphics.text(5, 3+2*i, colorTable[i][1], colorTable[i][2])
        graphics.rectangle(2, 3+2*i, 2, 2, colorTable[i][2])
    end
    gpu.setActiveBuffer(0)
    local background = gpu.allocateBuffer(longestName+5, height)
    --Save exactly the screen area the popup will cover, so closing it restores what was underneath.
    gpu.bitblt(background, 1, 1, longestName+5, height, 0, x, y)
    gpu.bitblt(0, x, y, longestName+5, height, page, 1, 1)
    renderer.setFocus()
    renderer.multicast()
    local _, _, touchX, touchY, button, _ = event.pull(_, "touch")
    local customColor = nil
    if touchY == y + 1 then
        customColor = gui.textInput(x+4, y+1, 8, "0x")
    end
    renderer.leaveFocus()
    gpu.bitblt(0, x, y, longestName+5, height, background, 1, 1)
    renderer.multicast()
    gpu.freeBuffer(page)
    gpu.freeBuffer(background)
    if touchX > x and touchX < x+longestName+4 and touchY > y and touchY < y+height then
        if touchY == y + 1 then
            if customColor ~= nil then
                return tonumber(customColor), "自訂", longestName
            else
                return nil
            end
        end
        return colorTable[touchY-y-1][2], colorTable[touchY-y-1][1], longestName
    else
        return nil
    end
end

--There are two drop-down menus: Color selection and arbitrary list
--These have prioritized click capture and are rendered without the need to call renderer.update(), and are removed as soon as the screen is clicked.

--Arbitrary list returns the value of the object that was clicked, or calls the function assigned with predeteremined arguments.
--
--To use the arbitrary list, you need to provide it with objects in the following format:
--dropDownChoices = {
--        {
--            displayName = "Name on the dropdown menu"),
--            value = theFunctionToCall or "Value to return"
--            args = {arg1, arg2, arg3, ...} or nil
--        },
--        {
--            displayName = "Name on the dropdown menu"),
--            value = theFunctionToCall or "Value to return"
--            args = {arg1, arg2, arg3, ...} or nil
--        }
--    }
--The drop-down menu is then created as follows:
--gui.selectionMenu(x, y, dropDownChoices)
function gui.selectionBox(x, y, choices)
    local context = graphics.context()
    local maxX = context.width
    local maxY = context.height
    local gpu = context.gpu
    local longestName = 0
    if type(x) == "function" then
        x = x()
    end
    if type(y) == "function" then
        y = y()
    end
    x, y = math.floor(x), math.floor(y)

    for i = 1, #choices do
        if textWidth(choices[i].displayName) > longestName then longestName = textWidth(choices[i].displayName) end
    end
    longestName = longestName + 2
    local height = #choices + 2
    if maxX <= (x+longestName+5) then x = maxX-(longestName+4) end
    if maxY <= (y+height) then y = maxY-(height-1) end
    local page = gpu.allocateBuffer(longestName+2, height)
    gpu.setActiveBuffer(page)
    graphics.rectangle(1, 1, 2+longestName, 1, borderColor)
    graphics.rectangle(1, 4+2*#choices, 2+longestName, 1, borderColor)
    graphics.rectangle(1, 1, 1, 4+2*#choices, borderColor)
    graphics.rectangle(2+longestName, 1, 1, 4+2*#choices, borderColor)
    graphics.rectangle(2, 3, longestName, 2*#choices, colors.black)
    for i = 1, #choices do
        graphics.text(3, 1+2*i, choices[i].displayName, choices[i].color or accentColor) --color：例如沒資料的面板用灰字
    end
    gpu.setActiveBuffer(0)
    local background = gpu.allocateBuffer(longestName+2, height)
    --Save exactly the screen area the popup will cover, so closing it restores what was underneath.
    gpu.bitblt(background, 1, 1, longestName+2, height, 0, x, y)
    gpu.bitblt(0, x, y, longestName+2, height, page, 1, 1)
    renderer.multicast()
    renderer.setFocus()
    local _, _, touchX, touchY, button, _ = event.pull(_, "touch")
    renderer.leaveFocus()
    gpu.bitblt(0, x, y, longestName+2, height, background, 1, 1)
    gpu.freeBuffer(page)
    gpu.freeBuffer(background)
    renderer.multicast()
    if touchX > x and touchX < x+longestName and touchY > y and touchY < y+height-1 then
        if type(choices[touchY-y].value) == "function" then
            choices[touchY-y].value(table.unpack(choices[touchY-y].args))
        else
            return choices[touchY-y].value
        end
    else
        return nil
    end
end

local function setTextAttribute(x, y, tableToModify, tableValue, attribute, maxLength)
    maxLength = maxLength or 50
    local startValue = ""
    if tableValue ~= nil then
        startValue = tableToModify[tableValue][attribute] or "None"
    else
        startValue = tableToModify[attribute] or "None"
    end
    local value = gui.textInput(x, y, maxLength, startValue)
    if value ~= nil then
        if tableValue ~= nil then
            tableToModify[tableValue][attribute] = value
        else
            tableToModify[attribute] = value
        end
    end
end
local function setNumberAttribute(x, y, tableToModify, tableValue, attribute, minValue, maxValue, maxLength)
    maxLength = maxLength or 50
    local startValue = 0
    if tableValue ~= nil then
        startValue = tableToModify[tableValue][attribute] or 0
    else
        startValue = tableToModify[attribute] or 0
    end
    local value = gui.numberInput(x, y, maxLength, startValue, true, "", minValue, maxValue)
    if value ~= nil then
        if tableValue ~= nil then
            tableToModify[tableValue][attribute] = value
        else
            tableToModify[attribute] = value
        end
    end
end

local function setColorAttribute(x, y, tableToModify, tableValue, attribute)
    local value, name, longest = gui.colorSelection(x, y, colors)
    if value ~= nil then
        if tableValue ~= nil then
            tableToModify[tableValue][attribute] = value
            for i = 1, longest-textWidth(name) do name = name .. " " end
        else
            tableToModify[attribute] = value
            for i = 1, longest-textWidth(name) do name = name .. " " end
        end
        local gpu = graphics.context().gpu
        gpu.setBackground(gui.buttonBackground)
        graphics.text(x, 2*y-1, name, value)
        gpu.setBackground(0x000000)
    end
end

local function setBooleanAttribute(x, y, tableToModify, tableValue, attribute)
    local startValue = false
    if tableValue ~= nil then
        startValue = tableToModify[tableValue][attribute] or false
    else
        startValue = tableToModify[attribute] or false
    end
    local value = not startValue
    local color = borderColor
    local displayName = ""
    if value then displayName = "啟用"; color = primaryColor else displayName = "停用" end
    local gpu = graphics.context().gpu
    gpu.setBackground(gui.buttonBackground)
    graphics.text(x, y*2-1, displayName, color)
    gpu.setBackground(0x000000)
    renderer.multicast()
    if value ~= nil then
        if tableValue ~= nil then
            tableToModify[tableValue][attribute] = value
        else
            tableToModify[attribute] = value
        end
    end
end

local function setComponentAttribute(x, y, tableToModify, tableValue, attribute, componentType, nameTable)
    local startValue = ""
    if type(componentType) == "string" then componentType = {componentType} end
    if tableValue ~= nil then
        startValue = tableToModify[tableValue][attribute] or "None"
    else
        startValue = tableToModify[attribute] or "None"
    end
    local function contains(type)
        for i = 1, #componentType do
            if componentType[i] == type then return true end
        end
        return false
    end
    local components = {}
    for address, component in require("component").list() do
        if contains(component) then
            local displayName = address
            if nameTable ~= nil then
                if nameTable[address] ~= nil then
                    displayName = nameTable[address].name or displayName
                end
            end
            table.insert(components,
            {displayName = displayName,
            value = address,
            args = nil})
        end
    end
    table.insert(components,
    {displayName = gui.displayValue("None"),
    value = "None",
    args = nil})
    local value = gui.selectionBox(x+2, y, components)
    if value ~= nil then
        if tableValue ~= nil then
            if value == "None" then tableToModify[tableValue][attribute] = nil end
            tableToModify[tableValue][attribute] = value
            graphics.context().gpu.setBackground(gui.buttonBackground)
            graphics.text(x, y*2-1, gui.displayValue(value), primaryColor)
            graphics.context().gpu.setBackground(0x000000)
        else
            if value == "None" then tableToModify[attribute] = nil end
            tableToModify[attribute] = value
            graphics.context().gpu.setBackground(gui.buttonBackground)
            graphics.text(x, y*2-1, gui.displayValue(value), primaryColor)
            graphics.context().gpu.setBackground(0x000000)
        end
    end
end

--Creates a named list of attributes to change, given in attributeData in the format {name="Name", attribute="attr", type="string|number"}
--The attributes to modify should be on the third level of a list: dataTable.dataValue.attribute
--If dataValue is nil, then the main dataTable.attribute is modified instead.
function gui.multiAttributeList(x, y, page, pageTable, attributeData, dataTable, dataValue, maxLength)
    maxLength = maxLength or 20
    dataValue = dataValue or nil
    local longestAttribute = 0
    for i = 1, #attributeData do
        if textWidth(attributeData[i].name) > longestAttribute then longestAttribute = textWidth(attributeData[i].name) end
    end
    for i = 1, #attributeData do
        local attribute = attributeData[i].attribute
        local name = attributeData[i].name
        local type = attributeData[i].type
        local displayName = ""
        if dataValue ~= nil then displayName = dataTable[dataValue][attribute] else displayName = dataTable[attribute] end
        graphics.context().gpu.setActiveBuffer(page)
        graphics.text(3, 2*y+2*i-1, name)
        if type == "string" then
            table.insert(pageTable, gui.smallButton(x+longestAttribute, y+i, gui.displayValue(displayName or attributeData[i].defaultValue or "None"), setTextAttribute, {x+longestAttribute+1, y+i, dataTable, dataValue, attribute, maxLength}, maxLength, nil, true))
        elseif type == "number" then
            table.insert(pageTable, gui.smallButton(x+longestAttribute, y+i, gui.displayValue(displayName or attributeData[i].defaultValue or "None"), setNumberAttribute, {x+longestAttribute+1, y+i, dataTable, dataValue, attribute, attributeData[i].minValue, attributeData[i].maxValue, maxLength}))
        elseif type == "color" then
            table.insert(pageTable, gui.smallButton(x+longestAttribute, y+i, gui.colorLabel(colors[displayName]) or "自訂", setColorAttribute,
            {x+longestAttribute+1, y+i, dataTable, dataValue, attribute}, _, displayName or attributeData[i].defaultValue))
        elseif type == "boolean" then
            local color = borderColor
            if displayName then displayName = "啟用"; color = primaryColor else displayName = "停用" end
            table.insert(pageTable, gui.smallButton(x+longestAttribute, y+i, displayName, setBooleanAttribute, {x+longestAttribute+1, y+i, dataTable, dataValue, attribute, attributeData[i].defaultValue}, _, color))
        elseif type == "header" then --Do nothing
        elseif type == "component" then
            table.insert(pageTable, gui.smallButton(x+longestAttribute, y+i, gui.displayValue(displayName or attributeData[i].defaultValue or "None"), setComponentAttribute, {x+longestAttribute+1, y+i, dataTable, dataValue, attribute, attributeData[i].componentType, attributeData[i].nameTable}))
        end
    end
    return pageTable
end

function gui.logo(x, y, version, border, primary, accent)
    local bColor = border or borderColor
    local pColor = primary or primaryColor
    local aColor = accent or accentColor
    local logo1 = {
        "█◣  █  ◢  ███◣   ◢█◣  ◢███◣",
        "█◥◣ █  █  █  ◥◣ ◢◤ ◥◣ █   ",
        "█ ◥◣█  █  █   █ █   █ █    ",
        "█  ◥█  █  █   █ █▃▃▃█ ◥███◣",
        "█   █  █  █   █ █   █     █",
        "█   █  █  █  ◢◤ █   █     █",
        "█   █  ◤  ███◤  █   █ ◢███◤"
    }
    local logo2 ={
        " ◢█◣ ",
        "◢◤ ◥◣",
        "█   █",
        "█▃▃▃█",
        "█   █",
        "█   █",
        "█   █"
    }
    --local page = renderer.createObject(x, y, 29, 8)
    --local gpu = graphics.context().gpu
    --gpu.setActiveBuffer(page)
    graphics.text(x+1, y+3, "◢", bColor)
    graphics.text(x+1, y+14, "◥", bColor)
    graphics.rectangle(x+1, y+5, 1, 12, bColor)
    graphics.rectangle(x+2, y+14, 27, 1, bColor)
    graphics.outline(x+3, y+1, logo1, pColor)
    graphics.outline(x+19, y+1, logo2, aColor)
    graphics.text(x+27, y+3, "Ver", aColor)
    graphics.text(x+27, y+5, version, aColor)
    --gpu.setActiveBuffer(0)
end

--Small "DAEDALUS" logo with the version number (4 rows) and a credit line under it (5th row, right-aligned).
--Letters are 20 cells wide; the object grows with the version text, use gui.smallLogoWidth to right-align it.
local smallLogoLetters = {
    "▛▚▗▀▖▛▀ ▛▚▗▀▖▌ ▌▐ ▞▀",
    "▌▐▐▄▌▛▘ ▌▐▐▄▌▌ ▌▐ ▘▗",
    "▙▞▐ ▌▙▄ ▙▞▐ ▌▙▖▚▞ ▄▞"
}
local smallLogoA = {
    "▗▀▖",
    "▐▄▌",
    "▐ ▌",
}
local smallLogoVersionX = 3 + textWidth(smallLogoLetters[1]) + 1
gui.smallLogoCredit = "by kwangsing3 - github"

function gui.smallLogoWidth(version)
    return smallLogoVersionX + textWidth(tostring(version))
end

function gui.smallLogo(x, y, version)
    version = tostring(version)
    local width = gui.smallLogoWidth(version)
    local page = renderer.createObject(x, y, width, 5)
    local gpu = graphics.context().gpu
    gpu.setActiveBuffer(page)
    graphics.text(1, 3, "◢", borderColor)
    graphics.rectangle(1, 5, 1, 4, borderColor)
    graphics.rectangle(2, 8, width-2, 1, borderColor)
    graphics.outline(3, 1, smallLogoLetters, primaryColor)
    --Both A's in the accent color, like the A of the original logo
    graphics.outline(5, 1, smallLogoA, accentColor)
    graphics.outline(13, 1, smallLogoA, accentColor)
    graphics.text(smallLogoVersionX, 5, version, accentColor)
    graphics.text(width, 5, "◢", borderColor)
    graphics.text(width, 7, "◤", borderColor)
    graphics.text(width - textWidth(gui.smallLogoCredit) + 1, 9, gui.smallLogoCredit, borderColor)
    gpu.setActiveBuffer(0)
end

--Unwrapped text box allowing for multiple instances of graphics.text() to be drawn at once
--Supports drawing blank lines by omitting input.name
--The input argument is a table with the following format:
--input = {
--    {
--        text = "[string to display]",
--        color = [color used, optional]
--    },{
--        text = "[string to display]",
--        color = [color used, optional]
--    }
--}
function gui.multiLineText(x, y, input, defaultColor)
    local defaultColor = defaultColor or gui.primaryColor()
    for i = 1, #input do
        if input[i].text then
            graphics.text(x, y + i, input[i].text, input[i].color or defaultColor, true)
        end
    end
end

return gui