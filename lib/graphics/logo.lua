--Daedalus logo: an 11x11 square maze, walls colored by how deep they are (outer ring cyan, rings 2-3
--blue, inner purple), three magenta "wing" pixels outside the exit at the bottom right, the word
--DAEDALUS in brass pixel letters and the credit line.
--Drawn with half-block characters: one text cell = two square pixels (top and bottom), so a cell may
--need a foreground and a background color. The maze with its wing is 13 cells x 6 rows.
--  logo.drawMaze(gpu, x, y[, tint])    maze and wing (main menu corner, boot screens)
--  logo.drawWing(gpu, x, y, color)     only the 3 wing cells, foreground color only (breathing)
--  logo.drawLetters(gpu, x, y[, tint]) DAEDALUS in 4x7 pixel letters: 39 cells x 4 rows
--  logo.bootAnimation(gpu)             boot animation driven by the clock (configuration/menu.lua)
--This file has no require() at load time, so nidas_boot.lua can dofile() it before the package library is up.
local logo = {}

logo.colors = {
    rings = {0x00DBFF, 0x3366FF, 0x9933FF}, --outer, rings 2-3, inner (close to OC's 8-bit palette)
    wing = 0xFF00FF,
    wingDark = 0x660066,
    brass = 0xCC9933,
    credit = 0x808080
}
logo.credit = "by kwangsing3 - github"
logo.mazeWidth = 13
logo.mazeHeight = 6
logo.lettersWidth = 39
logo.lettersHeight = 4

local maze = {
    "11111111111",
    "10000000001",
    "10111111101",
    "10100000101",
    "10101110101",
    "10101010101",
    "10101000101",
    "10101111101",
    "10100000001",
    "10111111111",
    "10000000000"
}
--Wing pixels (0-based x, y): the exit cell, the one below right of it, and the one right of that.
local wingPixels = {{10, 10}, {11, 11}, {12, 11}}

--pixels["x,y"] = color class: 1 outer, 2 rings 2-3, 3 inner, 4 wing
local pixels = {}
local order = {{}, {}, {}} --wall pixels per color class, clockwise from the top-left (boot animation)
do
    --Two-argument arctangent: math.atan(y, x) in Lua 5.3, math.atan2 in Lua 5.2.
    local atan2 = math.atan2 or math.atan
    local size = #maze
    for y = 0, size - 1 do
        for x = 0, size - 1 do
            if maze[y + 1]:sub(x + 1, x + 1) == "1" then
                local depth = math.min(x, y, size - 1 - x, size - 1 - y)
                local class = depth == 0 and 1 or (depth <= 2 and 2 or 3)
                pixels[x .. "," .. y] = class
                local angle = atan2(y - 5, x - 5) - atan2(-5, -5)
                if angle < 0 then angle = angle + 2 * math.pi end
                table.insert(order[class], {x = x, y = y, angle = angle, depth = depth})
            end
        end
    end
    for class = 1, 3 do
        --Outside in, then clockwise
        table.sort(order[class], function(a, b)
            if a.depth ~= b.depth then return a.depth < b.depth end
            return a.angle < b.angle
        end)
    end
    for _, p in ipairs(wingPixels) do pixels[p[1] .. "," .. p[2]] = 4 end
end

local function classColor(class)
    if class == 4 then return logo.colors.wing end
    return logo.colors.rings[class]
end

local function identity(color) return color end

--Draws text cell (cx, cy) of a pixel set, with the maze's top-left cell at (x, y).
--colorOf(px, py) returns the pixel's color or nil.
local function drawCell(gpu, x, y, cx, cy, colorOf)
    local top, bottom = colorOf(cx, 2 * cy), colorOf(cx, 2 * cy + 1)
    local char, fg, bg = " ", 0xFFFFFF, 0x000000
    if top and bottom and top == bottom then
        char, fg = "█", top
    elseif top and bottom then
        char, fg, bg = "▀", top, bottom
    elseif top then
        char, fg = "▀", top
    elseif bottom then
        char, fg = "▄", bottom
    end
    gpu.setForeground(fg)
    gpu.setBackground(bg)
    gpu.set(x + cx, y + cy, char)
end

--Whole maze and wing with the top-left cell at (x, y) of the active buffer. tint (optional) maps each color.
function logo.drawMaze(gpu, x, y, tint)
    tint = tint or identity
    local function colorOf(px, py)
        local class = pixels[px .. "," .. py]
        return class and tint(classColor(class)) or nil
    end
    for cy = 0, logo.mazeHeight - 1 do
        for cx = 0, logo.mazeWidth - 1 do drawCell(gpu, x, y, cx, cy, colorOf) end
    end
    gpu.setBackground(0x000000)
end

--The 3 wing cells of a maze at (x, y): each holds only its wing pixel, so only the foreground changes.
local wingCells = {{10, 5, "▀"}, {11, 5, "▄"}, {12, 5, "▄"}}
logo.wingCells = wingCells
function logo.drawWing(gpu, x, y, color)
    gpu.setForeground(color or logo.colors.wing)
    for _, cell in ipairs(wingCells) do gpu.set(x + cell[1], y + cell[2], cell[3]) end
end

--4x7 pixel letters, 1 cell between letters.
local glyphs = {
    D = {"1110", "1001", "1001", "1001", "1001", "1001", "1110"},
    A = {"0110", "1001", "1001", "1111", "1001", "1001", "1001"},
    E = {"1111", "1000", "1000", "1110", "1000", "1000", "1111"},
    L = {"1000", "1000", "1000", "1000", "1000", "1000", "1111"},
    U = {"1001", "1001", "1001", "1001", "1001", "1001", "0110"},
    S = {"0111", "1000", "1000", "0110", "0001", "0001", "1110"}
}
local word = "DAEDALUS"

--Letter i (1-8) of DAEDALUS, with the word's top-left cell at (x, y).
local function drawLetter(gpu, x, y, i, color)
    local glyph = glyphs[word:sub(i, i)]
    local function colorOf(px, py)
        local line = glyph[py + 1]
        return (line and line:sub(px + 1, px + 1) == "1") and color or nil
    end
    local letterX = x + (i - 1) * 5
    for cy = 0, logo.lettersHeight - 1 do
        for cx = 0, 3 do drawCell(gpu, letterX, y, cx, cy, colorOf) end
    end
    gpu.setBackground(0x000000)
end

function logo.drawLetters(gpu, x, y, tint)
    local color = (tint or identity)(logo.colors.brass)
    for i = 1, #word do drawLetter(gpu, x, y, i, color) end
end

--Boot animation, about 2.5 s: walls drawn pixel by pixel from the outside in (12 ms per pixel, cyan,
--then blue, then purple, 120 ms between them), the wing appears and flashes three times (120 ms each),
--the letters appear left to right (110 ms each), then the credit. Driven by the clock: step() draws
--every frame that is due, so the caller can load modules in between and the animation catches up.
function logo.bootAnimation(gpu)
    local uptime = require("computer").uptime
    local width, height = gpu.getResolution()
    local small = width < logo.mazeWidth + 3 + logo.lettersWidth or height < logo.mazeHeight + 2
    local lettersWidth = small and #word or logo.lettersWidth
    local totalWidth = logo.mazeWidth + 3 + lettersWidth
    local x = math.max(1, math.floor((width - totalWidth) / 2) + 1)
    local y = math.max(1, math.floor((height - logo.mazeHeight - 2) / 2) + 1)
    local lettersX = x + logo.mazeWidth + 3

    local drawn = {}
    local function colorOf(px, py)
        local class = drawn[px .. "," .. py]
        return class and classColor(class) or nil
    end
    local function drawPixel(px, py, class)
        drawn[px .. "," .. py] = class
        drawCell(gpu, x, y, px, math.floor(py / 2), colorOf)
        gpu.setBackground(0x000000)
    end

    local frames = {}
    local t = 0
    local function at(delay, draw)
        t = t + delay
        table.insert(frames, {t = t, draw = draw})
    end
    at(0, function()
        gpu.setBackground(0x000000)
        gpu.fill(1, 1, width, height, " ")
    end)
    for class = 1, 3 do
        for i, p in ipairs(order[class]) do
            at((i == 1 and class > 1) and 0.12 or 0.012, function() drawPixel(p.x, p.y, class) end)
        end
    end
    local function wing(color)
        return function() logo.drawWing(gpu, x, y, color) end
    end
    at(0.12, wing(logo.colors.wing))
    for _ = 1, 3 do
        at(0.06, wing(0x000000))
        at(0.06, wing(logo.colors.wing))
    end
    for i = 1, #word do
        at(0.11, function()
            if small then
                gpu.setForeground(logo.colors.brass)
                gpu.set(lettersX + i - 1, y + 2, word:sub(i, i))
            else
                drawLetter(gpu, lettersX, y + 1, i, logo.colors.brass)
            end
        end)
    end
    at(0.11, function()
        gpu.setForeground(logo.colors.credit)
        gpu.set(math.max(1, lettersX + lettersWidth - #logo.credit), y + logo.mazeHeight + 1, logo.credit)
    end)

    local animation = {}
    local start = nil
    local nextFrame = 1
    --Each step draws the frames that are due, but never catches up on a long gap: loading the modules
    --blocks for seconds between steps, and drawing everything that fell due then would show the whole
    --logo at once (no animation). After a gap the clock is moved so only the next frame is due.
    --Draws always go to the screen (buffer 0): a module may have left another GPU buffer active.
    local maxLag = 0.1
    function animation.step()
        local now = uptime()
        start = start or now
        if nextFrame <= #frames and now - start - frames[nextFrame].t > maxLag then
            start = now - frames[nextFrame].t
        end
        local elapsed = now - start
        local previous = nil
        if gpu.getActiveBuffer then
            local ok, active = pcall(gpu.getActiveBuffer)
            if ok and active ~= 0 then previous = active pcall(gpu.setActiveBuffer, 0) end
        end
        while nextFrame <= #frames and frames[nextFrame].t <= elapsed do
            frames[nextFrame].draw()
            nextFrame = nextFrame + 1
        end
        if previous then pcall(gpu.setActiveBuffer, previous) end
    end
    function animation.done()
        return nextFrame > #frames
    end
    function animation.finish()
        while nextFrame <= #frames do
            frames[nextFrame].draw()
            nextFrame = nextFrame + 1
        end
    end
    return animation
end

return logo
